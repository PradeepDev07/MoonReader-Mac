//! Local library catalog and safe file identification.
use crate::archive::{
    ArchiveLimits, inspect_zip_file, parse_xml_strict, parse_xml_with_safe_dtd, read_bounded_entry,
};
use crate::error::CoreError;
use rusqlite::{Connection, OptionalExtension, params};
use std::fs::File;
use std::io::{Read, Seek};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use uuid::Uuid;
use zip::ZipArchive;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum BookFormat {
    Epub,
    Pdf,
    Text,
    Markdown,
    Html,
    Cbz,
    Fb2,
    Rtf,
    Docx,
    Odt,
}

impl BookFormat {
    pub(crate) fn as_str(&self) -> &'static str {
        match self {
            Self::Epub => "epub",
            Self::Pdf => "pdf",
            Self::Text => "txt",
            Self::Markdown => "md",
            Self::Html => "html",
            Self::Cbz => "cbz",
            Self::Fb2 => "fb2",
            Self::Rtf => "rtf",
            Self::Docx => "docx",
            Self::Odt => "odt",
        }
    }

    pub(crate) fn from_str(value: &str) -> Result<Self, CoreError> {
        match value {
            "epub" => Ok(Self::Epub),
            "pdf" => Ok(Self::Pdf),
            "txt" => Ok(Self::Text),
            "md" => Ok(Self::Markdown),
            "html" => Ok(Self::Html),
            "cbz" => Ok(Self::Cbz),
            "fb2" => Ok(Self::Fb2),
            "rtf" => Ok(Self::Rtf),
            "docx" => Ok(Self::Docx),
            "odt" => Ok(Self::Odt),
            other => Err(CoreError::Storage(format!(
                "unknown stored format: {other}"
            ))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BookRecord {
    pub id: String,
    pub title: String,
    pub format: BookFormat,
    pub file_path: String,
    pub file_size: u64,
    pub content_hash: String,
    pub imported_at: i64,
    pub author: Option<String>,
    pub publisher: Option<String>,
    pub description: Option<String>,
    pub cover_path: Option<String>,
}

pub(crate) fn database_path() -> Result<PathBuf, CoreError> {
    let home = std::env::var_os("HOME")
        .ok_or_else(|| CoreError::Storage("home directory is unavailable".to_owned()))?;
    Ok(PathBuf::from(home)
        .join("Library")
        .join("Application Support")
        .join("MoonReader")
        .join("database")
        .join("moonreader.sqlite"))
}

pub(crate) fn open_default_database() -> Result<Connection, CoreError> {
    open_database(&database_path()?)
}

pub(crate) fn open_database(path: &Path) -> Result<Connection, CoreError> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|error| CoreError::Storage(error.to_string()))?;
    }
    let mut connection =
        Connection::open(path).map_err(|error| CoreError::Storage(error.to_string()))?;
    connection
        .execute_batch(
            "PRAGMA foreign_keys = ON;
             PRAGMA journal_mode = WAL;
             CREATE TABLE IF NOT EXISTS schema_migrations (
                 version INTEGER PRIMARY KEY,
                 applied_at INTEGER NOT NULL
             );",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut version: i64 = connection
        .query_row(
            "SELECT COALESCE(MAX(version), 0) FROM schema_migrations",
            [],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    // Migration 1: core book catalog and security-scoped file access.
    if version < 1 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS books (
                     id TEXT PRIMARY KEY NOT NULL,
                     title TEXT NOT NULL,
                     format TEXT NOT NULL,
                     file_path TEXT NOT NULL UNIQUE,
                     file_size INTEGER NOT NULL,
                     content_hash TEXT NOT NULL,
                     imported_at INTEGER NOT NULL
                 );
                 CREATE INDEX IF NOT EXISTS idx_books_title ON books(title COLLATE NOCASE);
                 CREATE INDEX IF NOT EXISTS idx_books_imported_at ON books(imported_at DESC);
                 CREATE INDEX IF NOT EXISTS idx_books_content_hash ON books(content_hash);
                 CREATE TABLE IF NOT EXISTS book_access (
                     book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     bookmark_data TEXT NOT NULL,
                     updated_at INTEGER NOT NULL
                 );",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (1, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        version = 1;
    }

    // Migration 2: user-defined collections and reusable tags.
    // IF NOT EXISTS also safely upgrades databases created by the earlier
    // development build, which recorded version 1 after creating these tables.
    if version < 2 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS collections (
                     id TEXT PRIMARY KEY NOT NULL,
                     name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                     created_at INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS book_collections (
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
                     PRIMARY KEY(book_id, collection_id)
                 );
                 CREATE TABLE IF NOT EXISTS tags (
                     id TEXT PRIMARY KEY NOT NULL,
                     name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                     created_at INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS book_tags (
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
                     PRIMARY KEY(book_id, tag_id)
                 );",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (2, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 3: bibliographic metadata extracted from supported documents.
    if version < 3 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "ALTER TABLE books ADD COLUMN author TEXT;
                 ALTER TABLE books ADD COLUMN publisher TEXT;
                 ALTER TABLE books ADD COLUMN description TEXT;",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (3, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 4: optional extracted cover image stored outside the source EPUB.
    if version < 4 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch("ALTER TABLE books ADD COLUMN cover_path TEXT;")
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (4, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 5: reading positions, bookmarks, and EPUB FTS5 full-text search index.
    if version < 5 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS reading_positions (
                     book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     spine_index INTEGER NOT NULL,
                     chapter_href TEXT NOT NULL,
                     anchor TEXT NOT NULL,
                     quote TEXT NOT NULL DEFAULT '',
                     scroll_fraction REAL NOT NULL DEFAULT 0.0,
                     updated_at INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS bookmarks (
                     id TEXT PRIMARY KEY NOT NULL,
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     title TEXT NOT NULL,
                     spine_index INTEGER NOT NULL,
                     chapter_href TEXT NOT NULL,
                     anchor TEXT NOT NULL,
                     quote TEXT NOT NULL DEFAULT '',
                     scroll_fraction REAL NOT NULL DEFAULT 0.0,
                     created_at INTEGER NOT NULL
                 );
                 CREATE INDEX IF NOT EXISTS idx_bookmarks_book_id ON bookmarks(book_id, created_at DESC);
                 CREATE TABLE IF NOT EXISTS epub_search_chapters (
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     spine_index INTEGER NOT NULL,
                     chapter_href TEXT NOT NULL,
                     chapter_title TEXT NOT NULL,
                     body_text TEXT NOT NULL,
                     PRIMARY KEY(book_id, spine_index)
                 );
                 CREATE VIRTUAL TABLE IF NOT EXISTS epub_search_fts USING fts5(
                     book_id UNINDEXED,
                     spine_index UNINDEXED,
                     chapter_href UNINDEXED,
                     chapter_title,
                     body_text,
                     tokenize = 'unicode61'
                 );",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (5, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 6: per-book reading preferences and reading session history/statistics.
    if version < 6 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS book_preferences (
                     book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     theme TEXT NOT NULL DEFAULT 'Light',
                     font_family TEXT NOT NULL DEFAULT 'Publisher',
                     font_scale INTEGER NOT NULL DEFAULT 100,
                     line_spacing REAL NOT NULL DEFAULT 1.65,
                     page_width TEXT NOT NULL DEFAULT 'Standard',
                     layout_mode TEXT NOT NULL DEFAULT 'continuous',
                     updated_at INTEGER NOT NULL
                 );
                 CREATE TABLE IF NOT EXISTS reading_sessions (
                     id TEXT PRIMARY KEY NOT NULL,
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     started_at INTEGER NOT NULL,
                     ended_at INTEGER NOT NULL,
                     duration_seconds INTEGER NOT NULL,
                     progress_fraction REAL NOT NULL DEFAULT 0.0
                 );
                 CREATE INDEX IF NOT EXISTS idx_reading_sessions_book
                     ON reading_sessions(book_id, ended_at DESC);
                 CREATE INDEX IF NOT EXISTS idx_reading_sessions_ended
                     ON reading_sessions(ended_at DESC);",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (6, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 7: PDF annotations (highlights, underlines, notes, and ink strokes).
    if version < 7 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS pdf_annotations (
                     id TEXT PRIMARY KEY NOT NULL,
                     book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     page_index INTEGER NOT NULL,
                     kind TEXT NOT NULL,
                     bounds_json TEXT NOT NULL,
                     color_hex TEXT NOT NULL,
                     contents TEXT NOT NULL DEFAULT '',
                     ink_strokes_json TEXT NOT NULL DEFAULT '[]',
                     created_at INTEGER NOT NULL,
                     updated_at INTEGER NOT NULL
                 );
                 CREATE INDEX IF NOT EXISTS idx_pdf_annotations_book_page
                     ON pdf_annotations(book_id, page_index, created_at);",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (7, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    // Migration 8: rule-based smart collections.
    if version < 8 {
        let transaction = connection
            .transaction()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS smart_collections (
                     id TEXT PRIMARY KEY NOT NULL,
                     name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                     query_text TEXT NOT NULL DEFAULT '',
                     format_filter TEXT,
                     author_filter TEXT,
                     tag_id TEXT REFERENCES tags(id) ON DELETE SET NULL,
                     unread_only INTEGER NOT NULL DEFAULT 0,
                     in_progress_only INTEGER NOT NULL DEFAULT 0,
                     created_at INTEGER NOT NULL
                 );",
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .execute(
                "INSERT INTO schema_migrations(version, applied_at) VALUES (8, ?1)",
                [unix_timestamp()],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        transaction
            .commit()
            .map_err(|error| CoreError::Storage(error.to_string()))?;
    }

    Ok(connection)
}

pub(crate) fn unix_timestamp() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

fn identify_format(path: &Path, header: &[u8]) -> Result<BookFormat, CoreError> {
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();

    match extension.as_str() {
        "pdf" if header.starts_with(b"%PDF-") => Ok(BookFormat::Pdf),
        "pdf" => Err(CoreError::Document(
            "file does not have a valid PDF header".to_owned(),
        )),
        "epub" if header.starts_with(b"PK\x03\x04") || header.starts_with(b"PK\x05\x06") => {
            Ok(BookFormat::Epub)
        }
        "epub" => Err(CoreError::Document(
            "file does not look like an EPUB ZIP archive".to_owned(),
        )),
        "cbz" if header.starts_with(b"PK\x03\x04") || header.starts_with(b"PK\x05\x06") => {
            Ok(BookFormat::Cbz)
        }
        "cbz" => Err(CoreError::Document(
            "file does not look like a CBZ ZIP archive".to_owned(),
        )),
        "docx" if header.starts_with(b"PK\x03\x04") || header.starts_with(b"PK\x05\x06") => {
            Ok(BookFormat::Docx)
        }
        "docx" => Err(CoreError::Document(
            "file does not look like a DOCX ZIP archive".to_owned(),
        )),
        "odt" if header.starts_with(b"PK\x03\x04") || header.starts_with(b"PK\x05\x06") => {
            Ok(BookFormat::Odt)
        }
        "odt" => Err(CoreError::Document(
            "file does not look like an ODT ZIP archive".to_owned(),
        )),
        "rtf" if header.starts_with(b"{\\rtf") => Ok(BookFormat::Rtf),
        "rtf" => Err(CoreError::Document(
            "file does not have a valid RTF header".to_owned(),
        )),
        "fb2" => Ok(BookFormat::Fb2),
        "txt" => Ok(BookFormat::Text),
        "md" | "markdown" => Ok(BookFormat::Markdown),
        "html" | "htm" => Ok(BookFormat::Html),
        _ => Err(CoreError::UnsupportedFormat(extension)),
    }
}

pub(crate) fn record_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<BookRecord> {
    let format: String = row.get(2)?;
    let format = BookFormat::from_str(&format).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(2, rusqlite::types::Type::Text, Box::new(error))
    })?;
    Ok(BookRecord {
        id: row.get(0)?,
        title: row.get(1)?,
        format,
        file_path: row.get(3)?,
        file_size: row.get::<_, i64>(4)?.max(0) as u64,
        content_hash: row.get(5)?,
        imported_at: row.get(6)?,
        author: row.get(7)?,
        publisher: row.get(8)?,
        description: row.get(9)?,
        cover_path: row.get(10)?,
    })
}

pub(crate) const BOOK_COLUMNS: &str = "id, title, format, file_path, file_size, content_hash, imported_at, author, publisher, description, cover_path";

/// Read a small XML member from an EPUB without allowing unbounded decompression.
fn read_epub_xml<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    name: &str,
) -> Result<String, CoreError> {
    let bytes = read_bounded_entry(archive, name, 2 * 1024 * 1024)?;
    String::from_utf8(bytes)
        .map_err(|error| CoreError::Document(format!("cannot decode EPUB XML {name}: {error}")))
}

#[derive(Default)]
struct ExtractedMetadata {
    title: Option<String>,
    author: Option<String>,
    publisher: Option<String>,
    description: Option<String>,
}

/// Extract the standard EPUB package metadata. Malformed optional metadata falls back safely.
fn extract_epub_metadata(path: &Path) -> Result<ExtractedMetadata, CoreError> {
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;
    if archive.len() > 20_000 {
        return Err(CoreError::Document(
            "EPUB contains too many archive entries".to_owned(),
        ));
    }

    let container = read_epub_xml(&mut archive, "META-INF/container.xml")?;
    let package_path =
        parse_xml_strict(&container, "invalid EPUB container.xml", |container_doc| {
            container_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "rootfile")
                .and_then(|node| node.attribute("full-path"))
                .map(str::to_owned)
                .ok_or_else(|| CoreError::Document("EPUB package document is missing".to_owned()))
        })?;

    let package = read_epub_xml(&mut archive, &package_path)?;
    parse_xml_with_safe_dtd(&package, "invalid EPUB package metadata", |package_doc| {
        let metadata_node = package_doc
            .descendants()
            .find(|node| node.is_element() && node.tag_name().name() == "metadata")
            .ok_or_else(|| CoreError::Document("EPUB metadata section is missing".to_owned()))?;

        let value = |name: &str| {
            metadata_node
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == name)
                .map(|node| node.text().unwrap_or_default().trim().to_owned())
                .filter(|value| !value.is_empty())
        };

        Ok(ExtractedMetadata {
            title: value("title"),
            author: value("creator"),
            publisher: value("publisher"),
            description: value("description"),
        })
    })
}

/// One document in an EPUB reading order.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubSpineItem {
    pub href: String,
    pub media_type: String,
    pub linear: bool,
}

