//! EPUB reading positions, bookmarks, and full-text search backed by SQLite FTS5.
use crate::CoreError;
use crate::archive::{ArchiveLimits, inspect_zip_file, read_bounded_entry};
use crate::library::{
    BookFormat, BookRecord, inspect_epub, open_default_database, record_from_row, unix_timestamp,
};
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;
use std::fs::File;
use std::path::Path;
use uuid::Uuid;
use zip::ZipArchive;

const MAX_SEARCH_CHAPTER_BYTES: u64 = 8 * 1024 * 1024;
const MAX_SEARCH_RESULTS: usize = 200;

/// Persistent, structural reading location inside an EPUB book.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ReadingPosition {
    pub book_id: String,
    pub spine_index: u32,
    pub chapter_href: String,
    pub anchor: String,
    pub quote: String,
    pub scroll_fraction: f64,
    pub updated_at: i64,
}

/// User-created bookmark anchored to a chapter, structural path, and context quote.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ReaderBookmark {
    pub id: String,
    pub book_id: String,
    pub title: String,
    pub spine_index: u32,
    pub chapter_href: String,
    pub anchor: String,
    pub quote: String,
    pub scroll_fraction: f64,
    pub created_at: i64,
}

/// A full-text search match inside an EPUB spine chapter.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubSearchMatch {
    pub spine_index: u32,
    pub chapter_href: String,
    pub chapter_title: String,
    pub snippet: String,
    pub occurrence_index: u32,
}

fn clamp_fraction(value: f64) -> f64 {
    if value.is_finite() {
        value.clamp(0.0, 1.0)
    } else {
        0.0
    }
}

