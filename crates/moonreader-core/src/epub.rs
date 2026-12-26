//! Bounded, path-safe access and sanitization for resources inside an EPUB archive.
use crate::CoreError;
use crate::archive::{ArchiveLimits, read_bounded_entry, validate_member_path};
use zip::ZipArchive;

/// Maximum uncompressed size returned for one EPUB resource.
const MAX_RESOURCE_BYTES: u64 = 32 * 1024 * 1024;

/// Bytes and a conservative MIME type for one EPUB resource.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EpubResource {
    pub bytes: Vec<u8>,
    pub media_type: String,
}

fn allowed_media_type(path: &str) -> Result<&'static str, CoreError> {
    let extension = path
        .rsplit('.')
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    match extension.as_str() {
        "xhtml" => Ok("application/xhtml+xml"),
        "html" | "htm" => Ok("text/html"),
        "css" => Ok("text/css"),
        "png" => Ok("image/png"),
        "jpg" | "jpeg" => Ok("image/jpeg"),
        "gif" => Ok("image/gif"),
        "webp" => Ok("image/webp"),
        "svg" => Ok("image/svg+xml"),
        "woff" => Ok("font/woff"),
        "woff2" => Ok("font/woff2"),
        "ttf" => Ok("font/ttf"),
        "otf" => Ok("font/otf"),
        _ => Err(CoreError::UnsupportedFormat(extension)),
    }
}

/// Remove active script blocks, dangerous tags, inline event handlers, and unsafe URL schemes
/// from EPUB markup while preserving safe document structure and internal asset references.
pub fn sanitize_markup(bytes: &[u8]) -> Vec<u8> {
    let input = String::from_utf8_lossy(bytes);
    let stripped_blocks = strip_blocked_elements(&input);
    let sanitized_tags = sanitize_tag_attributes(&stripped_blocks);
    sanitized_tags.into_bytes()
}

/// Neutralize remote `@import`, remote `url(...)`, and legacy `expression(...)` in CSS.
pub fn sanitize_css(bytes: &[u8]) -> Vec<u8> {
    let input = String::from_utf8_lossy(bytes);
    let mut output = String::with_capacity(input.len());
    let lower = input.to_ascii_lowercase();
    let mut cursor = 0;

    while cursor < input.len() {
        let rest_lower = &lower[cursor..];
        if rest_lower.starts_with("@import") {
            if let Some(semi) = input[cursor..].find(';') {
                let statement = &lower[cursor..cursor + semi + 1];
                if statement.contains("http://")
                    || statement.contains("https://")
                    || statement.contains("//")
                    || statement.contains("javascript:")
                {
                    cursor += semi + 1;
                    continue;
                }
            }
        } else if rest_lower.starts_with("expression(") {
            if let Some(close) = find_matching_paren(&input[cursor + "expression(".len()..]) {
                output.push_str("none");
                cursor += "expression(".len() + close + 1;
                continue;
            }
        } else if rest_lower.starts_with("url(")
            && let Some(close) = find_matching_paren(&input[cursor + 4..])
        {
            let inner = input[cursor + 4..cursor + 4 + close].trim();
            let unquoted = inner.trim_matches(|c| c == '"' || c == '\'').trim();
            let unquoted_lower = unquoted.to_ascii_lowercase();
            if unquoted_lower.starts_with("http://")
                || unquoted_lower.starts_with("https://")
                || unquoted_lower.starts_with("//")
                || unquoted_lower.starts_with("javascript:")
                || unquoted_lower.starts_with("vbscript:")
            {
                output.push_str("url(\"about:blank\")");
                cursor += 4 + close + 1;
                continue;
            }
        }

        let ch = input[cursor..].chars().next().unwrap_or('\0');
        output.push(ch);
        cursor += ch.len_utf8();
    }

    output.into_bytes()
}

fn find_matching_paren(slice: &str) -> Option<usize> {
    let mut depth = 1usize;
    for (idx, ch) in slice.char_indices() {
        match ch {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth == 0 {
                    return Some(idx);
                }
            }
            _ => {}
        }
    }
    None
}