/// A navigable table-of-contents entry.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubNavigationItem {
    pub title: String,
    pub href: String,
}

/// Parsed EPUB package structure, without extracting or modifying the source archive.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubContents {
    pub title: Option<String>,
    pub reading_order: Vec<EpubSpineItem>,
    pub navigation: Vec<EpubNavigationItem>,
}

/// Inspect an EPUB's package, reading order and navigation without extracting its contents.
#[uniffi::export]
pub fn inspect_epub(file_path: String) -> Result<EpubContents, CoreError> {
    let path = Path::new(&file_path);
    inspect_zip_file(path, ArchiveLimits::default())?;
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;

    let container = read_epub_xml(&mut archive, "META-INF/container.xml")?;
    let package_path =
        parse_xml_strict(&container, "invalid EPUB container.xml", |container_doc| {
            container_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "rootfile")
                .and_then(|node| node.attribute("full-path"))
                .map(str::to_owned)
                .ok_or_else(|| CoreError::Document("EPUB package document is missing".to_owned()))
        })?;
    if package_path.is_empty()
        || package_path.starts_with('/')
        || package_path.contains('\\')
        || package_path.contains(':')
        || package_path.contains('%')
        || package_path
            .split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err(CoreError::Document("unsafe EPUB package path".to_owned()));
    }

    let package = read_epub_xml(&mut archive, &package_path)?;
    let (title, manifest_items, spine_refs) =
        parse_xml_with_safe_dtd(&package, "invalid EPUB package", |package_doc| {
            let title = package_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "title")
                .and_then(|node| node.text())
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned);

            let manifest = package_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "manifest")
                .ok_or_else(|| CoreError::Document("EPUB manifest is missing".to_owned()))?;
            let mut manifest_items = Vec::new();
            for item in manifest
                .children()
                .filter(|node| node.is_element() && node.tag_name().name() == "item")
            {
                let (Some(id), Some(href), Some(media_type)) = (
                    item.attribute("id"),
                    item.attribute("href"),
                    item.attribute("media-type"),
                ) else {
                    continue;
                };
                if let Some(path) = safe_archive_member_path(&package_path, href) {
                    manifest_items.push((
                        id.to_owned(),
                        path,
                        media_type.to_owned(),
                        item.attribute("properties").unwrap_or_default().to_owned(),
                    ));
                }
            }

            let spine = package_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "spine")
                .ok_or_else(|| CoreError::Document("EPUB spine is missing".to_owned()))?;
            let mut spine_refs = Vec::new();
            for itemref in spine
                .children()
                .filter(|node| node.is_element() && node.tag_name().name() == "itemref")
            {
                if let Some(idref) = itemref.attribute("idref") {
                    spine_refs.push((idref.to_owned(), itemref.attribute("linear") != Some("no")));
                }
            }

            Ok((title, manifest_items, spine_refs))
        })?;

    let mut reading_order = Vec::new();
    for (idref, linear) in spine_refs {
        let Some((_, href, media_type, _)) =
            manifest_items.iter().find(|(id, _, _, _)| id == &idref)
        else {
            continue;
        };
        let entry = archive
            .by_name(href)
            .map_err(|_| CoreError::Document(format!("EPUB spine resource is missing: {href}")))?;
        if entry.is_dir()
            || entry
                .unix_mode()
                .is_some_and(|mode| mode & 0o170000 == 0o120000)
        {
            return Err(CoreError::Document(format!(
                "unsafe EPUB spine resource: {href}"
            )));
        }
        reading_order.push(EpubSpineItem {
            href: href.clone(),
            media_type: media_type.clone(),
            linear,
        });
    }

    let nav_path = manifest_items
        .iter()
        .find(|(_, _, _, properties)| {
            properties
                .split_whitespace()
                .any(|property| property == "nav")
        })
        .map(|(_, href, _, _)| href.clone());
    let ncx_path = manifest_items
        .iter()
        .find(|(_, _, media_type, _)| media_type == "application/x-dtbncx+xml")
        .map(|(_, href, _, _)| href.clone());

    let mut navigation = Vec::new();
    if let Some(nav_path) = nav_path {
        let nav_xml = read_epub_xml(&mut archive, &nav_path)?;
        navigation = parse_xml_with_safe_dtd(&nav_xml, "invalid EPUB navigation", |nav_doc| {
            let mut items = Vec::new();
            for anchor in nav_doc
                .descendants()
                .filter(|node| node.is_element() && node.tag_name().name() == "a")
            {
                let Some(raw_href) = anchor.attribute("href") else {
                    continue;
                };
                let href_without_fragment = raw_href.split('#').next().unwrap_or_default();
                let Some(href) = safe_archive_member_path(&nav_path, href_without_fragment) else {
                    continue;
                };
                let title = anchor
                    .descendants()
                    .filter(|node| node.is_text())
                    .filter_map(|node| node.text())
                    .collect::<Vec<_>>()
                    .join(" ")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");
                if !title.is_empty() {
                    items.push(EpubNavigationItem { title, href });
                }
            }
            Ok(items)
        })?;
    } else if let Some(ncx_path) = ncx_path {
        let ncx_xml = read_epub_xml(&mut archive, &ncx_path)?;
        navigation = parse_xml_with_safe_dtd(&ncx_xml, "invalid EPUB NCX", |ncx_doc| {
            let mut items = Vec::new();
            for point in ncx_doc
                .descendants()
                .filter(|node| node.is_element() && node.tag_name().name() == "navPoint")
            {
                let title = point
                    .descendants()
                    .find(|node| node.is_element() && node.tag_name().name() == "text")
                    .and_then(|node| node.text())
                    .unwrap_or_default()
                    .trim();
                let raw_href = point
                    .descendants()
                    .find(|node| node.is_element() && node.tag_name().name() == "content")
                    .and_then(|node| node.attribute("src"))
                    .unwrap_or_default();
                let href_without_fragment = raw_href.split('#').next().unwrap_or_default();
                let Some(href) = safe_archive_member_path(&ncx_path, href_without_fragment) else {
                    continue;
                };
                if !title.is_empty() {
                    items.push(EpubNavigationItem {
                        title: title.to_owned(),
                        href,
                    });
                }
            }
            Ok(items)
        })?;
    }

    Ok(EpubContents {
        title,
        reading_order,
        navigation,
    })
}

