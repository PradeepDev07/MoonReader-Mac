//! Atomic SQLite backup/restore, WAL crash recovery, integrity verification,
//! and missing-file relinking.
use crate::CoreError;
use crate::archive::{ArchiveLimits, inspect_zip_file, read_bounded_entry};
use crate::library::{
    BOOK_COLUMNS, BookRecord, cover_directory, database_path, open_database, record_from_row,
    unix_timestamp,
};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use zip::ZipArchive;
use zip::write::SimpleFileOptions;

const MAX_BACKUP_DB_BYTES: u64 = 512 * 1024 * 1024;
const MAX_BACKUP_COVER_BYTES: u64 = 16 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct BackupSummary {
    pub archive_path: String,
    pub schema_version: i64,
    pub book_count: u64,
    pub cover_count: u64,
    pub database_blake3: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MissingBookEntry {
    pub book_id: String,
    pub title: String,
    pub expected_path: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryIntegrityReport {
    pub database_ok: bool,
    pub integrity_message: String,
    pub total_books: u64,
    pub missing_books: Vec<MissingBookEntry>,
}

#[derive(Debug, Serialize, Deserialize)]
struct BackupManifest {
    version: u32,
    schema_version: i64,
    book_count: u64,
    cover_count: u64,
    database_blake3: String,
    created_at: i64,
}

fn hash_file_blake3(path: &Path) -> Result<String, CoreError> {
    let mut file = File::open(path)
        .map_err(|error| CoreError::Storage(format!("cannot open file for hashing: {error}")))?;
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0_u8; 64 * 1024];
    loop {
        let count = file
            .read(&mut buf)
            .map_err(|error| CoreError::Storage(error.to_string()))?;
        if count == 0 {
            break;
        }
        hasher.update(&buf[..count]);
    }
    Ok(hasher.finalize().to_hex().to_string())
}

pub(crate) fn create_backup_from(
    db_path: &Path,
    covers_dir: &Path,
    destination_zip: &Path,
) -> Result<BackupSummary, CoreError> {
    let source_conn = open_database(db_path)?;
    let staging_dir = std::env::temp_dir().join(format!("moonreader-bk-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&staging_dir).map_err(|error| {
        CoreError::Storage(format!("cannot create backup staging dir: {error}"))
    })?;
    let snapshot_path = staging_dir.join("moonreader.sqlite");

    source_conn
        .execute("VACUUM INTO ?1", [snapshot_path.to_string_lossy().as_ref()])
        .map_err(|error| CoreError::Storage(format!("SQLite backup failed: {error}")))?;

    let schema_version: i64 = source_conn
        .query_row(
            "SELECT COALESCE(MAX(version), 0) FROM schema_migrations",
            [],
            |row| row.get(0),
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let book_count: u64 = source_conn
        .query_row("SELECT COUNT(*) FROM books", [], |row| row.get::<_, i64>(0))
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .max(0) as u64;
    drop(source_conn);

    let db_hash = hash_file_blake3(&snapshot_path)?;
    let created_at = unix_timestamp();

    if let Some(parent) = destination_zip.parent() {
        std::fs::create_dir_all(parent).map_err(|error| CoreError::Storage(error.to_string()))?;
    }
    let temp_zip = destination_zip.with_extension(format!("tmp-{}", uuid::Uuid::new_v4()));
    let zip_file = File::create(&temp_zip)
        .map_err(|error| CoreError::Storage(format!("cannot create backup archive: {error}")))?;
    let mut writer = zip::ZipWriter::new(zip_file);
    let options = SimpleFileOptions::default();

    let mut cover_count = 0u64;
    if covers_dir.is_dir()
        && let Ok(entries) = std::fs::read_dir(covers_dir)
    {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_file()
                && let Some(file_name) = path.file_name().and_then(|s| s.to_str())
                && matches!(
                    path.extension().and_then(|s| s.to_str()),
                    Some("png" | "jpg" | "gif" | "webp")
                )
            {
                let bytes =
                    std::fs::read(&path).map_err(|error| CoreError::Storage(error.to_string()))?;
                if (bytes.len() as u64) <= MAX_BACKUP_COVER_BYTES {
                    writer
                        .start_file(format!("covers/{file_name}"), options)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                    writer
                        .write_all(&bytes)
                        .map_err(|error| CoreError::Storage(error.to_string()))?;
                    cover_count += 1;
                }
            }
        }
    }

    let manifest = BackupManifest {
        version: 1,
        schema_version,
        book_count,
        cover_count,
        database_blake3: db_hash.clone(),
        created_at,
    };
    let manifest_bytes = serde_json::to_vec_pretty(&manifest)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    writer
        .start_file("manifest.json", options)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    writer
        .write_all(&manifest_bytes)
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let db_bytes =
        std::fs::read(&snapshot_path).map_err(|error| CoreError::Storage(error.to_string()))?;
    writer
        .start_file("moonreader.sqlite", options)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    writer
        .write_all(&db_bytes)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    writer
        .finish()
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    std::fs::rename(&temp_zip, destination_zip)
        .map_err(|error| CoreError::Storage(format!("cannot finalize backup archive: {error}")))?;
    let _ = std::fs::remove_dir_all(&staging_dir);

    Ok(BackupSummary {
        archive_path: destination_zip.to_string_lossy().into_owned(),
        schema_version,
        book_count,
        cover_count,
        database_blake3: db_hash,
        created_at,
    })
}

pub(crate) fn restore_backup_into(
    archive_path: &Path,
    target_db_path: &Path,
    target_covers_dir: &Path,
) -> Result<BackupSummary, CoreError> {
    inspect_zip_file(archive_path, ArchiveLimits::default())?;
    let file = File::open(archive_path)
        .map_err(|error| CoreError::Document(format!("cannot open backup archive: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid backup archive: {error}")))?;

    let manifest_bytes = read_bounded_entry(&mut archive, "manifest.json", 1024 * 1024)?;
    let manifest: BackupManifest = serde_json::from_slice(&manifest_bytes)
        .map_err(|error| CoreError::Document(format!("invalid backup manifest: {error}")))?;
    if manifest.version != 1 {
        return Err(CoreError::Document(format!(
            "unsupported backup version: {}",
            manifest.version
        )));
    }

    let db_bytes = read_bounded_entry(&mut archive, "moonreader.sqlite", MAX_BACKUP_DB_BYTES)?;
    let actual_hash = blake3::hash(&db_bytes).to_hex().to_string();
    if actual_hash != manifest.database_blake3 {
        return Err(CoreError::Document(
            "backup database checksum mismatch; archive may be corrupted".to_owned(),
        ));
    }

    let staging_dir =
        std::env::temp_dir().join(format!("moonreader-restore-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&staging_dir).map_err(|error| CoreError::Storage(error.to_string()))?;
    let staged_db = staging_dir.join("moonreader.sqlite");
    std::fs::write(&staged_db, &db_bytes).map_err(|error| CoreError::Storage(error.to_string()))?;

    // Validate SQLite integrity and schema compatibility on the staged file BEFORE touching live data.
    {
        let staged_conn = open_database(&staged_db)?;
        let integrity: String = staged_conn
            .query_row("PRAGMA integrity_check(1)", [], |row| row.get(0))
            .map_err(|error| CoreError::Storage(format!("backup SQLite check failed: {error}")))?;
        if integrity != "ok" {
            let _ = std::fs::remove_dir_all(&staging_dir);
            return Err(CoreError::Document(format!(
                "backup database failed integrity check: {integrity}"
            )));
        }
    }

    if let Some(parent) = target_db_path.parent() {
        std::fs::create_dir_all(parent).map_err(|error| CoreError::Storage(error.to_string()))?;
    }
    if target_db_path.exists() {
        let safety_copy =
            target_db_path.with_extension(format!("pre-restore-{}.sqlite", unix_timestamp()));
        std::fs::copy(target_db_path, &safety_copy).map_err(|error| {
            CoreError::Storage(format!("could not create pre-restore safety copy: {error}"))
        })?;
    }

    // Remove stale WAL/SHM sidecars if present before replacing the main SQLite file.
    let _ = std::fs::remove_file(format!("{}-wal", target_db_path.display()));
    let _ = std::fs::remove_file(format!("{}-shm", target_db_path.display()));
    std::fs::copy(&staged_db, target_db_path)
        .map_err(|error| CoreError::Storage(format!("failed to replace database: {error}")))?;

    std::fs::create_dir_all(target_covers_dir)
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let mut restored_covers = 0u64;
    let cover_names: Vec<String> = (0..archive.len())
        .filter_map(|idx| archive.by_index_raw(idx).ok().map(|e| e.name().to_owned()))
        .filter(|name| name.starts_with("covers/") && name.len() > "covers/".len())
        .collect();
    for name in cover_names {
        if let Some(filename) = name.strip_prefix("covers/")
            && !filename.contains('/')
            && !filename.contains("..")
            && let Ok(bytes) = read_bounded_entry(&mut archive, &name, MAX_BACKUP_COVER_BYTES)
        {
            let _ = std::fs::write(target_covers_dir.join(filename), bytes);
            restored_covers += 1;
        }
    }

    let _ = std::fs::remove_dir_all(&staging_dir);
    Ok(BackupSummary {
        archive_path: archive_path.to_string_lossy().into_owned(),
        schema_version: manifest.schema_version,
        book_count: manifest.book_count,
        cover_count: restored_covers,
        database_blake3: actual_hash,
        created_at: manifest.created_at,
    })
}

pub(crate) fn verify_library_integrity_in(
    connection: &Connection,
) -> Result<LibraryIntegrityReport, CoreError> {
    let _ = connection.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
    let integrity_message: String = connection
        .query_row("PRAGMA integrity_check(1)", [], |row| row.get(0))
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let database_ok = integrity_message == "ok";

    let mut stmt = connection
        .prepare("SELECT id, title, file_path FROM books ORDER BY title COLLATE NOCASE")
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    let rows = stmt
        .query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
            ))
        })
        .map_err(|error| CoreError::Storage(error.to_string()))?;

    let mut total_books = 0u64;
    let mut missing_books = Vec::new();
    for item in rows {
        let (book_id, title, expected_path) =
            item.map_err(|error| CoreError::Storage(error.to_string()))?;
        total_books += 1;
        if !Path::new(&expected_path).is_file() {
            missing_books.push(MissingBookEntry {
                book_id,
                title,
                expected_path,
            });
        }
    }

    Ok(LibraryIntegrityReport {
        database_ok,
        integrity_message,
        total_books,
        missing_books,
    })
}

