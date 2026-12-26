//! Duplicate detection/merging, bulk metadata editing, smart collections,
//! and OPDS / Calibre content-server feed parsers.
use crate::CoreError;
use crate::archive::{SAFE_XML_OPTIONS, prepare_safe_xml};
use crate::library::{
    BOOK_COLUMNS, BookFormat, BookRecord, open_default_database, record_from_row, unix_timestamp,
};
use rusqlite::{Connection, OptionalExtension, params};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DuplicateMatchReason {
    ExactHash,
    TitleAndAuthor,
    TitleAndSimilarSize,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DuplicateGroup {
    pub group_key: String,
    pub reason: DuplicateMatchReason,
    pub books: Vec<BookRecord>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BulkMetadataPatch {
    pub book_ids: Vec<String>,
    pub author: Option<String>,
    pub publisher: Option<String>,
    pub add_tag_ids: Vec<String>,
    pub add_collection_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SmartCollectionRule {
    pub id: String,
    pub name: String,
    pub query_text: String,
    pub format_filter: Option<BookFormat>,
    pub author_filter: Option<String>,
    pub tag_id: Option<String>,
    pub unread_only: bool,
    pub in_progress_only: bool,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewSmartCollection {
    pub name: String,
    pub query_text: String,
    pub format_filter: Option<BookFormat>,
    pub author_filter: Option<String>,
    pub tag_id: Option<String>,
    pub unread_only: bool,
    pub in_progress_only: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpdsAcquisitionLink {
    pub href: String,
    pub media_type: String,
    pub rel: String,
    pub title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpdsEntry {
    pub id: String,
    pub title: String,
    pub author: Option<String>,
    pub summary: Option<String>,
    pub links: Vec<OpdsAcquisitionLink>,
    pub navigation_href: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpdsFeed {
    pub title: String,
    pub entries: Vec<OpdsEntry>,
    pub next_page_url: Option<String>,
}

fn normalize_text_key(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_space = true;
    for ch in input.chars().flat_map(char::to_lowercase) {
        if ch.is_alphanumeric() {
            out.push(ch);
            prev_space = false;
        } else if !prev_space {
            out.push(' ');
            prev_space = true;
        }
    }
    out.trim().to_owned()
}

pub(crate) fn find_duplicate_groups_in(
    connection: &Connection,
) -> Result<Vec<DuplicateGroup>, CoreError> {
    let mut stmt = connection
        .prepare(&format!(
            "SELECT {BOOK_COLUMNS} FROM books ORDER BY imported_at ASC, title COLLATE NOCASE"
        ))
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let books: Vec<BookRecord> = stmt
        .query_map([], record_from_row)
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut groups = Vec::new();
    let mut assigned_ids: HashSet<String> = HashSet::new();

    // 1. Exact BLAKE3 hash duplicates
    let mut by_hash: HashMap<String, Vec<BookRecord>> = HashMap::new();
    for book in &books {
        by_hash
            .entry(book.content_hash.clone())
            .or_default()
            .push(book.clone());
    }
    for (hash, list) in by_hash {
        if list.len() > 1 {
            for b in &list {
                assigned_ids.insert(b.id.clone());
            }
            groups.push(DuplicateGroup {
                group_key: format!("hash:{hash}"),
                reason: DuplicateMatchReason::ExactHash,
                books: list,
            });
        }
    }

    // 2. Normalized Title + Author duplicates
    let mut by_title_author: HashMap<(String, String), Vec<BookRecord>> = HashMap::new();
    for book in &books {
        if assigned_ids.contains(&book.id) {
            continue;
        }
        let title_key = normalize_text_key(&book.title);
        let author_key = book
            .author
            .as_deref()
            .map(normalize_text_key)
            .unwrap_or_default();
        if !title_key.is_empty() && !author_key.is_empty() {
            by_title_author
                .entry((title_key, author_key))
                .or_default()
                .push(book.clone());
        }
    }
    for ((title_key, author_key), list) in by_title_author {
        if list.len() > 1 {
            for b in &list {
                assigned_ids.insert(b.id.clone());
            }
            groups.push(DuplicateGroup {
                group_key: format!("ta:{title_key}:{author_key}"),
                reason: DuplicateMatchReason::TitleAndAuthor,
                books: list,
            });
        }
    }

    // 3. Normalized Title + similar file size (within 10%)
    let mut by_title: HashMap<String, Vec<BookRecord>> = HashMap::new();
    for book in &books {
        if assigned_ids.contains(&book.id) {
            continue;
        }
        let title_key = normalize_text_key(&book.title);
        if !title_key.is_empty() {
            by_title.entry(title_key).or_default().push(book.clone());
        }
    }
    for (title_key, list) in by_title {
        if list.len() > 1 {
            let min_size = list.iter().map(|b| b.file_size).min().unwrap_or(0);
            let max_size = list.iter().map(|b| b.file_size).max().unwrap_or(0);
            if max_size > 0 && (max_size - min_size) * 10 <= max_size {
                groups.push(DuplicateGroup {
                    group_key: format!("ts:{title_key}"),
                    reason: DuplicateMatchReason::TitleAndSimilarSize,
                    books: list,
                });
            }
        }
    }

    Ok(groups)
}

pub(crate) fn merge_duplicate_books_in(
    connection: &mut Connection,
    primary_book_id: &str,
    duplicate_book_ids: &[String],
) -> Result<BookRecord, CoreError> {
    let dup_ids: Vec<&str> = duplicate_book_ids
        .iter()
        .map(String::as_str)
        .filter(|id| *id != primary_book_id)
        .collect();
    if dup_ids.is_empty() {
        return Err(CoreError::InvalidInput(
            "at least one distinct duplicate book ID is required".to_owned(),
        ));
    }

    let transaction = connection
        .transaction()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut primary: BookRecord = transaction
        .query_row(
            &format!("SELECT {BOOK_COLUMNS} FROM books WHERE id = ?1"),
            [primary_book_id],
            record_from_row,
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .ok_or_else(|| CoreError::InvalidInput("primary book was not found".to_owned()))?;

    for dup_id in dup_ids {
        let dup: Option<BookRecord> = transaction
            .query_row(
                &format!("SELECT {BOOK_COLUMNS} FROM books WHERE id = ?1"),
                [dup_id],
                record_from_row,
            )
            .optional()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let Some(dup) = dup else {
            continue;
        };

        if primary.author.is_none() {
            primary.author = dup.author.clone();
        }
        if primary.publisher.is_none() {
            primary.publisher = dup.publisher.clone();
        }
        if primary.description.is_none() {
            primary.description = dup.description.clone();
        }

        transaction
            .execute(
                "INSERT OR IGNORE INTO book_collections(book_id, collection_id)
                 SELECT ?1, collection_id FROM book_collections WHERE book_id = ?2",
                params![primary_book_id, dup_id],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT OR IGNORE INTO book_tags(book_id, tag_id)
                 SELECT ?1, tag_id FROM book_tags WHERE book_id = ?2",
                params![primary_book_id, dup_id],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "UPDATE bookmarks SET book_id = ?1 WHERE book_id = ?2",
                params![primary_book_id, dup_id],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "UPDATE reading_sessions SET book_id = ?1 WHERE book_id = ?2",
                params![primary_book_id, dup_id],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "UPDATE pdf_annotations SET book_id = ?1 WHERE book_id = ?2",
                params![primary_book_id, dup_id],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute("DELETE FROM books WHERE id = ?1", [dup_id])
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    transaction
        .execute(
            "UPDATE books SET author = ?2, publisher = ?3, description = ?4 WHERE id = ?1",
            params![
                primary_book_id,
                primary.author,
                primary.publisher,
                primary.description
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    transaction
        .commit()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(primary)
}

pub(crate) fn bulk_update_books_in(
    connection: &mut Connection,
    patch: &BulkMetadataPatch,
) -> Result<u32, CoreError> {
    if patch.book_ids.is_empty() {
        return Err(CoreError::InvalidInput(
            "select at least one book to edit".to_owned(),
        ));
    }
    let clean = |v: &Option<String>| {
        v.as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
    };
    let author = clean(&patch.author);
    let publisher = clean(&patch.publisher);

    let transaction = connection
        .transaction()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let mut updated = 0u32;

    for book_id in &patch.book_ids {
        let changed = transaction
            .execute(
                "UPDATE books
                 SET author = COALESCE(?2, author),
                     publisher = COALESCE(?3, publisher)
                 WHERE id = ?1",
                params![book_id, author, publisher],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        if changed == 0 {
            continue;
        }
        updated += 1;

        for tag_id in &patch.add_tag_ids {
            transaction
                .execute(
                    "INSERT OR IGNORE INTO book_tags(book_id, tag_id)
                     SELECT ?1, id FROM tags WHERE id = ?2",
                    params![book_id, tag_id],
                )
                .map_err(|error| CoreError::Storage(error.to_string()))?;
        }
        for col_id in &patch.add_collection_ids {
            transaction
                .execute(
                    "INSERT OR IGNORE INTO book_collections(book_id, collection_id)
                     SELECT ?1, id FROM collections WHERE id = ?2",
                    params![book_id, col_id],
                )
                .map_err(|error| CoreError::Storage(error.to_string()))?;
        }
    }

    transaction
        .commit()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(updated)
}

fn row_to_smart_collection(row: &rusqlite::Row<'_>) -> rusqlite::Result<SmartCollectionRule> {
    let format_raw: Option<String> = row.get(3)?;
    let format_filter = format_raw
        .as_deref()
        .map(BookFormat::from_str)
        .transpose()
        .map_err(|error| {
            rusqlite::Error::FromSqlConversionFailure(
                3,
                rusqlite::types::Type::Text,
                Box::new(error),
            )
        })?;
    Ok(SmartCollectionRule {
        id: row.get(0)?,
        name: row.get(1)?,
        query_text: row.get(2)?,
        format_filter,
        author_filter: row.get(4)?,
        tag_id: row.get(5)?,
        unread_only: row.get::<_, i64>(6)? != 0,
        in_progress_only: row.get::<_, i64>(7)? != 0,
        created_at: row.get(8)?,
    })
}

pub(crate) fn create_smart_collection_in(
    connection: &Connection,
    input: NewSmartCollection,
) -> Result<SmartCollectionRule, CoreError> {
    let name = input.name.trim();
    if name.is_empty() {
        return Err(CoreError::InvalidInput(
            "smart collection name cannot be empty".to_owned(),
        ));
    }
    let id = Uuid::new_v4().to_string();
    let created_at = unix_timestamp();
    let query_text = input.query_text.trim().to_owned();
    let format_str = input.format_filter.as_ref().map(BookFormat::as_str);
    let author_filter = input
        .author_filter
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let tag_id = input
        .tag_id
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    connection
        .execute(
            "INSERT INTO smart_collections(
                id, name, query_text, format_filter, author_filter, tag_id, unread_only, in_progress_only, created_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                id,
                name,
                query_text,
                format_str,
                author_filter,
                tag_id,
                i64::from(input.unread_only),
                i64::from(input.in_progress_only),
                created_at
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    Ok(SmartCollectionRule {
        id,
        name: name.to_owned(),
        query_text,
        format_filter: input.format_filter,
        author_filter,
        tag_id,
        unread_only: input.unread_only,
        in_progress_only: input.in_progress_only,
        created_at,
    })
}

pub(crate) fn list_smart_collections_in(
    connection: &Connection,
) -> Result<Vec<SmartCollectionRule>, CoreError> {
    let mut stmt = connection
        .prepare(
            "SELECT id, name, query_text, format_filter, author_filter, tag_id, unread_only, in_progress_only, created_at
             FROM smart_collections ORDER BY name COLLATE NOCASE",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = stmt
        .query_map([], row_to_smart_collection)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn evaluate_smart_collection_in(
    connection: &Connection,
    collection_id: &str,
) -> Result<Vec<BookRecord>, CoreError> {
    let rule: SmartCollectionRule = connection
        .query_row(
            "SELECT id, name, query_text, format_filter, author_filter, tag_id, unread_only, in_progress_only, created_at
             FROM smart_collections WHERE id = ?1",
            [collection_id],
            row_to_smart_collection,
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .ok_or_else(|| CoreError::InvalidInput("smart collection was not found".to_owned()))?;

    let mut stmt = connection
        .prepare(
            "SELECT b.id, b.title, b.format, b.file_path, b.file_size, b.content_hash, b.imported_at,
                    b.author, b.publisher, b.description, b.cover_path,
                    COALESCE((SELECT MAX(progress_fraction) FROM reading_sessions rs WHERE rs.book_id = b.id),
                             rp.scroll_fraction, -1.0) AS progress,
                    EXISTS(SELECT 1 FROM reading_positions rp2 WHERE rp2.book_id = b.id)
                      OR EXISTS(SELECT 1 FROM reading_sessions rs2 WHERE rs2.book_id = b.id) AS has_started
             FROM books b
             LEFT JOIN reading_positions rp ON rp.book_id = b.id
             ORDER BY b.imported_at DESC, b.title COLLATE NOCASE",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let tagged_book_ids: Option<HashSet<String>> = if let Some(tag_id) = &rule.tag_id {
        let mut tstmt = connection
            .prepare("SELECT book_id FROM book_tags WHERE tag_id = ?1")
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let ids = tstmt
            .query_map([tag_id], |row| row.get::<_, String>(0))
            .map_err(|error| CoreError::Storage(error.to_string()))?
            .collect::<Result<HashSet<_>, _>>()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        Some(ids)
    } else {
        None
    };

    let query_lower = rule.query_text.to_lowercase();
    let author_lower = rule.author_filter.as_deref().map(str::to_lowercase);

    let rows = stmt
        .query_map([], |row| {
            let book = record_from_row(row)?;
            let progress: f64 = row.get(11)?;
            let has_started: bool = row.get(12)?;
            Ok((book, progress, has_started))
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut matched = Vec::new();
    for item in rows {
        let (book, progress, has_started) =
            item.map_err(|error| CoreError::Storage(error.to_string()))?;
        if let Some(fmt) = &rule.format_filter
            && &book.format != fmt
        {
            continue;
        }
        if let Some(author_q) = &author_lower
            && !book
                .author
                .as_deref()
                .unwrap_or_default()
                .to_lowercase()
                .contains(author_q)
        {
            continue;
        }
        if !query_lower.is_empty() {
            let haystack = format!(
                "{} {} {}",
                book.title,
                book.author.as_deref().unwrap_or_default(),
                book.description.as_deref().unwrap_or_default()
            )
            .to_lowercase();
            if !haystack.contains(&query_lower) {
                continue;
            }
        }
        if let Some(tag_set) = &tagged_book_ids
            && !tag_set.contains(&book.id)
        {
            continue;
        }
        if rule.unread_only && has_started {
            continue;
        }
        if rule.in_progress_only && (!has_started || progress >= 0.98) {
            continue;
        }
        matched.push(book);
    }

    Ok(matched)
}

fn resolve_http_url(base_url: &str, href: &str) -> Option<String> {
    let trimmed = href.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("http://") || lower.starts_with("https://") {
        return Some(trimmed.to_owned());
    }
    if lower.contains("://") || lower.starts_with("javascript:") || lower.starts_with("data:") {
        return None;
    }
    let base = base_url.trim().trim_end_matches('/');
    if !(base.starts_with("http://") || base.starts_with("https://")) {
        return None;
    }
    if trimmed.starts_with('/') {
        let scheme_end = base.find("://")? + 3;
        let origin_end = base[scheme_end..]
            .find('/')
            .map_or(base.len(), |r| scheme_end + r);
        Some(format!("{}{}", &base[..origin_end], trimmed))
    } else {
        Some(format!("{base}/{trimmed}"))
    }
}

/// Parse an OPDS 1.x Atom XML catalog or acquisition feed safely.
#[uniffi::export]
pub fn parse_opds_feed(xml: String, base_url: String) -> Result<OpdsFeed, CoreError> {
    if xml.len() > 16 * 1024 * 1024 {
        return Err(CoreError::Document(
            "OPDS feed exceeds 16 MiB limit".to_owned(),
        ));
    }
    let prepared = prepare_safe_xml(&xml)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("invalid OPDS Atom XML: {error}")))?;
    let root = doc.root_element();

    let title = root
        .children()
        .find(|n| n.is_element() && n.tag_name().name() == "title")
        .and_then(|n| n.text())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("OPDS Catalog")
        .to_owned();

    let next_page_url = root
        .children()
        .find(|n| {
            n.is_element() && n.tag_name().name() == "link" && n.attribute("rel") == Some("next")
        })
        .and_then(|n| n.attribute("href"))
        .and_then(|href| resolve_http_url(&base_url, href));

    let mut entries = Vec::new();
    for entry in root
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "entry")
    {
        let entry_id = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "id")
            .and_then(|n| n.text())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .unwrap_or_else(|| Uuid::new_v4().to_string());
        let entry_title = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "title")
            .and_then(|n| n.text())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("Untitled")
            .to_owned();
        let author = entry
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "author")
            .and_then(|a| {
                a.children()
                    .find(|n| n.is_element() && n.tag_name().name() == "name")
            })
            .and_then(|n| n.text())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        let summary = entry
            .children()
            .find(|n| n.is_element() && matches!(n.tag_name().name(), "summary" | "content"))
            .and_then(|n| n.text())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned);

        let mut links = Vec::new();
        let mut navigation_href = None;
        for link in entry
            .children()
            .filter(|n| n.is_element() && n.tag_name().name() == "link")
        {
            let Some(raw_href) = link.attribute("href") else {
                continue;
            };
            let Some(resolved) = resolve_http_url(&base_url, raw_href) else {
                continue;
            };
            let rel = link.attribute("rel").unwrap_or_default().to_owned();
            let media_type = link.attribute("type").unwrap_or_default().to_owned();
            if rel.contains("acquisition")
                || media_type.contains("epub")
                || media_type.contains("pdf")
                || media_type.contains("cbz")
                || media_type.contains("fb2")
            {
                links.push(OpdsAcquisitionLink {
                    href: resolved,
                    media_type,
                    rel,
                    title: link.attribute("title").map(str::to_owned),
                });
            } else if navigation_href.is_none()
                && (media_type.contains("atom+xml") || rel == "subsection")
            {
                navigation_href = Some(resolved);
            }
        }

        entries.push(OpdsEntry {
            id: entry_id,
            title: entry_title,
            author,
            summary,
            links,
            navigation_href,
        });
    }

    Ok(OpdsFeed {
        title,
        entries,
        next_page_url,
    })
}

#[derive(Debug, Deserialize)]
struct CalibreBookItem {
    application_id: Option<u64>,
    title: Option<String>,
    authors: Option<Vec<String>>,
    comments: Option<String>,
    formats: Option<Vec<String>>,
    main_format: Option<HashMap<String, String>>,
}

/// Parse a Calibre Content Server `/ajax/books` or `/ajax/search` JSON map into `OpdsEntry` records.
#[uniffi::export]
pub fn parse_calibre_books_json(
    json: String,
    base_url: String,
) -> Result<Vec<OpdsEntry>, CoreError> {
    if json.len() > 16 * 1024 * 1024 {
        return Err(CoreError::Document(
            "Calibre catalog JSON exceeds 16 MiB limit".to_owned(),
        ));
    }

    let map: HashMap<String, CalibreBookItem> = serde_json::from_str(&json)
        .map_err(|error| CoreError::Document(format!("invalid Calibre catalog JSON: {error}")))?;

    let mut entries = Vec::with_capacity(map.len());
    for (id_key, item) in map {
        let book_id = item
            .application_id
            .map(|n| n.to_string())
            .unwrap_or_else(|| id_key.clone());
        let mut links = Vec::new();

        if let Some(format_urls) = item.main_format {
            for (fmt, path) in format_urls {
                if let Some(href) = resolve_http_url(&base_url, &path) {
                    links.push(OpdsAcquisitionLink {
                        href,
                        media_type: calibre_mime(&fmt).to_owned(),
                        rel: "http://opds-spec.org/acquisition".to_owned(),
                        title: Some(fmt.to_ascii_uppercase()),
                    });
                }
            }
        } else if let Some(formats) = item.formats {
            for fmt in formats {
                let rel_path = format!("/get/{}/{}", fmt.to_ascii_lowercase(), book_id);
                if let Some(href) = resolve_http_url(&base_url, &rel_path) {
                    links.push(OpdsAcquisitionLink {
                        href,
                        media_type: calibre_mime(&fmt).to_owned(),
                        rel: "http://opds-spec.org/acquisition".to_owned(),
                        title: Some(fmt.to_ascii_uppercase()),
                    });
                }
            }
        }

        entries.push(OpdsEntry {
            id: book_id,
            title: item
                .title
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| "Untitled".to_owned()),
            author: item
                .authors
                .map(|a| a.join(", "))
                .filter(|s| !s.trim().is_empty()),
            summary: item.comments.filter(|s| !s.trim().is_empty()),
            links,
            navigation_href: None,
        });
    }

    entries.sort_by_key(|a| a.title.to_lowercase());
    Ok(entries)
}

fn calibre_mime(fmt: &str) -> &'static str {
    match fmt.to_ascii_lowercase().as_str() {
        "epub" => "application/epub+zip",
        "pdf" => "application/pdf",
        "cbz" => "application/vnd.comicbook+zip",
        "fb2" => "application/x-fictionbook+xml",
        "txt" => "text/plain",
        "rtf" => "application/rtf",
        "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "odt" => "application/vnd.oasis.opendocument.text",
        _ => "application/octet-stream",
    }
}

#[uniffi::export]
pub fn find_duplicate_groups() -> Result<Vec<DuplicateGroup>, CoreError> {
    let connection = open_default_database()?;
    find_duplicate_groups_in(&connection)
}

#[uniffi::export]
pub fn merge_duplicate_books(
    primary_book_id: String,
    duplicate_book_ids: Vec<String>,
) -> Result<BookRecord, CoreError> {
    let mut connection = open_default_database()?;
    merge_duplicate_books_in(&mut connection, &primary_book_id, &duplicate_book_ids)
}

#[uniffi::export]
pub fn bulk_update_books(patch: BulkMetadataPatch) -> Result<u32, CoreError> {
    let mut connection = open_default_database()?;
    bulk_update_books_in(&mut connection, &patch)
}

#[uniffi::export]
pub fn create_smart_collection(
    input: NewSmartCollection,
) -> Result<SmartCollectionRule, CoreError> {
    let connection = open_default_database()?;
    create_smart_collection_in(&connection, input)
}

#[uniffi::export]
pub fn list_smart_collections() -> Result<Vec<SmartCollectionRule>, CoreError> {
    let connection = open_default_database()?;
    list_smart_collections_in(&connection)
}

#[uniffi::export]
pub fn delete_smart_collection(collection_id: String) -> Result<(), CoreError> {
    let connection = open_default_database()?;
    let changed = connection
        .execute(
            "DELETE FROM smart_collections WHERE id = ?1",
            [collection_id],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput(
            "smart collection was not found".to_owned(),
        ));
    }
    Ok(())
}

#[uniffi::export]
pub fn evaluate_smart_collection(collection_id: String) -> Result<Vec<BookRecord>, CoreError> {
    let connection = open_default_database()?;
    evaluate_smart_collection_in(&connection, &collection_id)
}

#[cfg(test)]
mod tests {
    use super::{
        BulkMetadataPatch, DuplicateMatchReason, NewSmartCollection, bulk_update_books_in,
        create_smart_collection_in, evaluate_smart_collection_in, find_duplicate_groups_in,
        merge_duplicate_books_in, parse_calibre_books_json, parse_opds_feed,
    };
    use crate::library::{BookFormat, open_database};
    use crate::reader::record_reading_session_in;

    #[test]
    fn detects_and_merges_exact_and_near_duplicates() {
        let db_path =
            std::env::temp_dir().join(format!("moonreader-dups-{}.sqlite", uuid::Uuid::new_v4()));
        let mut connection = open_database(&db_path).unwrap();

        connection
            .execute_batch(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at, author)
                 VALUES
                 ('b1', 'Moby Dick', 'epub', '/tmp/moby1.epub', 1000, 'same-hash', 100, NULL),
                 ('b2', 'Moby-Dick', 'epub', '/tmp/moby2.epub', 1000, 'same-hash', 200, 'Herman Melville'),
                 ('b3', 'Dune', 'epub', '/tmp/dune1.epub', 2000, 'hash-d1', 300, 'Frank Herbert'),
                 ('b4', 'Dune!', 'pdf', '/tmp/dune2.pdf', 3000, 'hash-d2', 400, 'Frank Herbert');
                 INSERT INTO tags(id, name, created_at) VALUES ('t1', 'Classic', 100);
                 INSERT INTO book_tags(book_id, tag_id) VALUES ('b2', 't1');",
            )
            .unwrap();

        let groups = find_duplicate_groups_in(&connection).unwrap();
        assert_eq!(groups.len(), 2);
        assert!(
            groups
                .iter()
                .any(|g| g.reason == DuplicateMatchReason::ExactHash)
        );
        assert!(
            groups
                .iter()
                .any(|g| g.reason == DuplicateMatchReason::TitleAndAuthor)
        );

        let merged = merge_duplicate_books_in(&mut connection, "b1", &["b2".to_owned()]).unwrap();
        assert_eq!(merged.author.as_deref(), Some("Herman Melville"));
        let remaining_count: i64 = connection
            .query_row("SELECT COUNT(*) FROM books", [], |row| row.get(0))
            .unwrap();
        assert_eq!(remaining_count, 3);
        let tag_kept: bool = connection
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM book_tags WHERE book_id = 'b1' AND tag_id = 't1')",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert!(tag_kept);

        drop(connection);
        let _ = std::fs::remove_file(db_path);
    }

    #[test]
    fn performs_bulk_metadata_update_and_evaluates_smart_collections() {
        let db_path =
            std::env::temp_dir().join(format!("moonreader-smart-{}.sqlite", uuid::Uuid::new_v4()));
        let mut connection = open_database(&db_path).unwrap();
        connection
            .execute_batch(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES
                 ('b1', 'Rust Guide', 'epub', '/tmp/r1.epub', 100, 'h1', 100),
                 ('b2', 'Swift Guide', 'pdf', '/tmp/s1.pdf', 100, 'h2', 200);
                 INSERT INTO tags(id, name, created_at) VALUES ('t1', 'Tech', 100);",
            )
            .unwrap();

        let count = bulk_update_books_in(
            &mut connection,
            &BulkMetadataPatch {
                book_ids: vec!["b1".to_owned(), "b2".to_owned()],
                author: Some("Jane Doe".to_owned()),
                publisher: Some("Tech Press".to_owned()),
                add_tag_ids: vec!["t1".to_owned()],
                add_collection_ids: vec![],
            },
        )
        .unwrap();
        assert_eq!(count, 2);

        record_reading_session_in(&connection, "b1", 100, 200, 0.4).unwrap();

        let rule = create_smart_collection_in(
            &connection,
            NewSmartCollection {
                name: "Unread PDFs".to_owned(),
                query_text: "Swift".to_owned(),
                format_filter: Some(BookFormat::Pdf),
                author_filter: Some("Jane".to_owned()),
                tag_id: Some("t1".to_owned()),
                unread_only: true,
                in_progress_only: false,
            },
        )
        .unwrap();

        let results = evaluate_smart_collection_in(&connection, &rule.id).unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].id, "b2");

        drop(connection);
        let _ = std::fs::remove_file(db_path);
    }

    #[test]
    fn parses_opds_atom_and_calibre_json_feeds_safely() {
        let opds_xml = r#"<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Public Books</title>
  <link rel="next" href="/opds?page=2"/>
  <entry>
    <id>urn:book:1</id>
    <title>Frankenstein</title>
    <author><name>Mary Shelley</name></author>
    <summary>A gothic classic.</summary>
    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/books/1.epub"/>
    <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="javascript:alert(1)"/>
  </entry>
</feed>"#;
        let feed = parse_opds_feed(
            opds_xml.to_owned(),
            "https://catalog.example.org/opds".to_owned(),
        )
        .unwrap();
        assert_eq!(feed.title, "Public Books");
        assert_eq!(
            feed.next_page_url.as_deref(),
            Some("https://catalog.example.org/opds?page=2")
        );
        assert_eq!(feed.entries.len(), 1);
        assert_eq!(feed.entries[0].links.len(), 1);
        assert_eq!(
            feed.entries[0].links[0].href,
            "https://catalog.example.org/books/1.epub"
        );

        let calibre_json = r#"{
            "42": {
                "application_id": 42,
                "title": "Calibre Sample",
                "authors": ["Ada Lovelace"],
                "formats": ["EPUB", "PDF"]
            }
        }"#;
        let calibre_entries =
            parse_calibre_books_json(calibre_json.to_owned(), "http://localhost:8080".to_owned())
                .unwrap();
        assert_eq!(calibre_entries.len(), 1);
        assert_eq!(calibre_entries[0].title, "Calibre Sample");
        assert_eq!(calibre_entries[0].links.len(), 2);
    }
}