const MAX_COVER_BYTES: u64 = 10 * 1024 * 1024;

/// Resolve a manifest href relative to the package document without permitting traversal.
fn safe_archive_member_path(package_path: &str, href: &str) -> Option<String> {
    if href.is_empty()
        || href.starts_with('/')
        || href.contains('\\')
        || href.contains(':')
        || href.contains('?')
        || href.contains('#')
        || href.contains('%')
    {
        return None;
    }

    let mut parts = Vec::new();
    if let Some((parent, _)) = package_path.rsplit_once('/') {
        for part in parent.split('/') {
            if part.is_empty() || part == "." {
                continue;
            }
            if part == ".." {
                return None;
            }
            parts.push(part);
        }
    }

    for part in href.split('/') {
        match part {
            "" | "." => return None,
            ".." => return None,
            value => parts.push(value),
        }
    }
    Some(parts.join("/"))
}

/// Only raster formats with simple, well-known signatures are accepted as covers.
fn detected_cover_extension(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("png")
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        Some("jpg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("gif")
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some("webp")
    } else {
        None
    }
}

/// Read the EPUB 3 cover-image property or EPUB 2 cover metadata reference.
fn extract_epub_cover(path: &Path) -> Result<Option<(Vec<u8>, &'static str)>, CoreError> {
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;
    if archive.len() > 20_000 {
        return Err(CoreError::Document(
            "EPUB contains too many archive entries".to_owned(),
        ));
    }

    let container = read_epub_xml(&mut archive, "META-INF/container.xml")?;
    let package_path =
        parse_xml_strict(&container, "invalid EPUB container.xml", |container_doc| {
            container_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "rootfile")
                .and_then(|node| node.attribute("full-path"))
                .map(str::to_owned)
                .ok_or_else(|| CoreError::Document("EPUB package document is missing".to_owned()))
        })?;
    let package = read_epub_xml(&mut archive, &package_path)?;
    let cover_href =
        parse_xml_with_safe_dtd(&package, "invalid EPUB package metadata", |package_doc| {
            let manifest = match package_doc
                .descendants()
                .find(|node| node.is_element() && node.tag_name().name() == "manifest")
            {
                Some(node) => node,
                None => return Ok(None),
            };
            let epub3_cover = manifest.descendants().find(|node| {
                node.is_element()
                    && node.tag_name().name() == "item"
                    && node.attribute("properties").is_some_and(|value| {
                        value.split_whitespace().any(|part| part == "cover-image")
                    })
            });
            let epub2_cover_id = package_doc
                .descendants()
                .find(|node| {
                    node.is_element()
                        && node.tag_name().name() == "meta"
                        && node.attribute("name") == Some("cover")
                })
                .and_then(|node| node.attribute("content"));
            let cover_item = epub3_cover.or_else(|| {
                let id = epub2_cover_id?;
                manifest.descendants().find(|node| {
                    node.is_element()
                        && node.tag_name().name() == "item"
                        && node.attribute("id") == Some(id)
                })
            });
            Ok(cover_item
                .and_then(|node| node.attribute("href"))
                .map(str::to_owned))
        })?;
    let Some(href) = cover_href else {
        return Ok(None);
    };
    let Some(member_path) = safe_archive_member_path(&package_path, &href) else {
        return Ok(None);
    };

    let entry = match archive.by_name(&member_path) {
        Ok(entry) => entry,
        Err(_) => return Ok(None),
    };
    if entry.is_dir()
        || entry.size() == 0
        || entry.size() > MAX_COVER_BYTES
        || entry
            .unix_mode()
            .is_some_and(|mode| mode & 0o170000 == 0o120000)
    {
        return Ok(None);
    }
    let mut bytes = Vec::with_capacity(entry.size() as usize);
    entry
        .take(MAX_COVER_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| CoreError::Document(format!("cannot read EPUB cover: {error}")))?;
    if bytes.len() as u64 > MAX_COVER_BYTES {
        return Ok(None);
    }
    let Some(extension) = detected_cover_extension(&bytes) else {
        return Ok(None);
    };
    Ok(Some((bytes, extension)))
}

