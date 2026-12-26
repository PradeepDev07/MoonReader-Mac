//! Persistent PDF annotations (highlights, underlines, notes, and ink markup)
//! stored separately from original PDF files, with tested Markdown and JSON export/import.
use crate::CoreError;
use crate::library::{open_default_database, unix_timestamp};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum PdfAnnotationKind {
    Highlight,
    Underline,
    Note,
    Ink,
}

impl PdfAnnotationKind {
    fn as_str(self) -> &'static str {
        match self {
            Self::Highlight => "highlight",
            Self::Underline => "underline",
            Self::Note => "note",
            Self::Ink => "ink",
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::Highlight => "Highlight",
            Self::Underline => "Underline",
            Self::Note => "Note",
            Self::Ink => "Handwriting",
        }
    }

    fn from_str(value: &str) -> Result<Self, CoreError> {
        match value {
            "highlight" => Ok(Self::Highlight),
            "underline" => Ok(Self::Underline),
            "note" => Ok(Self::Note),
            "ink" => Ok(Self::Ink),
            other => Err(CoreError::Storage(format!(
                "unknown PDF annotation kind: {other}"
            ))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PdfRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PdfPoint {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PdfInkStroke {
    pub points: Vec<PdfPoint>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct NewPdfAnnotation {
    pub book_id: String,
    pub page_index: u32,
    pub kind: PdfAnnotationKind,
    pub rects: Vec<PdfRect>,
    pub color_hex: String,
    pub contents: String,
    pub ink_strokes: Vec<PdfInkStroke>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PdfAnnotationRecord {
    pub id: String,
    pub book_id: String,
    pub page_index: u32,
    pub kind: PdfAnnotationKind,
    pub rects: Vec<PdfRect>,
    pub color_hex: String,
    pub contents: String,
    pub ink_strokes: Vec<PdfInkStroke>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PdfAnnotationExportFormat {
    Markdown,
    Json,
}

#[derive(Debug, Serialize, Deserialize)]
struct PdfAnnotationExportEnvelope {
    version: u32,
    book_id: String,
    book_title: String,
    exported_at: i64,
    annotations: Vec<PdfAnnotationRecord>,
}

fn normalize_color_hex(color_hex: &str) -> String {
    let trimmed = color_hex.trim();
    let hex = trimmed.strip_prefix('#').unwrap_or(trimmed);
    if (hex.len() == 6 || hex.len() == 8) && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        format!("#{}", hex.to_ascii_uppercase())
    } else {
        "#FFE066".to_owned()
    }
}

fn row_to_annotation(row: &rusqlite::Row<'_>) -> rusqlite::Result<PdfAnnotationRecord> {
    let kind_raw: String = row.get(3)?;
    let kind = PdfAnnotationKind::from_str(&kind_raw).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(3, rusqlite::types::Type::Text, Box::new(error))
    })?;
    let bounds_json: String = row.get(4)?;
    let rects: Vec<PdfRect> = serde_json::from_str(&bounds_json).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(4, rusqlite::types::Type::Text, Box::new(error))
    })?;
    let ink_json: String = row.get(7)?;
    let ink_strokes: Vec<PdfInkStroke> = serde_json::from_str(&ink_json).map_err(|error| {
        rusqlite::Error::FromSqlConversionFailure(7, rusqlite::types::Type::Text, Box::new(error))
    })?;

    Ok(PdfAnnotationRecord {
        id: row.get(0)?,
        book_id: row.get(1)?,
        page_index: row.get::<_, i64>(2)?.max(0) as u32,
        kind,
        rects,
        color_hex: row.get(5)?,
        contents: row.get(6)?,
        ink_strokes,
        created_at: row.get(8)?,
        updated_at: row.get(9)?,
    })
}

pub(crate) fn save_pdf_annotation_in(
    connection: &Connection,
    input: NewPdfAnnotation,
) -> Result<PdfAnnotationRecord, CoreError> {
    if input.rects.is_empty() && input.ink_strokes.is_empty() {
        return Err(CoreError::InvalidInput(
            "PDF annotation requires bounds or ink strokes".to_owned(),
        ));
    }
    let clean_rects: Vec<PdfRect> = input
        .rects
        .into_iter()
        .filter(|r| {
            r.x.is_finite()
                && r.y.is_finite()
                && r.width.is_finite()
                && r.height.is_finite()
                && r.width >= 0.0
                && r.height >= 0.0
        })
        .collect();
    let clean_strokes: Vec<PdfInkStroke> = input
        .ink_strokes
        .into_iter()
        .map(|s| PdfInkStroke {
            points: s
                .points
                .into_iter()
                .filter(|p| p.x.is_finite() && p.y.is_finite())
                .collect(),
        })
        .filter(|s| !s.points.is_empty())
        .collect();
    if clean_rects.is_empty() && clean_strokes.is_empty() {
        return Err(CoreError::InvalidInput(
            "PDF annotation coordinates were invalid".to_owned(),
        ));
    }

    let id = Uuid::new_v4().to_string();
    let now = unix_timestamp();
    let clean_color = normalize_color_hex(&input.color_hex);
    let clean_contents: String = input.contents.trim().chars().take(4000).collect();
    let bounds_json = serde_json::to_string(&clean_rects)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let ink_json = serde_json::to_string(&clean_strokes)
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let changed = connection
        .execute(
            "INSERT INTO pdf_annotations(
                id, book_id, page_index, kind, bounds_json, color_hex, contents, ink_strokes_json, created_at, updated_at
             )
             SELECT ?1, id, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9 FROM books WHERE id = ?2",
            params![
                id,
                input.book_id,
                i64::from(input.page_index),
                input.kind.as_str(),
                bounds_json,
                clean_color,
                clean_contents,
                ink_json,
                now
            ],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    Ok(PdfAnnotationRecord {
        id,
        book_id: input.book_id,
        page_index: input.page_index,
        kind: input.kind,
        rects: clean_rects,
        color_hex: clean_color,
        contents: clean_contents,
        ink_strokes: clean_strokes,
        created_at: now,
        updated_at: now,
    })
}

pub(crate) fn update_pdf_annotation_note_in(
    connection: &Connection,
    annotation_id: &str,
    contents: &str,
    color_hex: Option<String>,
) -> Result<PdfAnnotationRecord, CoreError> {
    let clean_contents: String = contents.trim().chars().take(4000).collect();
    let clean_color = color_hex.map(|c| normalize_color_hex(&c));
    let now = unix_timestamp();

    let changed = connection
        .execute(
            "UPDATE pdf_annotations
             SET contents = ?2,
                 color_hex = COALESCE(?3, color_hex),
                 updated_at = ?4
             WHERE id = ?1",
            params![annotation_id, clean_contents, clean_color, now],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput(
            "annotation was not found".to_owned(),
        ));
    }

    connection
        .query_row(
            "SELECT id, book_id, page_index, kind, bounds_json, color_hex, contents, ink_strokes_json, created_at, updated_at
             FROM pdf_annotations WHERE id = ?1",
            [annotation_id],
            row_to_annotation,
        )
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn list_pdf_annotations_in(
    connection: &Connection,
    book_id: &str,
) -> Result<Vec<PdfAnnotationRecord>, CoreError> {
    let mut stmt = connection
        .prepare(
            "SELECT id, book_id, page_index, kind, bounds_json, color_hex, contents, ink_strokes_json, created_at, updated_at
             FROM pdf_annotations
             WHERE book_id = ?1
             ORDER BY page_index ASC, created_at ASC",
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = stmt
        .query_map([book_id], row_to_annotation)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|error| CoreError::Storage(error.to_string()))
}

pub(crate) fn delete_pdf_annotation_in(
    connection: &Connection,
    annotation_id: &str,
) -> Result<(), CoreError> {
    let changed = connection
        .execute("DELETE FROM pdf_annotations WHERE id = ?1", [annotation_id])
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput(
            "annotation was not found".to_owned(),
        ));
    }
    Ok(())
}