pub(crate) fn save_reading_position_in(
    connection: &Connection,
    book_id: &str,
    spine_index: u32,
    chapter_href: &str,
    anchor: &str,
    quote: &str,
    scroll_fraction: f64,
) -> Result<ReadingPosition, CoreError> {
    if chapter_href.trim().is_empty() {
        return Err(CoreError::InvalidInput(
            "chapter href cannot be empty".to_owned(),
        ));
    }
    let updated_at = unix_timestamp();
    let clamped = clamp_fraction(scroll_fraction);
    let trimmed_quote: String = quote.trim().chars().take(240).collect();

    let changed = connection
        .execute(
            "INSERT INTO reading_positions(book_id, spine_index, chapter_href, anchor, quote, scroll_fraction, updated_at)
             SELECT id, ?2, ?3, ?4, ?5, ?6, ?7 FROM books WHERE id = ?1
             ON CONFLICT(book_id) DO UPDATE SET
                 spine_index = excluded.spine_index,
                 chapter_href = excluded.chapter_href,
                 anchor = excluded.anchor,
                 quote = excluded.quote,
                 scroll_fraction = excluded.scroll_fraction,
                 updated_at = excluded.updated_at",
            params![
                book_id,
                i64::from(spine_index),
                chapter_href,
                anchor,
                trimmed_quote,
                clamped,
                updated_at
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    Ok(ReadingPosition {
        book_id: book_id.to_owned(),
        spine_index,
        chapter_href: chapter_href.to_owned(),
        anchor: anchor.to_owned(),
        quote: trimmed_quote,
        scroll_fraction: clamped,
        updated_at,
    })
}

pub(crate) fn get_reading_position_in(
    connection: &Connection,
    book_id: &str,
) -> Result<Option<ReadingPosition>, CoreError> {
    connection
        .query_row(
            "SELECT book_id, spine_index, chapter_href, anchor, quote, scroll_fraction, updated_at
             FROM reading_positions WHERE book_id = ?1",
            [book_id],
            |row| {
                Ok(ReadingPosition {
                    book_id: row.get(0)?,
                    spine_index: row.get::<_, i64>(1)?.max(0) as u32,
                    chapter_href: row.get(2)?,
                    anchor: row.get(3)?,
                    quote: row.get(4)?,
                    scroll_fraction: row.get(5)?,
                    updated_at: row.get(6)?,
                })
            },
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn add_reader_bookmark_in(
    connection: &Connection,
    book_id: &str,
    title: &str,
    spine_index: u32,
    chapter_href: &str,
    anchor: &str,
    quote: &str,
    scroll_fraction: f64,
) -> Result<ReaderBookmark, CoreError> {
    if chapter_href.trim().is_empty() {
        return Err(CoreError::InvalidInput(
            "chapter href cannot be empty".to_owned(),
        ));
    }
    let id = Uuid::new_v4().to_string();
    let created_at = unix_timestamp();
    let clamped = clamp_fraction(scroll_fraction);
    let clean_title = if title.trim().is_empty() {
        "Bookmark".to_owned()
    } else {
        title.trim().chars().take(160).collect()
    };
    let clean_quote: String = quote.trim().chars().take(240).collect();

    let changed = connection
        .execute(
            "INSERT INTO bookmarks(id, book_id, title, spine_index, chapter_href, anchor, quote, scroll_fraction, created_at)
             SELECT ?1, id, ?3, ?4, ?5, ?6, ?7, ?8, ?9 FROM books WHERE id = ?2",
            params![
                id,
                book_id,
                clean_title,
                i64::from(spine_index),
                chapter_href,
                anchor,
                clean_quote,
                clamped,
                created_at
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    Ok(ReaderBookmark {
        id,
        book_id: book_id.to_owned(),
        title: clean_title,
        spine_index,
        chapter_href: chapter_href.to_owned(),
        anchor: anchor.to_owned(),
        quote: clean_quote,
        scroll_fraction: clamped,
        created_at,
    })
}

pub(crate) fn list_reader_bookmarks_in(
    connection: &Connection,
    book_id: &str,
) -> Result<Vec<ReaderBookmark>, CoreError> {
    let mut statement = connection
        .prepare(
            "SELECT id, book_id, title, spine_index, chapter_href, anchor, quote, scroll_fraction, created_at
             FROM bookmarks WHERE book_id = ?1 ORDER BY created_at DESC",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([book_id], |row| {
            Ok(ReaderBookmark {
                id: row.get(0)?,
                book_id: row.get(1)?,
                title: row.get(2)?,
                spine_index: row.get::<_, i64>(3)?.max(0) as u32,
                chapter_href: row.get(4)?,
                anchor: row.get(5)?,
                quote: row.get(6)?,
                scroll_fraction: row.get(7)?,
                created_at: row.get(8)?,
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn delete_reader_bookmark_in(
    connection: &Connection,
    bookmark_id: &str,
) -> Result<(), CoreError> {
    let changed = connection
        .execute("DELETE FROM bookmarks WHERE id = ?1", [bookmark_id])
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("bookmark was not found".to_owned()));
    }
    Ok(())
}

/// Extract normalized plain text from XHTML/HTML, discarding `<script>`/`<style>` blocks.
pub(crate) fn extract_plain_text(markup: &str) -> String {
    let mut out = String::with_capacity(markup.len() / 2);
    let lower = markup.to_ascii_lowercase();
    let mut cursor = 0usize;
    let mut last_was_space = true;

    while cursor < markup.len() {
        if let Some(rel_lt) = markup[cursor..].find('<') {
            let text_chunk = &markup[cursor..cursor + rel_lt];
            push_decoded_text(text_chunk, &mut out, &mut last_was_space);

            let tag_start = cursor + rel_lt;
            let rest_lower = &lower[tag_start + 1..];
            if rest_lower.starts_with("script")
                && let Some(end_rel) = lower[tag_start..].find("</script")
                && let Some(gt) = markup[tag_start + end_rel..].find('>')
            {
                cursor = tag_start + end_rel + gt + 1;
                continue;
            }
            if rest_lower.starts_with("style")
                && let Some(end_rel) = lower[tag_start..].find("</style")
                && let Some(gt) = markup[tag_start + end_rel..].find('>')
            {
                cursor = tag_start + end_rel + gt + 1;
                continue;
            }
            if let Some(gt_rel) = markup[tag_start..].find('>') {
                let tag_name = rest_lower
                    .split(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/')
                    .next()
                    .unwrap_or_default();
                if matches!(
                    tag_name,
                    "p" | "div"
                        | "br"
                        | "h1"
                        | "h2"
                        | "h3"
                        | "h4"
                        | "h5"
                        | "h6"
                        | "li"
                        | "blockquote"
                        | "tr"
                ) && !last_was_space
                {
                    out.push(' ');
                    last_was_space = true;
                }
                cursor = tag_start + gt_rel + 1;
            } else {
                break;
            }
        } else {
            push_decoded_text(&markup[cursor..], &mut out, &mut last_was_space);
            break;
        }
    }

    out.trim().to_owned()
}

fn push_decoded_text(text: &str, out: &mut String, last_was_space: &mut bool) {
    let mut i = 0;
    let bytes = text.as_bytes();
    while i < bytes.len() {
        if bytes[i] == b'&'
            && let Some(semi_rel) = text[i..].find(';')
            && semi_rel <= 12
        {
            let entity = &text[i + 1..i + semi_rel];
            if let Some(decoded) = decode_entity(entity) {
                if decoded.is_whitespace() {
                    if !*last_was_space {
                        out.push(' ');
                        *last_was_space = true;
                    }
                } else {
                    out.push(decoded);
                    *last_was_space = false;
                }
                i += semi_rel + 1;
                continue;
            }
        }
        let ch = text[i..].chars().next().unwrap_or(' ');
        if ch.is_whitespace() {
            if !*last_was_space {
                out.push(' ');
                *last_was_space = true;
            }
        } else {
            out.push(ch);
            *last_was_space = false;
        }
        i += ch.len_utf8();
    }
}

fn decode_entity(entity: &str) -> Option<char> {
    match entity {
        "amp" => Some('&'),
        "lt" => Some('<'),
        "gt" => Some('>'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        "nbsp" => Some(' '),
        _ if entity.starts_with("#x") || entity.starts_with("#X") => {
            u32::from_str_radix(&entity[2..], 16)
                .ok()
                .and_then(char::from_u32)
        }
        _ if entity.starts_with('#') => entity[1..].parse::<u32>().ok().and_then(char::from_u32),
        _ => None,
    }
}

fn ensure_epub_search_index(
    connection: &mut Connection,
    book_id: &str,
    file_path: &str,
) -> Result<(), CoreError> {
    let existing_count: i64 = connection
        .query_row(
            "SELECT COUNT(*) FROM epub_search_chapters WHERE book_id = ?1",
            [book_id],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if existing_count > 0 {
        return Ok(());
    }

    let path = Path::new(file_path);
    inspect_zip_file(path, ArchiveLimits::default())?;
    let contents = inspect_epub(file_path.to_owned())?;
    let mut nav_titles: HashMap<String, String> = HashMap::new();
    for nav in &contents.navigation {
        nav_titles
            .entry(nav.href.clone())
            .or_insert_with(|| nav.title.clone());
    }

    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;

    let mut chapters = Vec::with_capacity(contents.reading_order.len());
    for (index, item) in contents.reading_order.iter().enumerate() {
        let Ok(bytes) = read_bounded_entry(&mut archive, &item.href, MAX_SEARCH_CHAPTER_BYTES)
        else {
            continue;
        };
        let raw = String::from_utf8_lossy(&bytes);
        let plain = extract_plain_text(&raw);
        if plain.is_empty() {
            continue;
        }
        let title = nav_titles
            .get(&item.href)
            .cloned()
            .unwrap_or_else(|| format!("Chapter {}", index + 1));
        chapters.push((index as i64, item.href.clone(), title, plain));
    }

    let transaction = connection
        .transaction()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    for (spine_index, chapter_href, chapter_title, body_text) in chapters {
        transaction
            .execute(
                "INSERT OR REPLACE INTO epub_search_chapters(book_id, spine_index, chapter_href, chapter_title, body_text)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![book_id, spine_index, chapter_href, chapter_title, body_text],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO epub_search_fts(book_id, spine_index, chapter_href, chapter_title, body_text)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![book_id, spine_index, chapter_href, chapter_title, body_text],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }
    transaction
        .commit()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(())
}

fn build_fts_phrase_query(query: &str) -> Option<String> {
    let words: Vec<String> = query
        .split_whitespace()
        .map(|token| token.replace('"', ""))
        .filter(|token| !token.is_empty())
        .collect();
    if words.is_empty() {
        return None;
    }
    Some(format!("\"{}\"", words.join(" ")))
}

fn collect_chapter_matches(
    spine_index: u32,
    chapter_href: &str,
    chapter_title: &str,
    body_text: &str,
    query: &str,
    out: &mut Vec<EpubSearchMatch>,
) {
    let body_lower = body_text.to_lowercase();
    let needle = query.to_lowercase();
    if needle.is_empty() {
        return;
    }

    let mut search_from = 0usize;
    let mut occurrence = 0u32;
    while let Some(rel_idx) = body_lower[search_from..].find(&needle) {
        if out.len() >= MAX_SEARCH_RESULTS {
            break;
        }
        let match_byte = search_from + rel_idx;
        let snippet = make_snippet(body_text, match_byte, needle.len());
        out.push(EpubSearchMatch {
            spine_index,
            chapter_href: chapter_href.to_owned(),
            chapter_title: chapter_title.to_owned(),
            snippet,
            occurrence_index: occurrence,
        });
        occurrence += 1;
        search_from = match_byte + needle.len().max(1);
    }
}

fn make_snippet(text: &str, match_byte: usize, match_len: usize) -> String {
    let safe_start = floor_char_boundary(text, match_byte.saturating_sub(48));
    let safe_end = ceil_char_boundary(text, (match_byte + match_len + 64).min(text.len()));
    let mut snippet = String::new();
    if safe_start > 0 {
        snippet.push('…');
    }
    snippet.push_str(text[safe_start..safe_end].trim());
    if safe_end < text.len() {
        snippet.push('…');
    }
    snippet
}

fn floor_char_boundary(s: &str, mut idx: usize) -> usize {
    idx = idx.min(s.len());
    while idx > 0 && !s.is_char_boundary(idx) {
        idx -= 1;
    }
    idx
}

fn ceil_char_boundary(s: &str, mut idx: usize) -> usize {
    idx = idx.min(s.len());
    while idx < s.len() && !s.is_char_boundary(idx) {
        idx += 1;
    }
    idx
}

pub(crate) fn search_epub_in(
    connection: &mut Connection,
    book_id: &str,
    file_path: &str,
    query: &str,
) -> Result<Vec<EpubSearchMatch>, CoreError> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Ok(Vec::new());
    }

    ensure_epub_search_index(connection, book_id, file_path)?;

    let mut candidate_chapters: Vec<(u32, String, String, String)> = Vec::new();
    if let Some(fts_query) = build_fts_phrase_query(trimmed) {
        let mut stmt = connection
            .prepare(
                "SELECT CAST(spine_index AS INTEGER), chapter_href, chapter_title, body_text
                 FROM epub_search_fts
                 WHERE book_id = ?1 AND epub_search_fts MATCH ?2
                 ORDER BY CAST(spine_index AS INTEGER) ASC",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let rows = stmt
            .query_map(params![book_id, fts_query], |row| {
                Ok((
                    row.get::<_, i64>(0)?.max(0) as u32,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                ))
            })
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        for row in rows {
            candidate_chapters.push(row.map_err(|error| CoreError::Storage(error.to_string()))?);
        }
    }

    if candidate_chapters.is_empty() {
        let mut stmt = connection
            .prepare(
                "SELECT spine_index, chapter_href, chapter_title, body_text
                 FROM epub_search_chapters
                 WHERE book_id = ?1
                 ORDER BY spine_index ASC",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let rows = stmt
            .query_map([book_id], |row| {
                Ok((
                    row.get::<_, i64>(0)?.max(0) as u32,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, String>(3)?,
                ))
            })
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        for row in rows {
            candidate_chapters.push(row.map_err(|error| CoreError::Storage(error.to_string()))?);
        }
    }

    let mut matches = Vec::new();
    for (spine_index, chapter_href, chapter_title, body_text) in candidate_chapters {
        if matches.len() >= MAX_SEARCH_RESULTS {
            break;
        }
        collect_chapter_matches(
            spine_index,
            &chapter_href,
            &chapter_title,
            &body_text,
            trimmed,
            &mut matches,
        );
    }

    Ok(matches)
}

/// Save or update the current reading position for a book.
#[uniffi::export]
pub fn save_reading_position(
    book_id: String,
    spine_index: u32,
    chapter_href: String,
    anchor: String,
    quote: String,
    scroll_fraction: f64,
) -> Result<ReadingPosition, CoreError> {
    let connection = open_default_database()?;
    save_reading_position_in(
        &connection,
        &book_id,
        spine_index,
        &chapter_href,
        &anchor,
        &quote,
        scroll_fraction,
    )
}

/// Return the last saved reading position for a book, if any.
#[uniffi::export]
pub fn get_reading_position(book_id: String) -> Result<Option<ReadingPosition>, CoreError> {
    let connection = open_default_database()?;
    get_reading_position_in(&connection, &book_id)
}

/// Add a user bookmark at a structural EPUB reading location.
#[uniffi::export]
pub fn add_reader_bookmark(
    book_id: String,
    title: String,
    spine_index: u32,
    chapter_href: String,
    anchor: String,
    quote: String,
    scroll_fraction: f64,
) -> Result<ReaderBookmark, CoreError> {
    let connection = open_default_database()?;
    add_reader_bookmark_in(
        &connection,
        &book_id,
        &title,
        spine_index,
        &chapter_href,
        &anchor,
        &quote,
        scroll_fraction,
    )
}

/// List all bookmarks saved for a book, newest first.
#[uniffi::export]
pub fn list_reader_bookmarks(book_id: String) -> Result<Vec<ReaderBookmark>, CoreError> {
    let connection = open_default_database()?;
    list_reader_bookmarks_in(&connection, &book_id)
}

/// Delete a saved bookmark by ID.
#[uniffi::export]
pub fn delete_reader_bookmark(bookmark_id: String) -> Result<(), CoreError> {
    let connection = open_default_database()?;
    delete_reader_bookmark_in(&connection, &bookmark_id)
}

/// Layout mode chosen for a book's reading surface.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ReaderLayoutMode {
    Continuous,
    Paginated,
    TwoPage,
}

impl ReaderLayoutMode {
    fn as_str(self) -> &'static str {
        match self {
            Self::Continuous => "continuous",
            Self::Paginated => "paginated",
            Self::TwoPage => "two_page",
        }
    }

    fn from_str(value: &str) -> Self {
        match value {
            "paginated" => Self::Paginated,
            "two_page" => Self::TwoPage,
            _ => Self::Continuous,
        }
    }
}

/// Per-book typography, theme, and layout preferences.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BookPreferences {
    pub book_id: String,
    pub theme: String,
    pub font_family: String,
    pub font_scale: u32,
    pub line_spacing: f64,
    pub page_width: String,
    pub layout_mode: ReaderLayoutMode,
    pub updated_at: i64,
}

/// Summary row for a recently read book, combining catalog metadata, sessions, and position.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ReadingHistoryEntry {
    pub book: BookRecord,
    pub last_read_at: i64,
    pub total_seconds: u64,
    pub session_count: u64,
    pub progress_fraction: f64,
    pub chapter_href: Option<String>,
    pub spine_index: Option<u32>,
}

/// Aggregate reading statistics across the local library.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReadingStatistics {
    pub total_reading_seconds: u64,
    pub total_sessions: u64,
    pub books_started: u64,
    pub books_completed: u64,
    pub active_days_streak: u64,
    pub today_reading_seconds: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DailyReadingBucket {
    pub day_epoch: i64,
    pub total_seconds: u64,
    pub sessions: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FormatReadingBreakdown {
    pub format: BookFormat,
    pub books_count: u64,
    pub total_seconds: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AdvancedReadingStats {
    pub summary: ReadingStatistics,
    pub average_session_seconds: u64,
    pub longest_session_seconds: u64,
    pub last_14_days: Vec<DailyReadingBucket>,
    pub by_format: Vec<FormatReadingBreakdown>,
}

pub(crate) fn save_book_preferences_in(
    connection: &Connection,
    prefs: &BookPreferences,
) -> Result<BookPreferences, CoreError> {
    let font_scale = prefs.font_scale.clamp(80, 200);
    let line_spacing = if prefs.line_spacing.is_finite() {
        prefs.line_spacing.clamp(1.2, 2.2)
    } else {
        1.65
    };
    let theme = if prefs.theme.trim().is_empty() {
        "Light".to_owned()
    } else {
        prefs.theme.trim().to_owned()
    };
    let font_family = if prefs.font_family.trim().is_empty() {
        "Publisher".to_owned()
    } else {
        prefs.font_family.trim().to_owned()
    };
    let page_width = if prefs.page_width.trim().is_empty() {
        "Standard".to_owned()
    } else {
        prefs.page_width.trim().to_owned()
    };
    let updated_at = unix_timestamp();

    let changed = connection
        .execute(
            "INSERT INTO book_preferences(book_id, theme, font_family, font_scale, line_spacing, page_width, layout_mode, updated_at)
             SELECT id, ?2, ?3, ?4, ?5, ?6, ?7, ?8 FROM books WHERE id = ?1
             ON CONFLICT(book_id) DO UPDATE SET
                 theme = excluded.theme,
                 font_family = excluded.font_family,
                 font_scale = excluded.font_scale,
                 line_spacing = excluded.line_spacing,
                 page_width = excluded.page_width,
                 layout_mode = excluded.layout_mode,
                 updated_at = excluded.updated_at",
            params![
                prefs.book_id,
                theme,
                font_family,
                i64::from(font_scale),
                line_spacing,
                page_width,
                prefs.layout_mode.as_str(),
                updated_at
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    Ok(BookPreferences {
        book_id: prefs.book_id.clone(),
        theme,
        font_family,
        font_scale,
        line_spacing,
        page_width,
        layout_mode: prefs.layout_mode,
        updated_at,
    })
}

pub(crate) fn get_book_preferences_in(
    connection: &Connection,
    book_id: &str,
) -> Result<Option<BookPreferences>, CoreError> {
    connection
        .query_row(
            "SELECT book_id, theme, font_family, font_scale, line_spacing, page_width, layout_mode, updated_at
             FROM book_preferences WHERE book_id = ?1",
            [book_id],
            |row| {
                let layout_str: String = row.get(6)?;
                Ok(BookPreferences {
                    book_id: row.get(0)?,
                    theme: row.get(1)?,
                    font_family: row.get(2)?,
                    font_scale: row.get::<_, i64>(3)?.clamp(80, 200) as u32,
                    line_spacing: row.get(4)?,
                    page_width: row.get(5)?,
                    layout_mode: ReaderLayoutMode::from_str(&layout_str),
                    updated_at: row.get(7)?,
                })
            },
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn record_reading_session_in(
    connection: &Connection,
    book_id: &str,
    started_at: i64,
    ended_at: i64,
    progress_fraction: f64,
) -> Result<(), CoreError> {
    let clamped_start = started_at.max(0);
    let clamped_end = ended_at.max(clamped_start);
    let duration = (clamped_end - clamped_start).min(86_400);
    let progress = clamp_fraction(progress_fraction);
    let id = Uuid::new_v4().to_string();

    let changed = connection
        .execute(
            "INSERT INTO reading_sessions(id, book_id, started_at, ended_at, duration_seconds, progress_fraction)
             SELECT ?1, id, ?3, ?4, ?5, ?6 FROM books WHERE id = ?2",
            params![id, book_id, clamped_start, clamped_end, duration, progress],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }
    Ok(())
}

pub(crate) fn list_recent_reading_history_in(
    connection: &Connection,
    limit: u32,
) -> Result<Vec<ReadingHistoryEntry>, CoreError> {
    let clamped_limit = i64::from(limit.clamp(1, 200));
    let mut statement = connection
        .prepare(
            "SELECT b.id, b.title, b.format, b.file_path, b.file_size, b.content_hash, b.imported_at,
                    b.author, b.publisher, b.description, b.cover_path,
                    MAX(COALESCE(rs.ended_at, 0), COALESCE(rp.updated_at, 0)) AS last_read_at,
                    COALESCE((SELECT SUM(duration_seconds) FROM reading_sessions s2 WHERE s2.book_id = b.id), 0) AS total_seconds,
                    COALESCE((SELECT COUNT(*) FROM reading_sessions s3 WHERE s3.book_id = b.id), 0) AS session_count,
                    COALESCE(
                        (SELECT progress_fraction FROM reading_sessions s4 WHERE s4.book_id = b.id ORDER BY ended_at DESC LIMIT 1),
                        rp.scroll_fraction,
                        0.0
                    ) AS progress_fraction,
                    rp.chapter_href,
                    rp.spine_index
             FROM books b
             LEFT JOIN reading_positions rp ON rp.book_id = b.id
             LEFT JOIN reading_sessions rs ON rs.book_id = b.id
             WHERE rp.book_id IS NOT NULL OR rs.book_id IS NOT NULL
             GROUP BY b.id
             ORDER BY last_read_at DESC
             LIMIT ?1",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let rows = statement
        .query_map([clamped_limit], |row| {
            let book = record_from_row(row)?;
            let spine_opt: Option<i64> = row.get(16)?;
            Ok(ReadingHistoryEntry {
                book,
                last_read_at: row.get(11)?,
                total_seconds: row.get::<_, i64>(12)?.max(0) as u64,
                session_count: row.get::<_, i64>(13)?.max(0) as u64,
                progress_fraction: clamp_fraction(row.get(14)?),
                chapter_href: row.get(15)?,
                spine_index: spine_opt.map(|v| v.max(0) as u32),
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn get_reading_statistics_at(
    connection: &Connection,
    now_unix: i64,
) -> Result<ReadingStatistics, CoreError> {
    let (total_reading_seconds, total_sessions): (i64, i64) = connection
        .query_row(
            "SELECT COALESCE(SUM(duration_seconds), 0), COUNT(*) FROM reading_sessions",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let books_started: i64 = connection
        .query_row(
            "SELECT COUNT(DISTINCT book_id) FROM (
                SELECT book_id FROM reading_positions
                UNION
                SELECT book_id FROM reading_sessions
             )",
            [],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let books_completed: i64 = connection
        .query_row(
            "SELECT COUNT(DISTINCT book_id) FROM reading_sessions WHERE progress_fraction >= 0.98",
            [],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let today_day = now_unix.div_euclid(86_400);
    let today_start = today_day * 86_400;
    let today_reading_seconds: i64 = connection
        .query_row(
            "SELECT COALESCE(SUM(duration_seconds), 0)
             FROM reading_sessions
             WHERE ended_at >= ?1 AND ended_at < ?2",
            params![today_start, today_start + 86_400],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut day_stmt = connection
        .prepare(
            "SELECT DISTINCT (ended_at / 86400) AS day_index
             FROM reading_sessions
             WHERE ended_at > 0
             ORDER BY day_index DESC",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let active_days: Vec<i64> = day_stmt
        .query_map([], |row| row.get(0))
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut streak = 0u64;
    if let Some(&most_recent) = active_days.first()
        && today_day - most_recent <= 1
    {
        let mut expected = most_recent;
        for day in active_days {
            if day == expected {
                streak += 1;
                expected -= 1;
            } else if day < expected {
                break;
            }
        }
    }

    Ok(ReadingStatistics {
        total_reading_seconds: total_reading_seconds.max(0) as u64,
        total_sessions: total_sessions.max(0) as u64,
        books_started: books_started.max(0) as u64,
        books_completed: books_completed.max(0) as u64,
        active_days_streak: streak,
        today_reading_seconds: today_reading_seconds.max(0) as u64,
    })
}

pub(crate) fn get_advanced_reading_statistics_at(
    connection: &Connection,
    now_unix: i64,
) -> Result<AdvancedReadingStats, CoreError> {
    let summary = get_reading_statistics_at(connection, now_unix)?;
    let (avg_raw, longest_raw): (f64, i64) = connection
        .query_row(
            "SELECT COALESCE(AVG(duration_seconds), 0.0), COALESCE(MAX(duration_seconds), 0)
             FROM reading_sessions",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let today_day = now_unix.div_euclid(86_400);
    let first_day = today_day - 13;
    let mut day_map: HashMap<i64, (u64, u64)> = HashMap::new();
    let mut day_stmt = connection
        .prepare(
            "SELECT (ended_at / 86400) AS day_idx,
                    COALESCE(SUM(duration_seconds), 0),
                    COUNT(*)
             FROM reading_sessions
             WHERE ended_at >= ?1
             GROUP BY day_idx",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let day_rows = day_stmt
        .query_map([first_day * 86_400], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?.max(0) as u64,
                row.get::<_, i64>(2)?.max(0) as u64,
            ))
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    for row in day_rows {
        let (day_idx, secs, count) = row.map_err(|error| CoreError::Storage(error.to_string()))?;
        day_map.insert(day_idx, (secs, count));
    }

    let last_14_days = (first_day..=today_day)
        .map(|day_idx| {
            let (total_seconds, sessions) = day_map.get(&day_idx).copied().unwrap_or((0, 0));
            DailyReadingBucket {
                day_epoch: day_idx * 86_400,
                total_seconds,
                sessions,
            }
        })
        .collect();

    let mut fmt_stmt = connection
        .prepare(
            "SELECT b.format, COUNT(DISTINCT b.id), COALESCE(SUM(rs.duration_seconds), 0)
             FROM books b
             LEFT JOIN reading_sessions rs ON rs.book_id = b.id
             GROUP BY b.format
             ORDER BY COALESCE(SUM(rs.duration_seconds), 0) DESC, COUNT(DISTINCT b.id) DESC",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let fmt_rows = fmt_stmt
        .query_map([], |row| {
            let fmt_raw: String = row.get(0)?;
            let format = BookFormat::from_str(&fmt_raw).map_err(|error| {
                rusqlite::Error::FromSqlConversionFailure(
                    0,
                    rusqlite::types::Type::Text,
                    Box::new(error),
                )
            })?;
            Ok(FormatReadingBreakdown {
                format,
                books_count: row.get::<_, i64>(1)?.max(0) as u64,
                total_seconds: row.get::<_, i64>(2)?.max(0) as u64,
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let by_format = fmt_rows
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    Ok(AdvancedReadingStats {
        summary,
        average_session_seconds: avg_raw.max(0.0).round() as u64,
        longest_session_seconds: longest_raw.max(0) as u64,
        last_14_days,
        by_format,
    })
}

/// Compute detailed 14-day activity buckets, session averages, and format breakdown.
#[uniffi::export]
pub fn get_advanced_reading_statistics() -> Result<AdvancedReadingStats, CoreError> {
    let connection = open_default_database()?;
    get_advanced_reading_statistics_at(&connection, unix_timestamp())
}

/// Save per-book typography, theme, and layout preferences.
#[uniffi::export]
pub fn save_book_preferences(prefs: BookPreferences) -> Result<BookPreferences, CoreError> {
    let connection = open_default_database()?;
    save_book_preferences_in(&connection, &prefs)
}

/// Fetch per-book reading preferences, if customized for this book.
#[uniffi::export]
pub fn get_book_preferences(book_id: String) -> Result<Option<BookPreferences>, CoreError> {
    let connection = open_default_database()?;
    get_book_preferences_in(&connection, &book_id)
}

/// Record a completed or active reading session interval for history and statistics.
#[uniffi::export]
pub fn record_reading_session(
    book_id: String,
    started_at: i64,
    ended_at: i64,
    progress_fraction: f64,
) -> Result<(), CoreError> {
    let connection = open_default_database()?;
    record_reading_session_in(
        &connection,
        &book_id,
        started_at,
        ended_at,
        progress_fraction,
    )
}

/// List recently read books ordered by most recent reading activity.
#[uniffi::export]
pub fn list_recent_reading_history(limit: u32) -> Result<Vec<ReadingHistoryEntry>, CoreError> {
    let connection = open_default_database()?;
    list_recent_reading_history_in(&connection, limit)
}

/// Compute aggregate reading time, completed books, and streak statistics.
#[uniffi::export]
pub fn get_reading_statistics() -> Result<ReadingStatistics, CoreError> {
    let connection = open_default_database()?;
    get_reading_statistics_at(&connection, unix_timestamp())
}

/// Search across all spine chapters of an EPUB using SQLite FTS5 indexing.
#[uniffi::export]
pub fn search_epub_text(
    book_id: String,
    file_path: String,
    query: String,
) -> Result<Vec<EpubSearchMatch>, CoreError> {
    let mut connection = open_default_database()?;
    search_epub_in(&mut connection, &book_id, &file_path, &query)
}

#[cfg(test)]
mod tests {
    use super::{
        BookPreferences, ReaderLayoutMode, add_reader_bookmark_in, delete_reader_bookmark_in,
        extract_plain_text, get_advanced_reading_statistics_at, get_book_preferences_in,
        get_reading_position_in, get_reading_statistics_at, list_reader_bookmarks_in,
        list_recent_reading_history_in, record_reading_session_in, save_book_preferences_in,
        save_reading_position_in, search_epub_in,
    };
    use crate::library::open_database;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    fn seed_book(connection: &rusqlite::Connection, id: &str, file_path: &str) {
        connection
            .execute(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES (?1, 'Test Book', 'epub', ?2, 100, 'hash-1', 100)",
                [id, file_path],
            )
            .unwrap();
    }

    #[test]
    fn saves_and_restores_reading_position_and_bookmarks() {
        let db_path = std::env::temp_dir().join(format!(
            "moonreader-reader-state-{}.sqlite",
            uuid::Uuid::new_v4()
        ));
        let connection = open_database(&db_path).unwrap();
        seed_book(&connection, "book-1", "/tmp/sample.epub");

        let saved = save_reading_position_in(
            &connection,
            "book-1",
            2,
            "OPS/ch3.xhtml",
            "/body/2/1",
            "Call me Ishmael.",
            0.42,
        )
        .unwrap();
        assert_eq!(saved.spine_index, 2);
        assert_eq!(saved.anchor, "/body/2/1");

        let loaded = get_reading_position_in(&connection, "book-1")
            .unwrap()
            .unwrap();
        assert_eq!(loaded.chapter_href, "OPS/ch3.xhtml");
        assert!((loaded.scroll_fraction - 0.42).abs() < 1e-6);

        let bookmark = add_reader_bookmark_in(
            &connection,
            "book-1",
            "Chapter 3: Opening",
            2,
            "OPS/ch3.xhtml",
            "/body/2/1",
            "Call me Ishmael.",
            0.42,
        )
        .unwrap();
        let bookmarks = list_reader_bookmarks_in(&connection, "book-1").unwrap();
        assert_eq!(bookmarks.len(), 1);
        assert_eq!(bookmarks[0].id, bookmark.id);

        delete_reader_bookmark_in(&connection, &bookmark.id).unwrap();
        assert!(
            list_reader_bookmarks_in(&connection, "book-1")
                .unwrap()
                .is_empty()
        );

        drop(connection);
        let _ = std::fs::remove_file(db_path);
    }

    #[test]
    fn extracts_plain_text_and_indexes_epub_for_full_text_search() {
        let text = extract_plain_text(
            "<html><head><style>body{color:red}</style><script>alert(1)</script></head><body><h1>Chapter &amp; Verse</h1><p>The white whale swam &#x2014; fast.</p></body></html>",
        );
        assert!(text.contains("Chapter & Verse"));
        assert!(text.contains("white whale swam — fast."));
        assert!(!text.contains("alert(1)"));
        assert!(!text.contains("color:red"));

        let epub_path =
            std::env::temp_dir().join(format!("moonreader-search-{}.epub", uuid::Uuid::new_v4()));
        let file = std::fs::File::create(&epub_path).unwrap();
        let mut archive = zip::ZipWriter::new(file);
        let options = SimpleFileOptions::default();
        archive
            .start_file("META-INF/container.xml", options)
            .unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>"#)
            .unwrap();
        archive.start_file("OPS/package.opf", options).unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Search Book</dc:title></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#)
            .unwrap();
        archive.start_file("OPS/nav.xhtml", options).unwrap();
        archive
            .write_all(br#"<html><body><nav><ol><li><a href="c1.xhtml">Loomings</a></li><li><a href="c2.xhtml">The Carpet-Bag</a></li></ol></nav></body></html>"#)
            .unwrap();
        archive.start_file("OPS/c1.xhtml", options).unwrap();
        archive
            .write_all(br#"<html><body><p>Call me Ishmael. Some years ago, never mind how long precisely.</p></body></html>"#)
            .unwrap();
        archive.start_file("OPS/c2.xhtml", options).unwrap();
        archive
            .write_all(br#"<html><body><p>I stuffed a shirt or two into my old carpet-bag, and met Ishmael at the inn.</p></body></html>"#)
            .unwrap();
        archive.finish().unwrap();

        let db_path = std::env::temp_dir().join(format!(
            "moonreader-search-db-{}.sqlite",
            uuid::Uuid::new_v4()
        ));
        let mut connection = open_database(&db_path).unwrap();
        let epub_str = epub_path.to_string_lossy().into_owned();
        seed_book(&connection, "book-search", &epub_str);

        let matches = search_epub_in(&mut connection, "book-search", &epub_str, "Ishmael").unwrap();
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0].chapter_title, "Loomings");
        assert_eq!(matches[0].spine_index, 0);
        assert_eq!(matches[1].chapter_title, "The Carpet-Bag");
        assert_eq!(matches[1].spine_index, 1);

        // Special FTS characters should not fail.
        let special =
            search_epub_in(&mut connection, "book-search", &epub_str, "carpet-bag").unwrap();
        assert_eq!(special.len(), 1);

        drop(connection);
        let _ = std::fs::remove_file(db_path);
        let _ = std::fs::remove_file(epub_path);
    }

    #[test]
    fn stores_per_book_preferences_reading_history_and_statistics() {
        let db_path = std::env::temp_dir().join(format!(
            "moonreader-prefs-stats-{}.sqlite",
            uuid::Uuid::new_v4()
        ));
        let connection = open_database(&db_path).unwrap();
        seed_book(&connection, "book-a", "/tmp/a.epub");
        connection
            .execute(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES ('book-b', 'Second Book', 'epub', '/tmp/b.epub', 200, 'hash-2', 200)",
                [],
            )
            .unwrap();

        let saved = save_book_preferences_in(
            &connection,
            &BookPreferences {
                book_id: "book-a".to_owned(),
                theme: "Sepia".to_owned(),
                font_family: "Serif".to_owned(),
                font_scale: 999,
                line_spacing: 5.0,
                page_width: "Narrow".to_owned(),
                layout_mode: ReaderLayoutMode::TwoPage,
                updated_at: 0,
            },
        )
        .unwrap();
        assert_eq!(saved.font_scale, 200);
        assert!((saved.line_spacing - 2.2).abs() < 1e-6);
        assert_eq!(saved.layout_mode, ReaderLayoutMode::TwoPage);

        let loaded = get_book_preferences_in(&connection, "book-a")
            .unwrap()
            .unwrap();
        assert_eq!(loaded.theme, "Sepia");
        assert_eq!(loaded.layout_mode, ReaderLayoutMode::TwoPage);

        // Day 10, Day 11, Day 12 consecutive streak
        let day10 = 10 * 86_400 + 3600;
        let day11 = 11 * 86_400 + 3600;
        let day12 = 12 * 86_400 + 3600;
        record_reading_session_in(&connection, "book-a", day10, day10 + 300, 0.25).unwrap();
        record_reading_session_in(&connection, "book-a", day11, day11 + 600, 0.60).unwrap();
        record_reading_session_in(&connection, "book-b", day12, day12 + 450, 0.99).unwrap();

        let history = list_recent_reading_history_in(&connection, 10).unwrap();
        assert_eq!(history.len(), 2);
        assert_eq!(history[0].book.id, "book-b");
        assert_eq!(history[1].book.id, "book-a");
        assert_eq!(history[1].total_seconds, 900);
        assert_eq!(history[1].session_count, 2);

        let stats = get_reading_statistics_at(&connection, day12 + 1000).unwrap();
        assert_eq!(stats.total_reading_seconds, 1350);
        assert_eq!(stats.total_sessions, 3);
        assert_eq!(stats.books_started, 2);
        assert_eq!(stats.books_completed, 1);
        assert_eq!(stats.active_days_streak, 3);
        assert_eq!(stats.today_reading_seconds, 450);

        let advanced = get_advanced_reading_statistics_at(&connection, day12 + 1000).unwrap();
        assert_eq!(advanced.last_14_days.len(), 14);
        assert_eq!(advanced.last_14_days[13].total_seconds, 450);
        assert_eq!(advanced.longest_session_seconds, 600);
        assert_eq!(advanced.average_session_seconds, 450);
        assert_eq!(advanced.by_format.len(), 1);
        assert_eq!(advanced.by_format[0].books_count, 2);

        drop(connection);
        let _ = std::fs::remove_file(db_path);
    }
}