pub(crate) fn cover_directory() -> Result<PathBuf, CoreError> {
    let home = std::env::var_os("HOME")
        .ok_or_else(|| CoreError::Storage("home directory is unavailable".to_owned()))?;
    Ok(PathBuf::from(home)
        .join("Library")
        .join("Application Support")
        .join("MoonReader")
        .join("covers"))
}

fn save_cover(book_id: &str, bytes: &[u8], extension: &str) -> Result<String, CoreError> {
    let directory = cover_directory()?;
    std::fs::create_dir_all(&directory)
        .map_err(|error| CoreError::Storage(format!("cannot create cover directory: {error}")))?;
    let destination = directory.join(format!("{book_id}.{extension}"));
    std::fs::write(&destination, bytes)
        .map_err(|error| CoreError::Storage(format!("cannot save cover image: {error}")))?;
    Ok(destination.to_string_lossy().into_owned())
}

/// Delete only a cover asset whose location and filename match this catalog entry.
fn remove_managed_cover(book_id: &str, cover_path: Option<&str>) -> Result<(), CoreError> {
    let directory = cover_directory()?;
    remove_managed_cover_in(&directory, book_id, cover_path)
}

fn remove_managed_cover_in(
    directory: &Path,
    book_id: &str,
    cover_path: Option<&str>,
) -> Result<(), CoreError> {
    let Some(cover_path) = cover_path else {
        return Ok(());
    };
    let path = Path::new(cover_path);
    if path.parent() != Some(directory)
        || path.file_stem().and_then(|value| value.to_str()) != Some(book_id)
        || !matches!(
            path.extension().and_then(|value| value.to_str()),
            Some("png" | "jpg" | "gif" | "webp")
        )
    {
        return Ok(());
    }
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(CoreError::Storage(format!(
            "cannot remove cover image: {error}"
        ))),
    }
}