pub(crate) fn export_pdf_annotations_in(
    connection: &Connection,
    book_id: &str,
    format: PdfAnnotationExportFormat,
) -> Result<String, CoreError> {
    let book_title: String = connection
        .query_row("SELECT title FROM books WHERE id = ?1", [book_id], |row| {
            row.get(0)
        })
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .ok_or_else(|| CoreError::InvalidInput("book was not found".to_owned()))?;
    let annotations = list_pdf_annotations_in(connection, book_id)?;

    match format {
        PdfAnnotationExportFormat::Json => {
            let envelope = PdfAnnotationExportEnvelope {
                version: 1,
                book_id: book_id.to_owned(),
                book_title,
                exported_at: unix_timestamp(),
                annotations,
            };
            serde_json::to_string_pretty(&envelope)
                .map_err(|error| CoreError::Storage(error.to_string()))
        }
        PdfAnnotationExportFormat::Markdown => {
            let mut md = format!("# Annotations — {book_title}\n\n");
            if annotations.is_empty() {
                md.push_str("_No annotations saved._\n");
                return Ok(md);
            }
            let mut current_page: Option<u32> = None;
            for item in annotations {
                if current_page != Some(item.page_index) {
                    current_page = Some(item.page_index);
                    md.push_str(&format!("## Page {}\n\n", item.page_index + 1));
                }
                let kind_label = item.kind.label();
                if item.contents.is_empty() {
                    md.push_str(&format!(
                        "- **{kind_label}** (`{}` · {} strokes)\n",
                        item.color_hex,
                        item.ink_strokes.len()
                    ));
                } else {
                    md.push_str(&format!(
                        "- **{kind_label}** (`{}`): {}\n",
                        item.color_hex, item.contents
                    ));
                }
            }
            Ok(md)
        }
    }
}