pub(crate) fn relink_book_file_in(
    connection: &Connection,
    book_id: &str,
    new_file_path: &Path,
) -> Result<BookRecord, CoreError> {
    let metadata = std::fs::metadata(new_file_path).map_err(|error| {
        CoreError::InvalidInput(format!("cannot access relinked file: {error}"))
    })?;
    if !metadata.is_file() {
        return Err(CoreError::InvalidInput(
            "selected path is not a regular file".to_owned(),
        ));
    }
    let canonical = std::fs::canonicalize(new_file_path)
        .map_err(|error| CoreError::InvalidInput(error.to_string()))?;
    let canonical_str = canonical.to_string_lossy().into_owned();
    let new_hash = hash_file_blake3(&canonical)?;
    let new_size = metadata.len() as i64;

    let changed = connection
        .execute(
            "UPDATE books SET file_path = ?2, file_size = ?3, content_hash = ?4 WHERE id = ?1",
            params![book_id, canonical_str, new_size, new_hash],
        )
        .map_err(|error| CoreError::Storage(error.to_string()))?;
    if changed == 0 {
        return Err(CoreError::InvalidInput("book was not found".to_owned()));
    }

    connection
        .query_row(
            &format!("SELECT {BOOK_COLUMNS} FROM books WHERE id = ?1"),
            [book_id],
            record_from_row,
        )
        .optional()
        .map_err(|error| CoreError::Storage(error.to_string()))?
        .ok_or_else(|| CoreError::InvalidInput("book was not found".to_owned()))
}