/// Add an existing local book to the catalog. The original file is never modified or copied.
#[uniffi::export]
pub fn import_book(file_path: String) -> Result<BookRecord, CoreError> {
    let path = PathBuf::from(&file_path);
    let metadata = std::fs::metadata(&path).map_err(|error| {
        CoreError::InvalidInput(format!("cannot access selected file: {error}"))
    })?;
    if !metadata.is_file() {
        return Err(CoreError::InvalidInput(
            "selected path is not a regular file".to_owned(),
        ));
    }

    let mut file = File::open(&path)
        .map_err(|error| CoreError::InvalidInput(format!("cannot open selected file: {error}")))?;
    let mut header = [0_u8; 8];
    let header_len = file
        .read(&mut header)
        .map_err(|error| CoreError::Document(error.to_string()))?;
    let format = identify_format(&path, &header[..header_len])?;
    drop(file);

    let mut hasher = blake3::Hasher::new();
    let mut file = File::open(&path).map_err(|error| CoreError::InvalidInput(error.to_string()))?;
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let count = file
            .read(&mut buffer)
            .map_err(|error| CoreError::Document(error.to_string()))?;
        if count == 0 {
            break;
        }
        hasher.update(&buffer[..count]);
    }
    let content_hash = hasher.finalize().to_hex().to_string();
    let canonical_path =
        std::fs::canonicalize(&path).map_err(|error| CoreError::InvalidInput(error.to_string()))?;
    let canonical_path = canonical_path.to_string_lossy().into_owned();
    let filename_title = path
        .file_stem()
        .and_then(|value| value.to_str())
        .filter(|value| !value.trim().is_empty())
        .unwrap_or("Untitled")
        .to_owned();
    let extracted_metadata = if format == BookFormat::Epub {
        inspect_zip_file(&path, ArchiveLimits::default())?;
        extract_epub_metadata(&path)?
    } else {
        let summary = crate::formats::extract_document_metadata(&path, &format)?;
        ExtractedMetadata {
            title: summary.title,
            author: summary.author,
            publisher: None,
            description: summary.description,
        }
    };
    let title = extracted_metadata.title.clone().unwrap_or(filename_title);
    let size = metadata.len();
    let imported_at = unix_timestamp();

    let connection = open_database(&database_path()?)?;
    let existing: Option<BookRecord> = connection
        .query_row(
            &format!(
                "SELECT {BOOK_COLUMNS} FROM books WHERE file_path = ?1 OR content_hash = ?2 LIMIT 1"
            ),
            params![canonical_path, content_hash],
            record_from_row,
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    if let Some(record) = existing {
        return Ok(record);
    }

    let id = Uuid::new_v4().to_string();
    let cover_path = if format == BookFormat::Epub {
        match extract_epub_cover(&path)? {
            Some((bytes, extension)) => Some(save_cover(&id, &bytes, extension)?),
            None => None,
        }
    } else {
        None
    };
    connection
        .execute(
            "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at, author, publisher, description, cover_path)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            params![
                id,
                title,
                format.as_str(),
                canonical_path,
                size as i64,
                content_hash,
                imported_at,
                extracted_metadata.author,
                extracted_metadata.publisher,
                extracted_metadata.description,
                cover_path
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    connection
        .query_row(
            &format!("SELECT {BOOK_COLUMNS} FROM books WHERE id = ?1"),
            [&id],
            record_from_row,
        )
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// Return all catalog entries, newest imports first.
#[uniffi::export]
pub fn list_books() -> Result<Vec<BookRecord>, CoreError> {
    let connection = open_database(&database_path()?)?;
    let mut statement = connection
        .prepare(&format!(
            "SELECT {BOOK_COLUMNS} FROM books ORDER BY imported_at DESC, title COLLATE NOCASE"
        ))
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([], record_from_row)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

fn apply_book_metadata(
    connection: &Connection,
    book_id: &str,
    title: Option<String>,
    author: Option<String>,
    publisher: Option<String>,
    description: Option<String>,
) -> Result<(), CoreError> {
    let clean = |value: Option<String>| {
        value.and_then(|text| {
            let trimmed = text.trim().to_owned();
            (!trimmed.is_empty()).then_some(trimmed)
        })
    };
    let title = clean(title);
    let author = clean(author);
    let publisher = clean(publisher);
    let description = clean(description);
    if title.is_none() && author.is_none() && publisher.is_none() && description.is_none() {
        return Err(CoreError::InvalidInput(
            "at least one non-empty metadata field is required".to_owned(),
        ));
    }

    let changed = connection
        .execute(
            "UPDATE books
             SET title = COALESCE(?2, title),
                 author = COALESCE(?3, author),
                 publisher = COALESCE(?4, publisher),
                 description = COALESCE(?5, description)
             WHERE id = ?1",
            params![book_id, title, author, publisher, description],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }
    Ok(())
}

/// Update bibliographic fields extracted by a platform-native document reader.
#[uniffi::export]
pub fn update_book_metadata(
    book_id: String,
    title: Option<String>,
    author: Option<String>,
    publisher: Option<String>,
    description: Option<String>,
) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    apply_book_metadata(&connection, &book_id, title, author, publisher, description)
}

/// Persist an opaque, base64-encoded macOS security-scoped bookmark for a book.
#[uniffi::export]
pub fn store_bookmark(book_id: String, bookmark_data: String) -> Result<(), CoreError> {
    if bookmark_data.trim().is_empty() {
        return Err(CoreError::InvalidInput(
            "bookmark data cannot be empty".to_owned(),
        ));
    }
    let connection = open_database(&database_path()?)?;
    let changed = connection
        .execute(
            "INSERT INTO book_access(book_id, bookmark_data, updated_at)
             SELECT id, ?2, ?3 FROM books WHERE id = ?1
             ON CONFLICT(book_id) DO UPDATE SET
                 bookmark_data = excluded.bookmark_data,
                 updated_at = excluded.updated_at",
            params![book_id, bookmark_data, unix_timestamp()],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }
    Ok(())
}

/// Retrieve the stored security-scoped bookmark for a book, if one exists.
#[uniffi::export]
pub fn get_bookmark(book_id: String) -> Result<Option<String>, CoreError> {
    let connection = open_database(&database_path()?)?;
    connection
        .query_row(
            "SELECT bookmark_data FROM book_access WHERE book_id = ?1",
            [&book_id],
            |row| row.get(0),
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// A user-created bookshelf collection.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CollectionRecord {
    pub id: String,
    pub name: String,
    pub created_at: i64,
}

/// A reusable label that can be attached to books.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TagRecord {
    pub id: String,
    pub name: String,
    pub created_at: i64,
}

/// Create a collection. Names are trimmed and must be unique.
#[uniffi::export]
pub fn create_collection(name: String) -> Result<CollectionRecord, CoreError> {
    let name = name.trim();
    if name.is_empty() {
        return Err(CoreError::InvalidInput(
            "collection name cannot be empty".to_owned(),
        ));
    }
    let id = Uuid::new_v4().to_string();
    let created_at = unix_timestamp();
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "INSERT INTO collections(id, name, created_at) VALUES (?1, ?2, ?3)",
            params![id, name, created_at],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(CollectionRecord {
        id,
        name: name.to_owned(),
        created_at,
    })
}

/// List collections alphabetically.
#[uniffi::export]
pub fn list_collections() -> Result<Vec<CollectionRecord>, CoreError> {
    let connection = open_database(&database_path()?)?;
    let mut statement = connection
        .prepare("SELECT id, name, created_at FROM collections ORDER BY name COLLATE NOCASE")
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([], |row| {
            Ok(CollectionRecord {
                id: row.get(0)?,
                name: row.get(1)?,
                created_at: row.get(2)?,
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// Add a book to a collection. Repeating the operation is safe.
#[uniffi::export]
pub fn add_book_to_collection(book_id: String, collection_id: String) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "INSERT OR IGNORE INTO book_collections(book_id, collection_id)
             SELECT b.id, c.id FROM books b, collections c WHERE b.id = ?1 AND c.id = ?2",
            params![book_id, collection_id],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let exists: bool = connection
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM book_collections WHERE book_id = ?1 AND collection_id = ?2)",
            params![book_id, collection_id],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if !exists {
        return Err(CoreError::InvalidInput(
            "book or collection was not found".to_owned(),
        ));
    }
    Ok(())
}

/// Return the books assigned to a collection, newest imports first.
#[uniffi::export]
pub fn list_books_in_collection(collection_id: String) -> Result<Vec<BookRecord>, CoreError> {
    let connection = open_database(&database_path()?)?;
    let mut statement = connection
        .prepare(
            "SELECT b.id, b.title, b.format, b.file_path, b.file_size, b.content_hash, b.imported_at,
                    b.author, b.publisher, b.description, b.cover_path
             FROM books b
             INNER JOIN book_collections bc ON bc.book_id = b.id
             WHERE bc.collection_id = ?1
             ORDER BY b.imported_at DESC, b.title COLLATE NOCASE",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([collection_id], record_from_row)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// Remove a book from a collection.
#[uniffi::export]
pub fn remove_book_from_collection(
    book_id: String,
    collection_id: String,
) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "DELETE FROM book_collections WHERE book_id = ?1 AND collection_id = ?2",
            params![book_id, collection_id],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(())
}

/// Create a reusable tag. Names are trimmed and must be unique.
#[uniffi::export]
pub fn create_tag(name: String) -> Result<TagRecord, CoreError> {
    let name = name.trim();
    if name.is_empty() {
        return Err(CoreError::InvalidInput(
            "tag name cannot be empty".to_owned(),
        ));
    }
    let id = Uuid::new_v4().to_string();
    let created_at = unix_timestamp();
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "INSERT INTO tags(id, name, created_at) VALUES (?1, ?2, ?3)",
            params![id, name, created_at],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(TagRecord {
        id,
        name: name.to_owned(),
        created_at,
    })
}

/// List tags alphabetically.
#[uniffi::export]
pub fn list_tags() -> Result<Vec<TagRecord>, CoreError> {
    let connection = open_database(&database_path()?)?;
    let mut statement = connection
        .prepare("SELECT id, name, created_at FROM tags ORDER BY name COLLATE NOCASE")
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([], |row| {
            Ok(TagRecord {
                id: row.get(0)?,
                name: row.get(1)?,
                created_at: row.get(2)?,
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// Return the tags currently attached to a book, alphabetically.
#[uniffi::export]
pub fn list_tags_for_book(book_id: String) -> Result<Vec<TagRecord>, CoreError> {
    let connection = open_database(&database_path()?)?;
    let mut statement = connection
        .prepare(
            "SELECT t.id, t.name, t.created_at
             FROM tags t
             INNER JOIN book_tags bt ON bt.tag_id = t.id
             WHERE bt.book_id = ?1
             ORDER BY t.name COLLATE NOCASE",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = statement
        .query_map([book_id], |row| {
            Ok(TagRecord {
                id: row.get(0)?,
                name: row.get(1)?,
                created_at: row.get(2)?,
            })
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

/// Attach a tag to a book. Repeating the operation is safe.
#[uniffi::export]
pub fn add_tag_to_book(book_id: String, tag_id: String) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "INSERT OR IGNORE INTO book_tags(book_id, tag_id)
             SELECT b.id, t.id FROM books b, tags t WHERE b.id = ?1 AND t.id = ?2",
            params![book_id, tag_id],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let exists: bool = connection
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM book_tags WHERE book_id = ?1 AND tag_id = ?2)",
            params![book_id, tag_id],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if !exists {
        return Err(CoreError::InvalidInput(
            "book or tag was not found".to_owned(),
        ));
    }
    Ok(())
}

/// Remove a tag from a book.
#[uniffi::export]
pub fn remove_tag_from_book(book_id: String, tag_id: String) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    connection
        .execute(
            "DELETE FROM book_tags WHERE book_id = ?1 AND tag_id = ?2",
            params![book_id, tag_id],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(())
}

/// Remove a catalog entry without deleting its original document.
#[uniffi::export]
pub fn remove_book(book_id: String) -> Result<(), CoreError> {
    let connection = open_database(&database_path()?)?;
    let cover_path: Option<String> = connection
        .query_row(
            "SELECT cover_path FROM books WHERE id = ?1",
            [&book_id],
            |row| row.get(0),
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .flatten();
    let changed = connection
        .execute("DELETE FROM books WHERE id = ?1", [&book_id])
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }
    remove_managed_cover(&book_id, cover_path.as_deref())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{BookFormat, apply_book_metadata, identify_format, open_database};
    use std::path::Path;

    #[test]
    fn updates_document_metadata_without_erasing_existing_fields() {
        let path = std::env::temp_dir().join(format!(
            "moonreader-book-metadata-{}.sqlite",
            uuid::Uuid::new_v4()
        ));
        let connection = open_database(&path).expect("database should open");
        connection
            .execute(
                "INSERT INTO books(
                    id, title, format, file_path, file_size, content_hash, imported_at,
                    author, publisher, description, cover_path
                 ) VALUES ('book-1', 'Filename', 'pdf', '/tmp/book.pdf', 10, 'hash', 1,
                           NULL, 'Existing Publisher', NULL, NULL)",
                [],
            )
            .expect("book fixture should insert");

        apply_book_metadata(
            &connection,
            "book-1",
            Some("  PDF Title  ".to_owned()),
            Some("PDF Author".to_owned()),
            None,
            Some("PDF Subject".to_owned()),
        )
        .expect("metadata should update");

        let metadata: (String, String, String, String) = connection
            .query_row(
                "SELECT title, author, publisher, description FROM books WHERE id = 'book-1'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            )
            .expect("updated metadata should be readable");
        assert_eq!(
            metadata,
            (
                "PDF Title".to_owned(),
                "PDF Author".to_owned(),
                "Existing Publisher".to_owned(),
                "PDF Subject".to_owned()
            )
        );

        drop(connection);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn inspects_epub_spine_and_navigation() {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!(
            "moonreader-structure-{}.epub",
            uuid::Uuid::new_v4()
        ));
        let file = std::fs::File::create(&path).expect("fixture should be created");
        let mut archive = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        archive
            .start_file("META-INF/container.xml", options)
            .unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>"#)
            .unwrap();
        archive.start_file("OPS/package.opf", options).unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Reading Order Test</dc:title></metadata><manifest><item id="nav" href="toc.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="chapter"/></spine></package>"#)
            .unwrap();
        archive.start_file("OPS/toc.xhtml", options).unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><body><nav><ol><li><a href="chapter.xhtml#start">Chapter One</a></li><li><a href="../outside.xhtml">Unsafe Link</a></li></ol></nav></body></html>"#)
            .unwrap();
        archive.start_file("OPS/chapter.xhtml", options).unwrap();
        archive
            .write_all(br#"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><body><p>Chapter text</p></body></html>"#)
            .unwrap();
        archive.finish().unwrap();

        let contents = super::inspect_epub(path.to_string_lossy().into_owned())
            .expect("EPUB package should be inspected");
        assert_eq!(contents.title.as_deref(), Some("Reading Order Test"));
        assert_eq!(contents.reading_order.len(), 1);
        assert_eq!(contents.reading_order[0].href, "OPS/chapter.xhtml");
        assert!(contents.reading_order[0].linear);
        assert_eq!(contents.navigation.len(), 1);
        assert_eq!(contents.navigation[0].title, "Chapter One");
        assert_eq!(contents.navigation[0].href, "OPS/chapter.xhtml");

        let _ = std::fs::remove_file(path);
    }

    fn build_epub_nav_fixture(
        container_xml: &[u8],
        nav_manifest_item: &str,
        nav_path: &str,
        nav_xml: &[u8],
    ) -> std::path::PathBuf {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!(
            "moonreader-nav-fixture-{}.epub",
            uuid::Uuid::new_v4()
        ));
        let file = std::fs::File::create(&path).expect("fixture should be created");
        let mut archive = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        archive
            .start_file("META-INF/container.xml", options)
            .unwrap();
        archive.write_all(container_xml).unwrap();
        archive.start_file("OEBPS/content.opf", options).unwrap();
        let opf = format!(
            r#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Fixture Book</dc:title></metadata><manifest>{nav_manifest_item}<item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#
        );
        archive.write_all(opf.as_bytes()).unwrap();
        archive.start_file(nav_path, options).unwrap();
        archive.write_all(nav_xml).unwrap();
        archive.start_file("OEBPS/ch1.xhtml", options).unwrap();
        archive
            .write_all(br#"<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><body><p>Ready</p></body></html>"#)
            .unwrap();
        archive.finish().unwrap();
        path
    }

    const STANDARD_CONTAINER: &[u8] = br#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#;

    #[test]
    fn inspects_epub3_navigation_with_public_doctype_named_entities_and_nested_spans() {
        let path = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
  <body>
    <nav><ol><li><a href="ch1.xhtml"><span>Chapter&nbsp;1 &mdash; Forge&#39;s &ldquo;Dawn&rdquo;&hellip;</span></a></li></ol></nav>
  </body>
</html>"#,
        );

        let contents = super::inspect_epub(path.to_string_lossy().into_owned())
            .expect("EPUB3 with PUBLIC DOCTYPE and XHTML named entities should open cleanly");
        assert_eq!(contents.navigation.len(), 1);
        assert!(contents.navigation[0].title.contains("Chapter"));
        assert!(contents.navigation[0].title.contains("\u{2014}"));
        assert!(contents.navigation[0].title.contains("Forge's"));
        assert_eq!(contents.navigation[0].href, "OEBPS/ch1.xhtml");
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn inspects_epub2_ncx_with_doctype_and_safe_internal_subset() {
        let ncx_path = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#,
            "OEBPS/toc.ncx",
            br#"<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="n1" playOrder="1">
      <navLabel><text>Book&nbsp;One &mdash; Prologue</text></navLabel>
      <content src="ch1.xhtml#p1"/>
    </navPoint>
  </navMap>
</ncx>"#,
        );
        let ncx_contents = super::inspect_epub(ncx_path.to_string_lossy().into_owned())
            .expect("EPUB2 NCX with DOCTYPE should open cleanly");
        assert_eq!(ncx_contents.navigation.len(), 1);
        assert!(ncx_contents.navigation[0].title.contains("Prologue"));
        assert_eq!(ncx_contents.navigation[0].href, "OEBPS/ch1.xhtml");
        let _ = std::fs::remove_file(ncx_path);

        let subset_path = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [ <!ENTITY imprint "MoonPress"> ]>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body><nav><ol><li><a href="ch1.xhtml">&imprint; Chapter 1</a></li></ol></nav></body>
</html>"#,
        );
        let subset_contents = super::inspect_epub(subset_path.to_string_lossy().into_owned())
            .expect("EPUB with bounded safe internal subset should parse cleanly");
        assert_eq!(subset_contents.navigation[0].title, "MoonPress Chapter 1");
        let _ = std::fs::remove_file(subset_path);
    }

    #[test]
    fn rejects_external_local_recursive_parameter_and_malformed_doctype_attacks() {
        let external_entity = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [<!ENTITY ext PUBLIC "-//Evil//ENT" "https://evil.example/a.dtd">]><html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">Ch1</a></body></html>"#,
        );
        let err = super::inspect_epub(external_entity.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("unsafe external entity"));
        let _ = std::fs::remove_file(external_entity);

        let local_file_entity = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [<!ENTITY secret SYSTEM "file:///etc/passwd">]><html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">Ch1</a></body></html>"#,
        );
        let err =
            super::inspect_epub(local_file_entity.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("unsafe external entity"));
        let _ = std::fs::remove_file(local_file_entity);

        let recursive_lol = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [<!ENTITY lol "lol"><!ENTITY lol1 "&lol;&lol;&lol;">]><html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">&lol1;</a></body></html>"#,
        );
        let err = super::inspect_epub(recursive_lol.to_string_lossy().into_owned()).unwrap_err();
        assert!(
            err.to_string()
                .contains("unsafe recursive or chained entity")
        );
        let _ = std::fs::remove_file(recursive_lol);

        let param_entity = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [<!ENTITY % pe SYSTEM "http://evil.example/pe.dtd">]><html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">Ch1</a></body></html>"#,
        );
        let err = super::inspect_epub(param_entity.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("unsafe parameter entity"));
        let _ = std::fs::remove_file(param_entity);

        let malformed_doctype = build_epub_nav_fixture(
            STANDARD_CONTAINER,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<!DOCTYPE html [<!ENTITY broken><html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">Ch1</a></body></html>"#,
        );
        let err =
            super::inspect_epub(malformed_doctype.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("invalid EPUB navigation"));
        let _ = std::fs::remove_file(malformed_doctype);

        let strict_container_dtd = build_epub_nav_fixture(
            br#"<!DOCTYPE container><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>"#,
            r#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            "OEBPS/nav.xhtml",
            br#"<html xmlns="http://www.w3.org/1999/xhtml"><body><a href="ch1.xhtml">Ch1</a></body></html>"#,
        );
        let err =
            super::inspect_epub(strict_container_dtd.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("invalid EPUB container.xml"));
        let _ = std::fs::remove_file(strict_container_dtd);
    }

    #[test]
    fn extracts_epub_package_metadata() {
        use std::io::Write;
        let path =
            std::env::temp_dir().join(format!("moonreader-metadata-{}.epub", uuid::Uuid::new_v4()));
        let file = std::fs::File::create(&path).expect("fixture should be created");
        let mut archive = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        archive
            .start_file("META-INF/container.xml", options)
            .unwrap();
        archive.write_all(br#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/content.opf"/></rootfiles></container>"#).unwrap();
        archive.start_file("OPS/content.opf", options).unwrap();
        archive.write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Sample Novel</dc:title><dc:creator>Jane Author</dc:creator><dc:publisher>Example Press</dc:publisher><dc:description>A sample description.</dc:description></metadata></package>"#).unwrap();
        archive.finish().unwrap();

        let metadata = super::extract_epub_metadata(&path).expect("metadata should parse");
        assert_eq!(metadata.title.as_deref(), Some("Sample Novel"));
        assert_eq!(metadata.author.as_deref(), Some("Jane Author"));
        assert_eq!(metadata.publisher.as_deref(), Some("Example Press"));
        assert_eq!(
            metadata.description.as_deref(),
            Some("A sample description.")
        );
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn rejects_unsafe_cover_paths() {
        assert_eq!(
            super::safe_archive_member_path("OPS/package.opf", "images/cover.png"),
            Some("OPS/images/cover.png".to_owned())
        );
        assert_eq!(
            super::safe_archive_member_path("OPS/package.opf", "../cover.png"),
            None
        );
        assert_eq!(
            super::safe_archive_member_path("OPS/package.opf", "/etc/passwd"),
            None
        );
        assert_eq!(
            super::safe_archive_member_path("OPS/package.opf", "images\\cover.png"),
            None
        );
    }

    #[test]
    fn extracts_epub3_cover_image() {
        use std::io::Write;
        let path =
            std::env::temp_dir().join(format!("moonreader-cover-{}.epub", uuid::Uuid::new_v4()));
        let file = std::fs::File::create(&path).expect("fixture should be created");
        let mut archive = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        archive
            .start_file("META-INF/container.xml", options)
            .unwrap();
        archive.write_all(br#"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>"#).unwrap();
        archive.start_file("OPS/package.opf", options).unwrap();
        archive.write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata/><manifest><item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/></manifest></package>"#).unwrap();
        archive.start_file("OPS/images/cover.png", options).unwrap();
        let png_header = b"\x89PNG\r\n\x1a\nfixture";
        archive.write_all(png_header).unwrap();
        archive.finish().unwrap();

        let cover = super::extract_epub_cover(&path)
            .expect("cover extraction should succeed")
            .expect("EPUB3 cover should be found");
        assert_eq!(cover.1, "png");
        assert_eq!(cover.0.as_slice(), png_header);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn removes_only_cover_files_owned_by_the_book() {
        use super::remove_managed_cover_in;
        let book_id = format!("cover-cleanup-{}", uuid::Uuid::new_v4());
        let directory =
            std::env::temp_dir().join(format!("moonreader-covers-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&directory).unwrap();
        let cover = directory.join(format!("{book_id}.png"));
        std::fs::write(&cover, b"test cover").unwrap();

        remove_managed_cover_in(&directory, &book_id, Some(cover.to_str().unwrap())).unwrap();
        assert!(!cover.exists());

        let unrelated = std::env::temp_dir().join(format!("{book_id}.png"));
        std::fs::write(&unrelated, b"keep this file").unwrap();
        remove_managed_cover_in(&directory, &book_id, Some(unrelated.to_str().unwrap())).unwrap();
        assert!(unrelated.exists());
        let _ = std::fs::remove_file(unrelated);
        let _ = std::fs::remove_dir_all(&directory);
        assert!(remove_managed_cover_in(&directory, &book_id, None).is_ok());
    }

    #[test]
    fn identifies_supported_formats_from_extension_and_signature() {
        assert_eq!(
            identify_format(Path::new("novel.pdf"), b"%PDF-1.7"),
            Ok(BookFormat::Pdf)
        );
        assert_eq!(
            identify_format(Path::new("novel.epub"), b"PK\x03\x04"),
            Ok(BookFormat::Epub)
        );
        assert_eq!(
            identify_format(Path::new("notes.md"), b"# Notes"),
            Ok(BookFormat::Markdown)
        );
        assert_eq!(
            identify_format(Path::new("issue.cbz"), b"PK\x03\x04"),
            Ok(BookFormat::Cbz)
        );
        assert_eq!(
            identify_format(Path::new("story.fb2"), b"<?xml"),
            Ok(BookFormat::Fb2)
        );
        assert_eq!(
            identify_format(Path::new("letter.rtf"), b"{\\rtf1"),
            Ok(BookFormat::Rtf)
        );
        assert_eq!(
            identify_format(Path::new("doc.docx"), b"PK\x03\x04"),
            Ok(BookFormat::Docx)
        );
        assert_eq!(
            identify_format(Path::new("doc.odt"), b"PK\x03\x04"),
            Ok(BookFormat::Odt)
        );
        assert!(identify_format(Path::new("broken.rtf"), b"plain").is_err());
        assert!(identify_format(Path::new("broken.cbz"), b"Rar!").is_err());
        assert!(identify_format(Path::new("archive.exe"), b"MZ").is_err());
        assert!(identify_format(Path::new("broken.pdf"), b"not-pdf").is_err());
    }

    #[test]
    fn initializes_catalog_schema_and_migration_record() {
        let path = std::env::temp_dir().join(format!("moonreader-{}.sqlite", uuid::Uuid::new_v4()));
        let connection = open_database(&path).expect("database should initialize");
        let version: i64 = connection
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |row| {
                row.get(0)
            })
            .expect("migration version should be queryable");
        assert_eq!(version, 8);
        drop(connection);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn upgrades_version_one_database_without_losing_catalog_data() {
        let path =
            std::env::temp_dir().join(format!("moonreader-legacy-{}.sqlite", uuid::Uuid::new_v4()));
        {
            let connection =
                rusqlite::Connection::open(&path).expect("legacy database should open");
            connection.execute_batch(
                "PRAGMA foreign_keys = ON;
                 CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL);
                 CREATE TABLE books (
                     id TEXT PRIMARY KEY NOT NULL,
                     title TEXT NOT NULL,
                     format TEXT NOT NULL,
                     file_path TEXT NOT NULL UNIQUE,
                     file_size INTEGER NOT NULL,
                     content_hash TEXT NOT NULL,
                     imported_at INTEGER NOT NULL
                 );
                 CREATE TABLE book_access (
                     book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                     bookmark_data TEXT NOT NULL,
                     updated_at INTEGER NOT NULL
                 );
                 INSERT INTO schema_migrations(version, applied_at) VALUES (1, 100);
                 INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES ('existing-book', 'Existing Book', 'epub', '/books/existing.epub', 123, 'hash', 100);
                 INSERT INTO book_access(book_id, bookmark_data, updated_at)
                 VALUES ('existing-book', 'bookmark', 100);",
            ).expect("legacy schema and data should be created");
        }

        let connection = open_database(&path).expect("legacy database should upgrade");
        let title: String = connection
            .query_row(
                "SELECT title FROM books WHERE id = 'existing-book'",
                [],
                |row| row.get(0),
            )
            .expect("existing book should remain");
        let bookmark: String = connection
            .query_row(
                "SELECT bookmark_data FROM book_access WHERE book_id = 'existing-book'",
                [],
                |row| row.get(0),
            )
            .expect("existing bookmark should remain");
        let version: i64 = connection
            .query_row("SELECT MAX(version) FROM schema_migrations", [], |row| {
                row.get(0)
            })
            .expect("upgraded migration version should be queryable");

        assert_eq!(title, "Existing Book");
        assert_eq!(bookmark, "bookmark");
        assert_eq!(version, 8);
        drop(connection);
        let _ = std::fs::remove_file(path);
    }
}