pub(crate) fn import_pdf_annotations_json_in(
    connection: &mut Connection,
    book_id: &str,
    json_payload: &str,
) -> Result<u32, CoreError> {
    let book_exists: bool = connection
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM books WHERE id = ?1)",
            [book_id],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if !book_exists {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    let envelope: PdfAnnotationExportEnvelope = serde_json::from_str(json_payload)
        .map_err(|error| CoreError::InvalidInput(format!("invalid annotation JSON: {error}")))?;
    if envelope.version != 1 {
        return Err(CoreError::InvalidInput(format!(
            "unsupported annotation export version: {}",
            envelope.version
        )));
    }

    let transaction = connection
        .transaction()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let mut imported = 0u32;
    for item in envelope.annotations {
        let bounds_json = serde_json::to_string(&item.rects)
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let ink_json = serde_json::to_string(&item.ink_strokes)
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        let clean_color = normalize_color_hex(&item.color_hex);
        let clean_contents: String = item.contents.trim().chars().take(4000).collect();

        transaction
            .execute(
                "INSERT INTO pdf_annotations(
                    id, book_id, page_index, kind, bounds_json, color_hex, contents, ink_strokes_json, created_at, updated_at
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                 ON CONFLICT(id) DO UPDATE SET
                    contents = excluded.contents,
                    color_hex = excluded.color_hex,
                    updated_at = excluded.updated_at",
                params![
                    item.id,
                    book_id,
                    i64::from(item.page_index),
                    item.kind.as_str(),
                    bounds_json,
                    clean_color,
                    clean_contents,
                    ink_json,
                    item.created_at,
                    item.updated_at
                ],
            )
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        imported += 1;
    }
    transaction
        .commit()
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    Ok(imported)
}

#[uniffi::export]
pub fn save_pdf_annotation(input: NewPdfAnnotation) -> Result<PdfAnnotationRecord, CoreError> {
    let connection = open_default_database()?;
    save_pdf_annotation_in(&connection, input)
}

#[uniffi::export]
pub fn update_pdf_annotation_note(
    annotation_id: String,
    contents: String,
    color_hex: Option<String>,
) -> Result<PdfAnnotationRecord, CoreError> {
    let connection = open_default_database()?;
    update_pdf_annotation_note_in(&connection, &annotation_id, &contents, color_hex)
}

#[uniffi::export]
pub fn list_pdf_annotations(book_id: String) -> Result<Vec<PdfAnnotationRecord>, CoreError> {
    let connection = open_default_database()?;
    list_pdf_annotations_in(&connection, &book_id)
}

#[uniffi::export]
pub fn delete_pdf_annotation(annotation_id: String) -> Result<(), CoreError> {
    let connection = open_default_database()?;
    delete_pdf_annotation_in(&connection, &annotation_id)
}

#[uniffi::export]
pub fn export_pdf_annotations(
    book_id: String,
    format: PdfAnnotationExportFormat,
) -> Result<String, CoreError> {
    let connection = open_default_database()?;
    export_pdf_annotations_in(&connection, &book_id, format)
}

