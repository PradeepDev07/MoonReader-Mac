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

/// Maximum bounds enforced for safe XML internal entity subsets.
const MAX_INTERNAL_ENTITIES: usize = 64;
const MAX_INTERNAL_ENTITY_BYTES: usize = 1024;
const MAX_TOTAL_ENTITY_BYTES: usize = 16 * 1024;
const XML_NODES_LIMIT: u32 = 500_000;

/// Strict XML parsing options rejecting all DTD declarations.
pub(crate) const STRICT_XML_OPTIONS: roxmltree::ParsingOptions = roxmltree::ParsingOptions {
    allow_dtd: false,
    nodes_limit: XML_NODES_LIMIT,
};

/// Bounded DTD-aware XML parsing options for EPUB/FB2 documents.
pub(crate) const SAFE_DTD_XML_OPTIONS: roxmltree::ParsingOptions = roxmltree::ParsingOptions {
    allow_dtd: true,
    nodes_limit: XML_NODES_LIMIT,
};

/// Parse XML strictly without allowing DTD or entity declarations.
pub(crate) fn parse_xml_strict<T>(
    raw: &str,
    context: &str,
    handler: impl FnOnce(roxmltree::Document<'_>) -> Result<T, CoreError>,
) -> Result<T, CoreError> {
    let doc = roxmltree::Document::parse_with_options(raw, STRICT_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("{context}: {error}")))?;
    handler(doc)
}

/// Skip a quoted string (`"..."` or `'...'`) starting at `idx`, returning the inner slice and next index.
fn scan_xml_quoted(bytes: &[u8], idx: usize) -> Option<(&[u8], usize)> {
    let quote = *bytes.get(idx)?;
    if quote != b'"' && quote != b'\'' {
        return None;
    }
    let mut pos = idx + 1;
    while pos < bytes.len() {
        if bytes[pos] == quote {
            return Some((&bytes[idx + 1..pos], pos + 1));
        }
        pos += 1;
    }
    None
}

fn skip_ws(bytes: &[u8], mut idx: usize) -> usize {
    while idx < bytes.len() && bytes[idx].is_ascii_whitespace() {
        idx += 1;
    }
    idx
}

fn scan_xml_name(bytes: &[u8], start: usize) -> Option<(&str, usize)> {
    let mut pos = start;
    while pos < bytes.len() {
        let b = bytes[pos];
        if b.is_ascii_whitespace() || matches!(b, b'>' | b'[' | b']' | b'<' | b'"' | b'\'' | b'%') {
            break;
        }
        pos += 1;
    }
    if pos == start {
        return None;
    }
    std::str::from_utf8(&bytes[start..pos])
        .ok()
        .map(|name| (name, pos))
}

fn validate_internal_entity_literal(literal: &[u8], context: &str) -> Result<(), CoreError> {
    if literal.len() > MAX_INTERNAL_ENTITY_BYTES {
        return Err(CoreError::Document(format!(
            "{context}: unsafe internal entity exceeds {MAX_INTERNAL_ENTITY_BYTES} byte limit"
        )));
    }
    if literal.contains(&b'%') {
        return Err(CoreError::Document(format!(
            "{context}: unsafe parameter entity reference inside entity literal"
        )));
    }
    let mut pos = 0;
    while pos < literal.len() {
        if literal[pos] == b'&' {
            let Some(semi_rel) = literal[pos + 1..].iter().position(|&b| b == b';') else {
                return Err(CoreError::Document(format!(
                    "{context}: malformed entity reference inside entity declaration"
                )));
            };
            let ref_name = &literal[pos + 1..pos + 1 + semi_rel];
            let is_safe_ref = ref_name.starts_with(b"#")
                || matches!(ref_name, b"amp" | b"lt" | b"gt" | b"quot" | b"apos");
            if !is_safe_ref {
                return Err(CoreError::Document(format!(
                    "{context}: unsafe recursive or chained entity declaration detected"
                )));
            }
            pos += semi_rel + 2;
        } else {
            pos += 1;
        }
    }
    Ok(())
}