#[uniffi::export]
pub fn create_library_backup(destination_path: String) -> Result<BackupSummary, CoreError> {
    create_backup_from(
        &database_path()?,
        &cover_directory()?,
        Path::new(&destination_path),
    )
}

#[uniffi::export]
pub fn restore_library_backup(archive_path: String) -> Result<BackupSummary, CoreError> {
    restore_backup_into(
        Path::new(&archive_path),
        &database_path()?,
        &cover_directory()?,
    )
}

#[uniffi::export]
pub fn verify_library_integrity() -> Result<LibraryIntegrityReport, CoreError> {
    let connection = open_database(&database_path()?)?;
    verify_library_integrity_in(&connection)
}

#[uniffi::export]
pub fn relink_book_file(book_id: String, new_file_path: String) -> Result<BookRecord, CoreError> {
    let connection = open_database(&database_path()?)?;
    relink_book_file_in(&connection, &book_id, Path::new(&new_file_path))
}

#[cfg(test)]
mod tests {
    use super::{
        create_backup_from, relink_book_file_in, restore_backup_into, verify_library_integrity_in,
    };
    use crate::library::{BookFormat, open_database};
    use crate::library_tools::{
        NewSmartCollection, create_smart_collection_in, evaluate_smart_collection_in,
        find_duplicate_groups_in,
    };
    use crate::reader::{get_advanced_reading_statistics_at, record_reading_session_in};
    use std::io::Write;
    use std::time::Instant;

