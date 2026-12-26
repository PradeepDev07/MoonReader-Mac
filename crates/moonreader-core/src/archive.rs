//! Bounded, traversal-safe ZIP archive inspection and entry reading.
use crate::CoreError;
use std::io::{Read, Seek};
use std::path::Path;
use zip::ZipArchive;

/// Default limits applied when inspecting untrusted eBook ZIP containers (EPUB, CBZ, DOCX, ODT).
#[derive(Debug, Clone, Copy)]
pub struct ArchiveLimits {
    pub max_entries: usize,
    pub max_entry_bytes: u64,
    pub max_total_uncompressed_bytes: u64,
    pub max_compression_ratio: u64,
}

impl Default for ArchiveLimits {
    fn default() -> Self {
        Self {
            max_entries: 20_000,
            max_entry_bytes: 32 * 1024 * 1024,
            max_total_uncompressed_bytes: 512 * 1024 * 1024,
            max_compression_ratio: 200,
        }
    }
}

/// Summary produced after validating a ZIP container against security limits.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ArchiveSummary {
    pub entry_count: u64,
    pub total_uncompressed_bytes: u64,
    pub total_compressed_bytes: u64,
    pub has_container_xml: bool,
}

/// Validate a member path inside a ZIP archive (rejecting traversal, backslashes, schemes, and null bytes).
pub fn validate_member_path(path: &str, allow_trailing_slash: bool) -> Result<(), CoreError> {
    let trimmed = if allow_trailing_slash {
        path.trim_end_matches('/')
    } else {
        path
    };
    if trimmed.is_empty()
        || trimmed.starts_with('/')
        || trimmed.contains('\0')
        || trimmed.contains('\\')
        || trimmed.contains(':')
        || trimmed.contains('?')
        || trimmed.contains('#')
        || trimmed.contains('%')
        || trimmed
            .split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err(CoreError::InvalidInput(
            "unsafe archive member path".to_owned(),
        ));
    }
    Ok(())
}

/// Verify that an archive entry is not a symlink, directory, or zip-bomb ratio outlier.
pub fn validate_entry_header(
    name: &str,
    is_dir: bool,
    unix_mode: Option<u32>,
    uncompressed_size: u64,
    compressed_size: u64,
    limits: ArchiveLimits,
) -> Result<(), CoreError> {
    validate_member_path(name, is_dir)?;
    if unix_mode.is_some_and(|mode| mode & 0o170000 == 0o120000) {
        return Err(CoreError::Document(format!(
            "archive entry is an unsafe symlink: {name}"
        )));
    }
    if uncompressed_size > limits.max_entry_bytes {
        return Err(CoreError::Document(format!(
            "archive entry exceeds size limit: {name}"
        )));
    }
    if uncompressed_size > 64 * 1024 {
        let suspicious_ratio = compressed_size == 0
            || (uncompressed_size / compressed_size) > limits.max_compression_ratio;
        if suspicious_ratio {
            return Err(CoreError::Document(format!(
                "archive entry exceeds safe compression ratio: {name}"
            )));
        }
    }
    Ok(())
}

/// Inspect every entry header of an untrusted ZIP container before parsing or reading resources.
pub fn inspect_zip_file(path: &Path, limits: ArchiveLimits) -> Result<ArchiveSummary, CoreError> {
    let file = std::fs::File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open archive: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid ZIP archive: {error}")))?;
    if archive.len() > limits.max_entries {
        return Err(CoreError::Document(
            "archive contains too many entries".to_owned(),
        ));
    }

    let mut total_uncompressed: u64 = 0;
    let mut total_compressed: u64 = 0;
    let mut has_container_xml = false;

    for index in 0..archive.len() {
        let entry = archive
            .by_index_raw(index)
            .map_err(|error| CoreError::Document(format!("corrupt archive entry: {error}")))?;
        let name = entry.name().to_owned();
        let is_dir = entry.is_dir();
        let unix_mode = entry.unix_mode();
        let size = entry.size();
        let compressed_size = entry.compressed_size();

        validate_entry_header(&name, is_dir, unix_mode, size, compressed_size, limits)?;

        if name == "META-INF/container.xml" && !is_dir {
            has_container_xml = true;
        }
        total_uncompressed = total_uncompressed
            .checked_add(size)
            .ok_or_else(|| CoreError::Document("archive size overflow".to_owned()))?;
        if total_uncompressed > limits.max_total_uncompressed_bytes {
            return Err(CoreError::Document(
                "archive total uncompressed size exceeds safety limit".to_owned(),
            ));
        }
        total_compressed = total_compressed.saturating_add(compressed_size);
    }

    Ok(ArchiveSummary {
        entry_count: archive.len() as u64,
        total_uncompressed_bytes: total_uncompressed,
        total_compressed_bytes: total_compressed,
        has_container_xml,
    })
}