/// Structurally validate any DOCTYPE prolog and internal subset before passing XML to `roxmltree`.
/// Returns `(body_start_offset, declared_entity_names)`.
fn validate_doctype_prolog(raw: &str, context: &str) -> Result<(usize, Vec<String>), CoreError> {
    let trimmed_raw = raw.strip_prefix('\u{FEFF}').unwrap_or(raw);
    let bom_offset = raw.len() - trimmed_raw.len();
    let bytes = trimmed_raw.as_bytes();
    let mut idx = 0;
    let mut declared_entities = Vec::new();
    let mut total_entity_bytes = 0usize;
    let mut saw_doctype = false;

    loop {
        idx = skip_ws(bytes, idx);
        if idx >= bytes.len() {
            return Ok((bom_offset + idx, declared_entities));
        }

        if bytes[idx..].starts_with(b"<?") {
            let Some(rel_end) = bytes[idx + 2..].windows(2).position(|w| w == b"?>") else {
                return Err(CoreError::Document(format!(
                    "{context}: malformed XML processing instruction"
                )));
            };
            idx = idx + 2 + rel_end + 2;
            continue;
        }

        if bytes[idx..].starts_with(b"<!--") {
            let Some(rel_end) = bytes[idx + 4..].windows(3).position(|w| w == b"-->") else {
                return Err(CoreError::Document(format!(
                    "{context}: malformed XML comment"
                )));
            };
            idx = idx + 4 + rel_end + 3;
            continue;
        }

        if bytes[idx..].starts_with(b"<!DOCTYPE") {
            if saw_doctype {
                return Err(CoreError::Document(format!(
                    "{context}: duplicate DOCTYPE declaration"
                )));
            }
            saw_doctype = true;
            idx += b"<!DOCTYPE".len();
            let ws_start = idx;
            idx = skip_ws(bytes, idx);
            if idx == ws_start {
                return Err(CoreError::Document(format!(
                    "{context}: malformed DOCTYPE declaration"
                )));
            }
            let Some((_root_name, next_idx)) = scan_xml_name(bytes, idx) else {
                return Err(CoreError::Document(format!(
                    "{context}: malformed DOCTYPE root name"
                )));
            };
            idx = skip_ws(bytes, next_idx);

            // Optional ExternalID (`PUBLIC "..." "..."` or `SYSTEM "..."`) is validated lexically
            // and never fetched over network or filesystem.
            if bytes[idx..].starts_with(b"PUBLIC") {
                idx += b"PUBLIC".len();
                let before = idx;
                idx = skip_ws(bytes, idx);
                if idx == before {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE PUBLIC identifier"
                    )));
                }
                let Some((_, after_pub)) = scan_xml_quoted(bytes, idx) else {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE PUBLIC literal"
                    )));
                };
                let before_sys = after_pub;
                idx = skip_ws(bytes, after_pub);
                if idx == before_sys {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE SYSTEM identifier"
                    )));
                }
                let Some((_, after_sys)) = scan_xml_quoted(bytes, idx) else {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE SYSTEM literal"
                    )));
                };
                idx = skip_ws(bytes, after_sys);
            } else if bytes[idx..].starts_with(b"SYSTEM") {
                idx += b"SYSTEM".len();
                let before = idx;
                idx = skip_ws(bytes, idx);
                if idx == before {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE SYSTEM identifier"
                    )));
                }
                let Some((_, after_sys)) = scan_xml_quoted(bytes, idx) else {
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE SYSTEM literal"
                    )));
                };
                idx = skip_ws(bytes, after_sys);
            }

            if bytes.get(idx) == Some(&b'[') {
                idx += 1;
                let mut closed_subset = false;
                while idx < bytes.len() {
                    idx = skip_ws(bytes, idx);
                    if idx >= bytes.len() {
                        break;
                    }
                    if bytes[idx] == b']' {
                        idx += 1;
                        closed_subset = true;
                        break;
                    }
                    if bytes[idx..].starts_with(b"<!--") {
                        let Some(rel_end) = bytes[idx + 4..].windows(3).position(|w| w == b"-->")
                        else {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed comment inside DOCTYPE"
                            )));
                        };
                        idx = idx + 4 + rel_end + 3;
                        continue;
                    }
                    if bytes[idx..].starts_with(b"<?") {
                        let Some(rel_end) = bytes[idx + 2..].windows(2).position(|w| w == b"?>")
                        else {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed PI inside DOCTYPE"
                            )));
                        };
                        idx = idx + 2 + rel_end + 2;
                        continue;
                    }
                    if bytes[idx..].starts_with(b"<!ENTITY") {
                        idx += b"<!ENTITY".len();
                        let ws_before = idx;
                        idx = skip_ws(bytes, idx);
                        if idx == ws_before {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed ENTITY declaration"
                            )));
                        }
                        if bytes.get(idx) == Some(&b'%') {
                            return Err(CoreError::Document(format!(
                                "{context}: unsafe parameter entity declaration detected"
                            )));
                        }
                        let Some((entity_name, after_name)) = scan_xml_name(bytes, idx) else {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed ENTITY name"
                            )));
                        };
                        let ws_after = after_name;
                        idx = skip_ws(bytes, after_name);
                        if idx == ws_after {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed ENTITY declaration"
                            )));
                        }
                        if bytes[idx..].starts_with(b"SYSTEM")
                            || bytes[idx..].starts_with(b"PUBLIC")
                        {
                            return Err(CoreError::Document(format!(
                                "{context}: unsafe external entity declaration detected"
                            )));
                        }
                        let Some((literal, after_lit)) = scan_xml_quoted(bytes, idx) else {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed ENTITY literal"
                            )));
                        };
                        validate_internal_entity_literal(literal, context)?;
                        if declared_entities.len() >= MAX_INTERNAL_ENTITIES {
                            return Err(CoreError::Document(format!(
                                "{context}: unsafe internal entity count exceeds limit"
                            )));
                        }
                        total_entity_bytes = total_entity_bytes.saturating_add(literal.len());
                        if total_entity_bytes > MAX_TOTAL_ENTITY_BYTES {
                            return Err(CoreError::Document(format!(
                                "{context}: unsafe internal entity total size exceeds limit"
                            )));
                        }
                        declared_entities.push(entity_name.to_owned());
                        idx = skip_ws(bytes, after_lit);
                        if bytes.get(idx) != Some(&b'>') {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed ENTITY closing bracket"
                            )));
                        }
                        idx += 1;
                        continue;
                    }
                    if bytes[idx..].starts_with(b"<!ELEMENT")
                        || bytes[idx..].starts_with(b"<!ATTLIST")
                        || bytes[idx..].starts_with(b"<!NOTATION")
                    {
                        idx += 2;
                        let mut closed_decl = false;
                        while idx < bytes.len() {
                            if bytes[idx] == b'"' || bytes[idx] == b'\'' {
                                let Some((_, after_q)) = scan_xml_quoted(bytes, idx) else {
                                    return Err(CoreError::Document(format!(
                                        "{context}: malformed quoted literal in DOCTYPE"
                                    )));
                                };
                                idx = after_q;
                            } else if bytes[idx] == b'>' {
                                idx += 1;
                                closed_decl = true;
                                break;
                            } else {
                                idx += 1;
                            }
                        }
                        if !closed_decl {
                            return Err(CoreError::Document(format!(
                                "{context}: malformed declaration inside DOCTYPE"
                            )));
                        }
                        continue;
                    }
                    return Err(CoreError::Document(format!(
                        "{context}: malformed DOCTYPE internal subset"
                    )));
                }
                if !closed_subset {
                    return Err(CoreError::Document(format!(
                        "{context}: unclosed DOCTYPE internal subset"
                    )));
                }
                idx = skip_ws(bytes, idx);
            }

            if bytes.get(idx) != Some(&b'>') {
                return Err(CoreError::Document(format!(
                    "{context}: malformed DOCTYPE declaration"
                )));
            }
            idx += 1;
            continue;
        }

        return Ok((bom_offset + idx, declared_entities));
    }
}