    #[test]
    fn creates_verifies_and_restores_atomic_backup_with_safety_copy() {
        let root =
            std::env::temp_dir().join(format!("moonreader-bk-test-{}", uuid::Uuid::new_v4()));
        let db_path = root.join("moonreader.sqlite");
        let covers_dir = root.join("covers");
        let backup_zip = root.join("library.mrbackup");
        std::fs::create_dir_all(&covers_dir).unwrap();
        std::fs::write(covers_dir.join("b1.png"), b"\x89PNG\r\n\x1a\ncover").unwrap();

        let book_file = root.join("sample.txt");
        std::fs::write(&book_file, b"Sample book content").unwrap();

        {
            let conn = open_database(&db_path).unwrap();
            conn.execute(
                "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
                 VALUES ('b1', 'Backup Test', 'txt', ?1, 19, 'hash-1', 100)",
                [book_file.to_str().unwrap()],
            )
            .unwrap();
        }

        let summary = create_backup_from(&db_path, &covers_dir, &backup_zip).unwrap();
        assert_eq!(summary.book_count, 1);
        assert_eq!(summary.cover_count, 1);

        // Mutate live database, then restore and ensure original data returns + safety copy exists.
        {
            let conn = open_database(&db_path).unwrap();
            conn.execute("DELETE FROM books", []).unwrap();
        }

        let restored = restore_backup_into(&backup_zip, &db_path, &covers_dir).unwrap();
        assert_eq!(restored.book_count, 1);
        let conn = open_database(&db_path).unwrap();
        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM books", [], |row| row.get(0))
            .unwrap();
        assert_eq!(count, 1);

        let safety_files = std::fs::read_dir(&root)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().contains("pre-restore"))
            .count();
        assert_eq!(safety_files, 1);