/// Read a single non-directory entry with hard header and streaming-read byte caps.
pub fn read_bounded_entry<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    member_path: &str,
    max_bytes: u64,
) -> Result<Vec<u8>, CoreError> {
    let limits = ArchiveLimits {
        max_entry_bytes: max_bytes,
        ..Default::default()
    };

    let entry = archive
        .by_name(member_path)
        .map_err(|_| CoreError::Document(format!("archive resource not found: {member_path}")))?;
    if entry.is_dir() || entry.size() == 0 {
        return Err(CoreError::Document(format!(
            "invalid or empty archive resource: {member_path}"
        )));
    }
    validate_entry_header(
        entry.name(),
        false,
        entry.unix_mode(),
        entry.size(),
        entry.compressed_size(),
        limits,
    )?;

    let reserve = usize::try_from(entry.size().min(1024 * 1024)).unwrap_or(1024 * 1024);
    let mut bytes = Vec::with_capacity(reserve);
    entry
        .take(max_bytes + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| CoreError::Document(format!("cannot read archive resource: {error}")))?;
    if bytes.is_empty() || bytes.len() as u64 > max_bytes {
        return Err(CoreError::Document(format!(
            "archive resource exceeds size limit: {member_path}"
        )));
    }
    Ok(bytes)
}

/// Parsing options allowing standard document DOCTYPE declarations while bounding XML node count.
pub(crate) const SAFE_XML_OPTIONS: roxmltree::ParsingOptions = roxmltree::ParsingOptions {
    allow_dtd: true,
    nodes_limit: 500_000,
};

/// Reject custom `<!ENTITY` declarations and replace common XHTML named entities with numeric forms.
pub(crate) fn prepare_safe_xml(raw: &str) -> Result<std::borrow::Cow<'_, str>, CoreError> {
    if raw
        .as_bytes()
        .windows(8)
        .any(|window| window.eq_ignore_ascii_case(b"<!entity"))
    {
        return Err(CoreError::Document(
            "unsafe XML entity declaration detected".to_owned(),
        ));
    }

    const HTML_ENTITIES: [(&str, &str); 21] = [
        ("&nbsp;", "&#160;"),
        ("&mdash;", "&#8212;"),
        ("&ndash;", "&#8211;"),
        ("&hellip;", "&#8230;"),
        ("&lsquo;", "&#8216;"),
        ("&rsquo;", "&#8217;"),
        ("&ldquo;", "&#8220;"),
        ("&rdquo;", "&#8221;"),
        ("&laquo;", "&#171;"),
        ("&raquo;", "&#187;"),
        ("&copy;", "&#169;"),
        ("&reg;", "&#174;"),
        ("&trade;", "&#8482;"),
        ("&bull;", "&#8226;"),
        ("&middot;", "&#183;"),
        ("&sect;", "&#167;"),
        ("&para;", "&#182;"),
        ("&deg;", "&#176;"),
        ("&times;", "&#215;"),
        ("&divide;", "&#247;"),
        ("&shy;", "&#173;"),
    ];

    if !raw.contains('&') || !HTML_ENTITIES.iter().any(|(name, _)| raw.contains(name)) {
        return Ok(std::borrow::Cow::Borrowed(raw));
    }

    let mut normalized = raw.to_owned();
    for (name, numeric) in HTML_ENTITIES {
        if normalized.contains(name) {
            normalized = normalized.replace(name, numeric);
        }
    }
    Ok(std::borrow::Cow::Owned(normalized))
}