/// Normalize standard XHTML named entities in the document body without rewriting declared entities
/// or DOCTYPE headers, after validating DOCTYPE security bounds.
pub(crate) fn prepare_safe_dtd_xml<'a>(
    raw: &'a str,
    context: &str,
) -> Result<std::borrow::Cow<'a, str>, CoreError> {
    let (body_start, declared_entities) = validate_doctype_prolog(raw, context)?;

    const HTML_ENTITIES: [(&str, &str, &str); 21] = [
        ("nbsp", "&nbsp;", "&#160;"),
        ("mdash", "&mdash;", "&#8212;"),
        ("ndash", "&ndash;", "&#8211;"),
        ("hellip", "&hellip;", "&#8230;"),
        ("lsquo", "&lsquo;", "&#8216;"),
        ("rsquo", "&rsquo;", "&#8217;"),
        ("ldquo", "&ldquo;", "&#8220;"),
        ("rdquo", "&rdquo;", "&#8221;"),
        ("laquo", "&laquo;", "&#171;"),
        ("raquo", "&raquo;", "&#187;"),
        ("copy", "&copy;", "&#169;"),
        ("reg", "&reg;", "&#174;"),
        ("trade", "&trade;", "&#8482;"),
        ("bull", "&bull;", "&#8226;"),
        ("middot", "&middot;", "&#183;"),
        ("sect", "&sect;", "&#167;"),
        ("para", "&para;", "&#182;"),
        ("deg", "&deg;", "&#176;"),
        ("times", "&times;", "&#215;"),
        ("divide", "&divide;", "&#247;"),
        ("shy", "&shy;", "&#173;"),
    ];

    let body = &raw[body_start..];
    let needs_normalization = body.contains('&')
        && HTML_ENTITIES.iter().any(|(key, token, _)| {
            !declared_entities.iter().any(|d| d == key) && body.contains(token)
        });
    if !needs_normalization {
        return Ok(std::borrow::Cow::Borrowed(raw));
    }

    let mut normalized_body = body.to_owned();
    for (key, token, numeric) in HTML_ENTITIES {
        if !declared_entities.iter().any(|d| d == key) && normalized_body.contains(token) {
            normalized_body = normalized_body.replace(token, numeric);
        }
    }
    let mut combined = String::with_capacity(body_start + normalized_body.len());
    combined.push_str(&raw[..body_start]);
    combined.push_str(&normalized_body);
    Ok(std::borrow::Cow::Owned(combined))
}

/// Safely parse EPUB/FB2 XML with bounded DOCTYPE and internal-entity support.
pub(crate) fn parse_xml_with_safe_dtd<T>(
    raw: &str,
    context: &str,
    handler: impl FnOnce(roxmltree::Document<'_>) -> Result<T, CoreError>,
) -> Result<T, CoreError> {
    let prepared = prepare_safe_dtd_xml(raw, context)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_DTD_XML_OPTIONS)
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
