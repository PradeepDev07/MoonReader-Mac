//! Bounded, path-safe access to resources inside an EPUB archive.
use crate::CoreError;
use std::io::Read;
use zip::ZipArchive;

/// Maximum uncompressed size returned for one EPUB resource.
const MAX_RESOURCE_BYTES: u64 = 32 * 1024 * 1024;
const MAX_ARCHIVE_ENTRIES: usize = 20_000;

/// Bytes and a conservative MIME type for one EPUB resource.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubResource {
    pub bytes: Vec<u8>,
    pub media_type: String,
}

fn validate_member_path(path: &str) -> Result<(), CoreError> {
    if path.is_empty()
        || path.starts_with('/')
        || path.contains(char::from(92))
        || path.contains(':')
        || path.contains('?')
        || path.contains('#')
        || path.contains('%')
        || path
            .split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err(CoreError::InvalidInput(
            "unsafe EPUB resource path".to_owned(),
        ));
    }
    Ok(())
}

fn allowed_media_type(path: &str) -> Result<&'static str, CoreError> {
    let extension = path
        .rsplit('.')
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    match extension.as_str() {
        "xhtml" | "html" | "htm" => Ok("application/xhtml+xml"),
        "css" => Ok("text/css"),
        "png" => Ok("image/png"),
        "jpg" | "jpeg" => Ok("image/jpeg"),
        "gif" => Ok("image/gif"),
        "webp" => Ok("image/webp"),
        "woff" => Ok("font/woff"),
        "woff2" => Ok("font/woff2"),
        "ttf" => Ok("font/ttf"),
        "otf" => Ok("font/otf"),
        _ => Err(CoreError::UnsupportedFormat(extension)),
    }
}

/// Read one allow-listed EPUB resource without extracting it to disk.
#[uniffi::export]
pub fn read_epub_resource(
    file_path: String,
    member_path: String,
) -> Result<EpubResource, CoreError> {
    validate_member_path(&member_path)?;
    let media_type = allowed_media_type(&member_path)?;
    let file = std::fs::File::open(&file_path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;
    if archive.len() > MAX_ARCHIVE_ENTRIES {
        return Err(CoreError::Document(
            "EPUB contains too many archive entries".to_owned(),
        ));
    }

    let entry = archive.by_name(&member_path).map_err(|_| {
        CoreError::Document(format!("EPUB resource not found: {member_path}"))
    })?;
    if entry.is_dir()
        || entry.size() == 0
        || entry.size() > MAX_RESOURCE_BYTES
        || entry
            .unix_mode()
            .is_some_and(|mode| mode & 0o170000 == 0o120000)
    {
        return Err(CoreError::Document(
            "unsafe or oversized EPUB resource".to_owned(),
        ));
    }

    let mut bytes = Vec::with_capacity(entry.size() as usize);
    entry
        .take(MAX_RESOURCE_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| CoreError::Document(format!("cannot read EPUB resource: {error}")))?;
    if bytes.is_empty() || bytes.len() as u64 > MAX_RESOURCE_BYTES {
        return Err(CoreError::Document(
            "EPUB resource exceeds the size limit".to_owned(),
        ));
    }

    Ok(EpubResource {
        bytes,
        media_type: media_type.to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::read_epub_resource;
    use std::io::Write;

    #[test]
    fn reads_allowlisted_resource_with_mime_type() {
        let path = std::env::temp_dir().join(format!(
            "moonreader-resource-{}.epub",
            uuid::Uuid::new_v4()
        ));
        let file = std::fs::File::create(&path).unwrap();
        let mut archive = zip::ZipWriter::new(file);
        archive
            .start_file(
                "OPS/chapter.xhtml",
                zip::write::SimpleFileOptions::default(),
            )
            .unwrap();
        archive
            .write_all(b"<html><body>Chapter</body></html>")
            .unwrap();
        archive
            .start_file("OPS/style.css", zip::write::SimpleFileOptions::default())
            .unwrap();
        archive.write_all(b"body { color: black; }").unwrap();
        archive.finish().unwrap();

        let chapter = read_epub_resource(
            path.to_string_lossy().into_owned(),
            "OPS/chapter.xhtml".to_owned(),
        )
        .unwrap();
        assert_eq!(chapter.media_type, "application/xhtml+xml");
        assert!(String::from_utf8(chapter.bytes).unwrap().contains("Chapter"));

        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn rejects_traversal_active_content_and_missing_resources() {
        let path = std::env::temp_dir().join(format!(
            "moonreader-resource-{}.epub",
            uuid::Uuid::new_v4()
        ));
        let file = std::fs::File::create(&path).unwrap();
        let mut archive = zip::ZipWriter::new(file);
        archive
            .start_file(
                "OPS/chapter.xhtml",
                zip::write::SimpleFileOptions::default(),
            )
            .unwrap();
        archive.write_all(b"<html>safe</html>").unwrap();
        archive.finish().unwrap();
        let path_string = path.to_string_lossy().into_owned();

        assert!(
            read_epub_resource(path_string.clone(), "../secret.xhtml".to_owned()).is_err()
        );
        assert!(
            read_epub_resource(path_string.clone(), "OPS/script.js".to_owned()).is_err()
        );
        assert!(read_epub_resource(path_string, "OPS/missing.xhtml".to_owned()).is_err());
        let _ = std::fs::remove_file(path);
    }
}