/// Safely parse untrusted XML with DTD header support while blocking entity expansion declarations.
pub(crate) fn parse_xml_with<T>(
    raw: &str,
    context: &str,
    handler: impl FnOnce(roxmltree::Document<'_>) -> Result<T, CoreError>,
) -> Result<T, CoreError> {
    let prepared = prepare_safe_xml(raw)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("{context}: {error}")))?;
    handler(doc)
}

/// Validate an EPUB container archive and return its entry/size summary.
#[uniffi::export]
pub fn inspect_epub_archive(file_path: String) -> Result<ArchiveSummary, CoreError> {
    let summary = inspect_zip_file(Path::new(&file_path), ArchiveLimits::default())?;
    if !summary.has_container_xml {
        return Err(CoreError::Document(
            "EPUB archive is missing META-INF/container.xml".to_owned(),
        ));
    }
    Ok(summary)
}

#[cfg(test)]
mod tests {
    use super::{ArchiveLimits, inspect_epub_archive, inspect_zip_file, validate_member_path};
    use std::io::Write;
    use zip::CompressionMethod;
    use zip::write::SimpleFileOptions;

    #[test]
    fn rejects_traversal_and_unsafe_paths() {
        assert!(validate_member_path("OPS/chapter.xhtml", false).is_ok());
        assert!(validate_member_path("OPS/", true).is_ok());
        assert!(validate_member_path("../secret.xhtml", false).is_err());
        assert!(validate_member_path("OPS/../secret.xhtml", false).is_err());
        assert!(validate_member_path("/etc/passwd", false).is_err());
        assert!(validate_member_path("OPS\\secret.xhtml", false).is_err());
        assert!(validate_member_path("http://evil.com/a", false).is_err());
        assert!(validate_member_path("OPS/file\0.xhtml", false).is_err());
    }

    #[test]
    fn rejects_zip_bomb_compression_ratio_and_total_limit() {
        let path =
            std::env::temp_dir().join(format!("moonreader-bomb-{}.epub", uuid::Uuid::new_v4()));
        let file = std::fs::File::create(&path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        writer
            .start_file("META-INF/container.xml", options)
            .unwrap();
        writer
            .write_all(br#"<container><rootfiles><rootfile full-path="package.opf"/></rootfiles></container>"#)
            .unwrap();
        writer.start_file("OPS/zeros.xhtml", options).unwrap();
        // 2 MiB of identical zero bytes compresses down to ~2 KiB -> ratio > 1000x
        writer.write_all(&vec![b'0'; 2 * 1024 * 1024]).unwrap();
        writer.finish().unwrap();

        let err = inspect_epub_archive(path.to_string_lossy().into_owned()).unwrap_err();
        assert!(err.to_string().contains("compression ratio"));

        let small_limits = ArchiveLimits {
            max_entries: 10,
            max_entry_bytes: 1024,
            max_total_uncompressed_bytes: 2048,
            max_compression_ratio: 10_000,
        };
        assert!(inspect_zip_file(&path, small_limits).is_err());
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn rejects_traversal_entry_in_archive() {
        let path = std::env::temp_dir().join(format!(
            "moonreader-traversal-{}.epub",
            uuid::Uuid::new_v4()
        ));
        let file = std::fs::File::create(&path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let options = SimpleFileOptions::default();
        writer.start_file("../../escape.txt", options).unwrap();
        writer.write_all(b"evil").unwrap();
        writer.finish().unwrap();

        assert!(inspect_zip_file(&path, ArchiveLimits::default()).is_err());
        let _ = std::fs::remove_file(path);
    }
}