fn strip_blocked_elements(input: &str) -> String {
    const BLOCKED_PAIR_TAGS: [&str; 5] = ["script", "iframe", "object", "embed", "applet"];
    let lower = input.to_ascii_lowercase();
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0;

    while cursor < input.len() {
        let Some(rel_lt) = input[cursor..].find('<') else {
            output.push_str(&input[cursor..]);
            break;
        };
        let lt = cursor + rel_lt;
        output.push_str(&input[cursor..lt]);

        let rest_lower = &lower[lt + 1..];
        let mut matched_pair = None;
        for tag in BLOCKED_PAIR_TAGS {
            if let Some(after_tag) = rest_lower.strip_prefix(tag)
                && (after_tag.is_empty()
                    || after_tag
                        .starts_with(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/'))
            {
                matched_pair = Some(tag);
                break;
            }
        }

        if let Some(tag) = matched_pair {
            let Some(gt_rel) = input[lt..].find('>') else {
                break;
            };
            let tag_end = lt + gt_rel + 1;
            let is_self_closing = input[lt..tag_end - 1].trim_end().ends_with('/');
            if is_self_closing {
                cursor = tag_end;
                continue;
            }
            let close_needle = format!("</{tag}");
            if let Some(close_rel) = lower[tag_end..].find(&close_needle) {
                let close_start = tag_end + close_rel;
                if let Some(close_gt) = input[close_start..].find('>') {
                    cursor = close_start + close_gt + 1;
                    continue;
                }
            }
            cursor = tag_end;
            continue;
        }

        if let Some(after_base) = rest_lower.strip_prefix("base")
            && after_base.starts_with(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/')
            && let Some(gt_rel) = input[lt..].find('>')
        {
            cursor = lt + gt_rel + 1;
            continue;
        }

        output.push('<');
        cursor = lt + 1;
    }

    output
}

fn sanitize_tag_attributes(input: &str) -> String {
    let mut output = String::with_capacity(input.len());
    let mut cursor = 0;

    while cursor < input.len() {
        let Some(rel_lt) = input[cursor..].find('<') else {
            output.push_str(&input[cursor..]);
            break;
        };
        let lt = cursor + rel_lt;
        output.push_str(&input[cursor..lt]);

        if input[lt..].starts_with("<!--")
            && let Some(end_rel) = input[lt + 4..].find("-->")
        {
            let end = lt + 4 + end_rel + 3;
            output.push_str(&input[lt..end]);
            cursor = end;
            continue;
        }

        let Some(gt_rel) = find_tag_end(&input[lt..]) else {
            output.push_str(&input[lt..]);
            break;
        };
        let tag_slice = &input[lt..lt + gt_rel + 1];
        if tag_slice.starts_with("</") || tag_slice.starts_with("<!") || tag_slice.starts_with("<?")
        {
            output.push_str(tag_slice);
        } else {
            output.push_str(&filter_tag_attributes(tag_slice));
        }
        cursor = lt + gt_rel + 1;
    }

    output
}

fn find_tag_end(slice: &str) -> Option<usize> {
    let mut quote: Option<char> = None;
    for (idx, ch) in slice.char_indices() {
        if let Some(q) = quote {
            if ch == q {
                quote = None;
            }
        } else if ch == '"' || ch == '\'' {
            quote = Some(ch);
        } else if ch == '>' {
            return Some(idx);
        }
    }
    None
}

fn filter_tag_attributes(tag: &str) -> String {
    let inner = tag
        .strip_prefix('<')
        .and_then(|s| s.strip_suffix('>'))
        .unwrap_or(tag);
    let self_closing = inner.trim_end().ends_with('/');
    let body = if self_closing {
        inner
            .trim_end()
            .strip_suffix('/')
            .unwrap_or(inner)
            .trim_end()
    } else {
        inner
    };

    let mut parts = body.splitn(2, char::is_whitespace);
    let tag_name = parts.next().unwrap_or_default();
    let rest = parts.next().unwrap_or_default().trim();

    if tag_name.eq_ignore_ascii_case("meta")
        && rest.to_ascii_lowercase().contains("http-equiv")
        && rest.to_ascii_lowercase().contains("refresh")
    {
        return String::new();
    }

    if rest.is_empty() {
        return tag.to_owned();
    }

    let mut rebuilt = String::with_capacity(tag.len());
    rebuilt.push('<');
    rebuilt.push_str(tag_name);

    for (name, value) in parse_attributes(rest) {
        let lower_name = name.to_ascii_lowercase();
        if lower_name.starts_with("on") {
            continue;
        }
        if matches!(
            lower_name.as_str(),
            "href" | "src" | "xlink:href" | "action" | "formaction" | "poster" | "data"
        ) {
            let trimmed_val = value.as_deref().unwrap_or_default().trim();
            let lower_val = trimmed_val.to_ascii_lowercase();
            let is_js = lower_val.starts_with("javascript:")
                || lower_val.starts_with("vbscript:")
                || lower_val.starts_with("data:text/html");
            let is_remote_asset = !tag_name.eq_ignore_ascii_case("a")
                && (lower_val.starts_with("http://")
                    || lower_val.starts_with("https://")
                    || lower_val.starts_with("//"));
            if is_js || is_remote_asset {
                rebuilt.push(' ');
                rebuilt.push_str(&name);
                rebuilt.push_str("=\"#blocked\"");
                continue;
            }
        }

        if lower_name == "style"
            && let Some(style_val) = value
        {
            let clean = String::from_utf8_lossy(&sanitize_css(style_val.as_bytes())).into_owned();
            rebuilt.push(' ');
            rebuilt.push_str(&name);
            rebuilt.push_str("=\"");
            rebuilt.push_str(&clean.replace('"', "&quot;"));
            rebuilt.push('"');
            continue;
        }

        rebuilt.push(' ');
        rebuilt.push_str(&name);
        if let Some(val) = value {
            rebuilt.push_str("=\"");
            rebuilt.push_str(&val.replace('"', "&quot;"));
            rebuilt.push('"');
        }
    }

    if self_closing {
        rebuilt.push_str(" /");
    }
    rebuilt.push('>');
    rebuilt
}

fn parse_attributes(input: &str) -> Vec<(String, Option<String>)> {
    let mut attrs = Vec::new();
    let bytes = input.as_bytes();
    let mut i = 0;

    while i < bytes.len() {
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let name_start = i;
        while i < bytes.len() && !bytes[i].is_ascii_whitespace() && bytes[i] != b'=' {
            i += 1;
        }
        let name = input[name_start..i].to_owned();
        if name.is_empty() {
            break;
        }
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i < bytes.len() && bytes[i] == b'=' {
            i += 1;
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < bytes.len() && (bytes[i] == b'"' || bytes[i] == b'\'') {
                let quote = bytes[i];
                i += 1;
                let val_start = i;
                while i < bytes.len() && bytes[i] != quote {
                    i += 1;
                }
                let val = input[val_start..i].to_owned();
                if i < bytes.len() {
                    i += 1;
                }
                attrs.push((name, Some(val)));
            } else {
                let val_start = i;
                while i < bytes.len() && !bytes[i].is_ascii_whitespace() {
                    i += 1;
                }
                let val = input[val_start..i].to_owned();
                attrs.push((name, Some(val)));
            }
        } else {
            attrs.push((name, None));
        }
    }
    attrs
}

/// Read one allow-listed EPUB resource without extracting it to disk, sanitizing active markup and CSS.
#[uniffi::export]
pub fn read_epub_resource(
    file_path: String,
    member_path: String,
) -> Result<EpubResource, CoreError> {
    validate_member_path(&member_path, false)?;
    let media_type = allowed_media_type(&member_path)?;
    let file = std::fs::File::open(&file_path)
        .map_err(|error| CoreError::Document(format!("cannot open EPUB: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid EPUB archive: {error}")))?;
    if archive.len() > ArchiveLimits::default().max_entries {
        return Err(CoreError::Document(
            "EPUB contains too many archive entries".to_owned(),
        ));
    }

    let raw_bytes = read_bounded_entry(&mut archive, &member_path, MAX_RESOURCE_BYTES)?;
    let bytes = match media_type {
        "application/xhtml+xml" | "text/html" | "image/svg+xml" => sanitize_markup(&raw_bytes),
        "text/css" => sanitize_css(&raw_bytes),
        _ => raw_bytes,
    };

    Ok(EpubResource {
        bytes,
        media_type: media_type.to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::{read_epub_resource, sanitize_css, sanitize_markup};
    use std::io::Write;

    #[test]
    fn reads_allowlisted_resource_with_mime_type() {
        let path =
            std::env::temp_dir().join(format!("moonreader-resource-{}.epub", uuid::Uuid::new_v4()));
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
        assert!(
            String::from_utf8(chapter.bytes)
                .unwrap()
                .contains("Chapter")
        );

        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn rejects_traversal_active_content_and_missing_resources() {
        let path =
            std::env::temp_dir().join(format!("moonreader-resource-{}.epub", uuid::Uuid::new_v4()));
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

        assert!(read_epub_resource(path_string.clone(), "../secret.xhtml".to_owned()).is_err());
        assert!(read_epub_resource(path_string.clone(), "OPS/script.js".to_owned()).is_err());
        assert!(read_epub_resource(path_string, "OPS/missing.xhtml".to_owned()).is_err());
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn sanitizes_scripts_event_handlers_and_remote_assets() {
        let dirty = br#"<html><head><link rel="stylesheet" href="style.css"/><link rel="stylesheet" href="https://tracker.example/evil.css"/><script>alert(1)</script></head><body onload="steal()"><p onclick="bad()">Hello</p><img src="https://tracker.example/pixel.png"/><a href="javascript:alert(1)">Link</a></body></html>"#;
        let clean = String::from_utf8(sanitize_markup(dirty)).unwrap();
        assert!(!clean.contains("<script"));
        assert!(!clean.contains("alert(1)"));
        assert!(!clean.contains("onload"));
        assert!(!clean.contains("onclick"));
        assert!(!clean.contains("tracker.example"));
        assert!(clean.contains("href=\"style.css\""));
        assert!(clean.contains("Hello"));

        let dirty_css =
            br#"@import url("https://evil.example/a.css"); body { background: url(https://evil.example/bg.png); width: expression(alert(1)); color: #222; }"#;
        let clean_css = String::from_utf8(sanitize_css(dirty_css)).unwrap();
        assert!(!clean_css.contains("evil.example"));
        assert!(!clean_css.contains("expression("));
        assert!(clean_css.contains("color: #222;"));
    }
}