        drop(conn);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn rejects_corrupted_backup_checksum_and_handles_missing_relinked_files() {
        let root = std::env::temp_dir().join(format!("moonreader-rel-{}", uuid::Uuid::new_v4()));
        let db_path = root.join("moonreader.sqlite");
        let covers_dir = root.join("covers");
        std::fs::create_dir_all(&covers_dir).unwrap();

        let corrupt_zip = root.join("corrupt.mrbackup");
        {
            let f = std::fs::File::create(&corrupt_zip).unwrap();
            let mut w = zip::ZipWriter::new(f);
            let opts = zip::write::SimpleFileOptions::default();
            w.start_file("manifest.json", opts).unwrap();
            w.write_all(br#"{"version":1,"schema_version":8,"book_count":0,"cover_count":0,"database_blake3":"0000","created_at":1}"#).unwrap();
            w.start_file("moonreader.sqlite", opts).unwrap();
            w.write_all(b"not-a-valid-db").unwrap();
            w.finish().unwrap();
        }
        assert!(restore_backup_into(&corrupt_zip, &db_path, &covers_dir).is_err());

        let conn = open_database(&db_path).unwrap();
        conn.execute(
            "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at)
             VALUES ('m1', 'Moved Book', 'txt', '/nonexistent/moved.txt', 10, 'oldhash', 100)",
            [],
        )
        .unwrap();
        let report = verify_library_integrity_in(&conn).unwrap();
        assert!(report.database_ok);
        assert_eq!(report.missing_books.len(), 1);
        assert_eq!(report.missing_books[0].book_id, "m1");

        let relocated = root.join("relocated.txt");
        std::fs::write(&relocated, b"Relocated contents").unwrap();
        let updated = relink_book_file_in(&conn, "m1", &relocated).unwrap();
        assert!(updated.file_path.ends_with("relocated.txt"));
        assert!(
            verify_library_integrity_in(&conn)
                .unwrap()
                .missing_books
                .is_empty()
        );

        drop(conn);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn large_library_10k_books_queries_perform_within_budget() {
        let db_path =
            std::env::temp_dir().join(format!("moonreader-10k-{}.sqlite", uuid::Uuid::new_v4()));
        let mut conn = open_database(&db_path).unwrap();

        let start_seed = Instant::now();
        {
            let tx = conn.transaction().unwrap();
            for i in 0..10_000_u32 {
                let id = format!("book-{i}");
                let title = format!("Volume {i} Collection");
                let path = format!("/library/vol-{i}.epub");
                let hash = format!("hash-{i}");
                let author = if i % 5 == 0 {
                    Some("Shared Author")
                } else {
                    Some("Other Author")
                };
                tx.execute(
                    "INSERT INTO books(id, title, format, file_path, file_size, content_hash, imported_at, author)
                     VALUES (?1, ?2, 'epub', ?3, 1024, ?4, ?5, ?6)",
                    rusqlite::params![id, title, path, hash, i64::from(i), author],
                )
                .unwrap();
            }
            tx.commit().unwrap();
        }
        assert!(start_seed.elapsed().as_secs_f64() < 5.0);

        record_reading_session_in(&conn, "book-42", 1000, 1600, 0.5).unwrap();
        let rule = create_smart_collection_in(
            &conn,
            NewSmartCollection {
                name: "Shared Author Volume 99".to_owned(),
                query_text: "Volume 990".to_owned(),
                format_filter: Some(BookFormat::Epub),
                author_filter: Some("Shared".to_owned()),
                tag_id: None,
                unread_only: true,
                in_progress_only: false,
            },
        )
        .unwrap();

        let q_start = Instant::now();
        let matches = evaluate_smart_collection_in(&conn, &rule.id).unwrap();
        let dups = find_duplicate_groups_in(&conn).unwrap();
        let stats = get_advanced_reading_statistics_at(&conn, 2000).unwrap();
        let elapsed = q_start.elapsed().as_secs_f64();

        assert!(!matches.is_empty());
        assert!(dups.is_empty());
        assert_eq!(stats.summary.total_reading_seconds, 600);
        assert!(
            elapsed < 2.0,
            "10k book query budget exceeded: {elapsed:.3}s"
        );

        drop(conn);
        let _ = std::fs::remove_file(db_path);
    }
}