#[uniffi::export]
pub fn import_pdf_annotations_json(
    book_id: String,
    json_payload: String,
) -> Result<u32, CoreError> {
    let mut connection = open_default_database()?;
    import_pdf_annotations_json_in(&mut connection, &book_id, &json_payload)
}

#[cfg(test)]
mod tests {
    use super::{
        NewPdfAnnotation, PdfAnnotationExportFormat, PdfAnnotationKind, PdfInkStroke, PdfPoint,
        PdfRect, delete_pdf_annotation_in, export_pdf_annotations_in,
        import_pdf_annotations_json_in, list_pdf_annotations_in, save_pdf_annotation_in,
        update_pdf_annotation_note_in,
    };
    use crate::library::open_database;

    fn seed_pdf(connection: &rusqlite::Connection, id: &str) {
        connection
            .execute(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES (?1, 'Sample Paper', 'pdf', '/tmp/paper.pdf', 512, 'pdf-hash', 100)",
                [id],
            )
            .unwrap();
    }

    #[test]
    fn persists_updates_exports_and_round_trips_pdf_annotations() {
        let db_path = std::env::temp_dir().join(format!(
            "moonreader-pdf-ann-{}.sqlite",
            uuid::Uuid::new_v4()
        ));
        let mut connection = open_database(&db_path).unwrap();
        seed_pdf(&connection, "pdf-1");

        let highlight = save_pdf_annotation_in(
            &connection,
            NewPdfAnnotation {
                book_id: "pdf-1".to_owned(),
                page_index: 0,
                kind: PdfAnnotationKind::Highlight,
                rects: vec![PdfRect {
                    x: 72.0,
                    y: 640.0,
                    width: 210.0,
                    height: 14.0,
                }],
                color_hex: "#ffe066".to_owned(),
                contents: "Key thesis statement".to_owned(),
                ink_strokes: vec![],
            },
        )
        .unwrap();
        assert_eq!(highlight.color_hex, "#FFE066");

        let ink = save_pdf_annotation_in(
            &connection,
            NewPdfAnnotation {
                book_id: "pdf-1".to_owned(),
                page_index: 2,
                kind: PdfAnnotationKind::Ink,
                rects: vec![PdfRect {
                    x: 100.0,
                    y: 200.0,
                    width: 50.0,
                    height: 20.0,
                }],
                color_hex: "not-a-color".to_owned(),
                contents: String::new(),
                ink_strokes: vec![PdfInkStroke {
                    points: vec![
                        PdfPoint { x: 100.0, y: 200.0 },
                        PdfPoint { x: 150.0, y: 220.0 },
                    ],
                }],
            },
        )
        .unwrap();
        assert_eq!(ink.ink_strokes.len(), 1);

        let updated = update_pdf_annotation_note_in(
            &connection,
            &highlight.id,
            "Updated thesis note",
            Some("#7cc4ff".to_owned()),
        )
        .unwrap();
        assert_eq!(updated.contents, "Updated thesis note");
        assert_eq!(updated.color_hex, "#7CC4FF");

        let md =
            export_pdf_annotations_in(&connection, "pdf-1", PdfAnnotationExportFormat::Markdown)
                .unwrap();
        assert!(md.contains("# Annotations — Sample Paper"));
        assert!(md.contains("## Page 1"));
        assert!(md.contains("Updated thesis note"));
        assert!(md.contains("1 strokes"));

        let json = export_pdf_annotations_in(&connection, "pdf-1", PdfAnnotationExportFormat::Json)
            .unwrap();
        delete_pdf_annotation_in(&connection, &highlight.id).unwrap();
        delete_pdf_annotation_in(&connection, &ink.id).unwrap();
        assert!(
            list_pdf_annotations_in(&connection, "pdf-1")
                .unwrap()
                .is_empty()
        );

        let restored_count =
            import_pdf_annotations_json_in(&mut connection, "pdf-1", &json).unwrap();
        assert_eq!(restored_count, 2);
        let restored = list_pdf_annotations_in(&connection, "pdf-1").unwrap();
        assert_eq!(restored.len(), 2);
        assert_eq!(restored[0].contents, "Updated thesis note");
        assert_eq!(restored[1].ink_strokes.len(), 1);

        drop(connection);
        let _ = std::fs::remove_file(db_path);
    }
}
