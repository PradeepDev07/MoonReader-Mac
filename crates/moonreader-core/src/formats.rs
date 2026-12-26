//! Safe, bounded parsers and HTML/image adapters for TXT, Markdown, HTML, CBZ, FB2, RTF, DOCX, and ODT.
use crate::CoreError;
use crate::archive::{
    ArchiveLimits, SAFE_XML_OPTIONS, inspect_zip_file, parse_xml_with, prepare_safe_xml,
    read_bounded_entry, validate_member_path,
};
use crate::epub::{EpubResource, sanitize_markup};
use crate::library::{BookFormat, EpubNavigationItem};
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use zip::ZipArchive;

const MAX_DOCUMENT_BYTES: u64 = 32 * 1024 * 1024;
const MAX_CBZ_IMAGE_BYTES: u64 = 32 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenderedDocument {
    pub title: Option<String>,
    pub author: Option<String>,
    pub html_body: String,
    pub sections: Vec<EpubNavigationItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CbzPage {
    pub index: u32,
    pub member_path: String,
    pub media_type: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CbzContents {
    pub title: String,
    pub pages: Vec<CbzPage>,
}

#[derive(Debug, Default)]
pub(crate) struct DocumentMetadataSummary {
    pub title: Option<String>,
    pub author: Option<String>,
    pub description: Option<String>,
}

fn read_bounded_file(path: &Path, max_bytes: u64) -> Result<Vec<u8>, CoreError> {
    let meta = std::fs::metadata(path)
        .map_err(|error| CoreError::Document(format!("cannot access file: {error}")))?;
    if meta.len() > max_bytes {
        return Err(CoreError::Document(format!(
            "document exceeds {} MiB limit",
            max_bytes / (1024 * 1024)
        )));
    }
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open document: {error}")))?;
    let mut bytes = Vec::with_capacity(meta.len().min(1024 * 1024) as usize);
    file.take(max_bytes + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| CoreError::Document(format!("cannot read document: {error}")))?;
    if bytes.len() as u64 > max_bytes {
        return Err(CoreError::Document(
            "document exceeds size limit".to_owned(),
        ));
    }
    Ok(bytes)
}

fn decode_text_bytes(bytes: &[u8]) -> String {
    if let Some(rest) = bytes.strip_prefix(b"\xEF\xBB\xBF") {
        return String::from_utf8_lossy(rest).into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(b"\xFF\xFE") {
        let units: Vec<u16> = rest
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&c| u16::from_le_bytes(c))
            .collect();
        return String::from_utf16_lossy(&units);
    }
    if let Some(rest) = bytes.strip_prefix(b"\xFE\xFF") {
        let units: Vec<u16> = rest
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&c| u16::from_be_bytes(c))
            .collect();
        return String::from_utf16_lossy(&units);
    }
    String::from_utf8_lossy(bytes).into_owned()
}

fn html_escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

fn render_plain_text(raw: &str) -> RenderedDocument {
    let normalized = raw.replace("\r\n", "\n").replace('\r', "\n");
    let mut body = String::from("<article>");
    for paragraph in normalized.split("\n\n") {
        let trimmed = paragraph.trim();
        if trimmed.is_empty() {
            continue;
        }
        body.push_str("<p>");
        for (idx, line) in trimmed.lines().enumerate() {
            if idx > 0 {
                body.push_str("<br/>");
            }
            body.push_str(&html_escape(line));
        }
        body.push_str("</p>");
    }
    body.push_str("</article>");
    RenderedDocument {
        title: None,
        author: None,
        html_body: body,
        sections: Vec::new(),
    }
}

fn render_markdown(raw: &str) -> RenderedDocument {
    let normalized = raw.replace("\r\n", "\n").replace('\r', "\n");
    let mut html = String::from("<article>");
    let mut sections = Vec::new();
    let mut title: Option<String> = None;
    let mut in_code_block = false;
    let mut list_kind: Option<&'static str> = None;
    let mut paragraph_lines: Vec<String> = Vec::new();

    let flush_paragraph = |buf: &mut Vec<String>, out: &mut String| {
        if !buf.is_empty() {
            out.push_str("<p>");
            out.push_str(&render_inline_markdown(&buf.join(" ")));
            out.push_str("</p>");
            buf.clear();
        }
    };
    let close_list = |kind: &mut Option<&'static str>, out: &mut String| {
        if let Some(tag) = kind.take() {
            out.push_str(&format!("</{tag}>"));
        }
    };

    for line in normalized.lines() {
        let trimmed = line.trim_end();
        if trimmed.trim_start().starts_with("```") {
            flush_paragraph(&mut paragraph_lines, &mut html);
            close_list(&mut list_kind, &mut html);
            if in_code_block {
                html.push_str("</code></pre>");
                in_code_block = false;
            } else {
                html.push_str("<pre><code>");
                in_code_block = true;
            }
            continue;
        }
        if in_code_block {
            html.push_str(&html_escape(line));
            html.push('\n');
            continue;
        }

        let clean = trimmed.trim();
        if clean.is_empty() {
            flush_paragraph(&mut paragraph_lines, &mut html);
            close_list(&mut list_kind, &mut html);
            continue;
        }

        if clean == "---" || clean == "***" || clean == "___" {
            flush_paragraph(&mut paragraph_lines, &mut html);
            close_list(&mut list_kind, &mut html);
            html.push_str("<hr/>");
            continue;
        }

        let hash_count = clean.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hash_count) && clean.as_bytes().get(hash_count) == Some(&b' ') {
            flush_paragraph(&mut paragraph_lines, &mut html);
            close_list(&mut list_kind, &mut html);
            let heading_text = clean[hash_count + 1..].trim();
            if title.is_none() && hash_count == 1 {
                title = Some(heading_text.to_owned());
            }
            let sec_id = format!("sec-{}", sections.len() + 1);
            sections.push(EpubNavigationItem {
                title: heading_text.to_owned(),
                href: format!("#{sec_id}"),
            });
            html.push_str(&format!(
                "<h{hash_count} id=\"{sec_id}\">{}</h{hash_count}>",
                render_inline_markdown(heading_text)
            ));
            continue;
        }

        if let Some(quote) = clean.strip_prefix("> ") {
            flush_paragraph(&mut paragraph_lines, &mut html);
            close_list(&mut list_kind, &mut html);
            html.push_str("<blockquote><p>");
            html.push_str(&render_inline_markdown(quote));
            html.push_str("</p></blockquote>");
            continue;
        }

        if let Some(item) = clean
            .strip_prefix("- ")
            .or_else(|| clean.strip_prefix("* "))
            .or_else(|| clean.strip_prefix("+ "))
        {
            flush_paragraph(&mut paragraph_lines, &mut html);
            if list_kind != Some("ul") {
                close_list(&mut list_kind, &mut html);
                html.push_str("<ul>");
                list_kind = Some("ul");
            }
            html.push_str("<li>");
            html.push_str(&render_inline_markdown(item));
            html.push_str("</li>");
            continue;
        }

        if let Some((num_part, item)) = clean.split_once(". ")
            && !num_part.is_empty()
            && num_part.chars().all(|c| c.is_ascii_digit())
        {
            flush_paragraph(&mut paragraph_lines, &mut html);
            if list_kind != Some("ol") {
                close_list(&mut list_kind, &mut html);
                html.push_str("<ol>");
                list_kind = Some("ol");
            }
            html.push_str("<li>");
            html.push_str(&render_inline_markdown(item));
            html.push_str("</li>");
            continue;
        }

        close_list(&mut list_kind, &mut html);
        paragraph_lines.push(clean.to_owned());
    }

    flush_paragraph(&mut paragraph_lines, &mut html);
    close_list(&mut list_kind, &mut html);
    if in_code_block {
        html.push_str("</code></pre>");
    }
    html.push_str("</article>");

    RenderedDocument {
        title,
        author: None,
        html_body: html,
        sections,
    }
}

fn render_inline_markdown(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < input.len() {
        let rest = &input[i..];
        if let Some(after) = rest.strip_prefix('`')
            && let Some(end) = after.find('`')
        {
            out.push_str("<code>");
            out.push_str(&html_escape(&after[..end]));
            out.push_str("</code>");
            i += 1 + end + 1;
            continue;
        }
        if let Some(after) = rest.strip_prefix("**")
            && let Some(end) = after.find("**")
        {
            out.push_str("<strong>");
            out.push_str(&html_escape(&after[..end]));
            out.push_str("</strong>");
            i += 2 + end + 2;
            continue;
        }
        if let Some(after) = rest.strip_prefix('*')
            && let Some(end) = after.find('*')
            && end > 0
        {
            out.push_str("<em>");
            out.push_str(&html_escape(&after[..end]));
            out.push_str("</em>");
            i += 1 + end + 1;
            continue;
        }
        if rest.starts_with('[')
            && let Some(mid) = rest.find("](")
            && let Some(end_rel) = rest[mid + 2..].find(')')
        {
            let label = &rest[1..mid];
            let href = rest[mid + 2..mid + 2 + end_rel].trim();
            let lower_href = href.to_ascii_lowercase();
            let safe_href = if lower_href.starts_with("javascript:")
                || lower_href.starts_with("vbscript:")
                || lower_href.starts_with("data:")
            {
                "#blocked"
            } else {
                href
            };
            out.push_str(&format!(
                "<a href=\"{}\">{}</a>",
                html_escape(safe_href),
                html_escape(label)
            ));
            i += mid + 2 + end_rel + 1;
            continue;
        }
        let ch = rest.chars().next().unwrap_or(' ');
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
        i += ch.len_utf8();
    }
    out
}

fn render_html_document(raw_bytes: &[u8]) -> RenderedDocument {
    let clean_bytes = sanitize_markup(raw_bytes);
    let clean = String::from_utf8_lossy(&clean_bytes).into_owned();
    let lower = clean.to_ascii_lowercase();
    let title = lower
        .find("<title>")
        .and_then(|start| {
            let content_start = start + "<title>".len();
            lower[content_start..].find("</title>").map(|end_rel| {
                clean[content_start..content_start + end_rel]
                    .trim()
                    .to_owned()
            })
        })
        .filter(|s| !s.is_empty());

    let body = if let Some(body_open) = lower.find("<body")
        && let Some(open_end) = clean[body_open..].find('>')
    {
        let start = body_open + open_end + 1;
        let end = lower[start..]
            .find("</body>")
            .map_or(clean.len(), |r| start + r);
        format!("<article>{}</article>", &clean[start..end])
    } else {
        format!("<article>{clean}</article>")
    };

    RenderedDocument {
        title,
        author: None,
        html_body: body,
        sections: Vec::new(),
    }
}

fn render_fb2_document(raw: &str) -> Result<RenderedDocument, CoreError> {
    let prepared = prepare_safe_xml(raw)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("invalid FB2 XML: {error}")))?;
    let title_info = doc
        .descendants()
        .find(|n| n.is_element() && n.tag_name().name() == "title-info");

    let title = title_info
        .and_then(|ti| {
            ti.children()
                .find(|n| n.is_element() && n.tag_name().name() == "book-title")
        })
        .and_then(|n| n.text())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    let author = title_info
        .and_then(|ti| {
            ti.children()
                .find(|n| n.is_element() && n.tag_name().name() == "author")
        })
        .map(|a| {
            let parts: Vec<&str> = ["first-name", "middle-name", "last-name"]
                .iter()
                .filter_map(|tag| {
                    a.children()
                        .find(|n| n.is_element() && n.tag_name().name() == *tag)
                        .and_then(|n| n.text())
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                })
                .collect();
            parts.join(" ")
        })
        .filter(|s| !s.is_empty());

    let mut binaries: HashMap<String, (&str, String)> = HashMap::new();
    for bin in doc
        .descendants()
        .filter(|n| n.is_element() && n.tag_name().name() == "binary")
    {
        let Some(id) = bin.attribute("id") else {
            continue;
        };
        let content_type = match bin.attribute("content-type").unwrap_or_default() {
            "image/png" => "image/png",
            "image/jpeg" | "image/jpg" => "image/jpeg",
            "image/gif" => "image/gif",
            "image/webp" => "image/webp",
            _ => continue,
        };
        let data: String = bin
            .text()
            .unwrap_or_default()
            .chars()
            .filter(|c| !c.is_ascii_whitespace())
            .collect();
        if !data.is_empty() && data.len() <= 8 * 1024 * 1024 {
            binaries.insert(id.to_owned(), (content_type, data));
        }
    }

    let mut html = String::from("<article>");
    let mut sections = Vec::new();
    for body_node in doc
        .root_element()
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == "body")
    {
        render_fb2_node(body_node, &binaries, &mut html, &mut sections, 1);
    }
    html.push_str("</article>");

    Ok(RenderedDocument {
        title,
        author,
        html_body: html,
        sections,
    })
}

fn collect_node_text(node: roxmltree::Node<'_, '_>) -> String {
    let mut buf = String::new();
    for desc in node.descendants() {
        if desc.is_text()
            && let Some(t) = desc.text()
        {
            let trimmed = t.trim();
            if trimmed.is_empty() {
                continue;
            }
            if !buf.is_empty() {
                buf.push(' ');
            }
            buf.push_str(trimmed);
        }
    }
    buf
}

fn render_fb2_node(
    node: roxmltree::Node<'_, '_>,
    binaries: &HashMap<String, (&str, String)>,
    out: &mut String,
    sections: &mut Vec<EpubNavigationItem>,
    depth: usize,
) {
    if node.is_text() {
        if let Some(text) = node.text() {
            out.push_str(&html_escape(text));
        }
        return;
    }
    if !node.is_element() {
        return;
    }
    match node.tag_name().name() {
        "body" | "section" => {
            if node.tag_name().name() == "section"
                && let Some(title_node) = node
                    .children()
                    .find(|n| n.is_element() && n.tag_name().name() == "title")
            {
                let sec_title = collect_node_text(title_node);
                if !sec_title.is_empty() {
                    let sec_id = format!("sec-{}", sections.len() + 1);
                    sections.push(EpubNavigationItem {
                        title: sec_title.clone(),
                        href: format!("#{sec_id}"),
                    });
                    let level = depth.clamp(1, 4);
                    out.push_str(&format!(
                        "<h{level} id=\"{sec_id}\">{}</h{level}>",
                        html_escape(&sec_title)
                    ));
                }
            }
            for child in node.children() {
                if child.is_element()
                    && child.tag_name().name() == "title"
                    && node.tag_name().name() == "section"
                {
                    continue;
                }
                render_fb2_node(child, binaries, out, sections, depth + 1);
            }
        }
        "title" | "subtitle" => {
            out.push_str("<h3>");
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
            out.push_str("</h3>");
        }
        "p" | "v" => {
            out.push_str("<p>");
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
            out.push_str("</p>");
        }
        "epigraph" | "cite" | "poem" | "stanza" => {
            out.push_str("<blockquote>");
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
            out.push_str("</blockquote>");
        }
        "emphasis" => {
            out.push_str("<em>");
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
            out.push_str("</em>");
        }
        "strong" => {
            out.push_str("<strong>");
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
            out.push_str("</strong>");
        }
        "empty-line" => out.push_str("<br/>"),
        "image" => {
            let href = node
                .attributes()
                .find(|a| a.name() == "href")
                .map(|a| a.value())
                .unwrap_or_default();
            if let Some(id) = href.strip_prefix('#')
                && let Some((mime, b64)) = binaries.get(id)
            {
                out.push_str(&format!("<p><img src=\"data:{mime};base64,{b64}\"/></p>"));
            }
        }
        _ => {
            for child in node.children() {
                render_fb2_node(child, binaries, out, sections, depth);
            }
        }
    }
}

#[derive(Clone, Copy)]
struct RtfState {
    bold: bool,
    italic: bool,
    uc: usize,
    skip_group: bool,
}

fn render_rtf_document(raw: &str) -> Result<RenderedDocument, CoreError> {
    if !raw.trim_start().starts_with("{\\rtf") {
        return Err(CoreError::Document("invalid RTF header".to_owned()));
    }

    let bytes = raw.as_bytes();
    let mut stack: Vec<RtfState> = Vec::new();
    let mut state = RtfState {
        bold: false,
        italic: false,
        uc: 1,
        skip_group: false,
    };
    let mut i = 0;
    let mut current_para = String::new();
    let mut paragraphs: Vec<String> = Vec::new();

    let flush_para = |para: &mut String, out: &mut Vec<String>| {
        let trimmed = para.trim();
        if !trimmed.is_empty() {
            out.push(format!("<p>{trimmed}</p>"));
        }
        para.clear();
    };

    while i < bytes.len() {
        match bytes[i] {
            b'{' => {
                stack.push(state);
                i += 1;
            }
            b'}' => {
                state = stack.pop().unwrap_or(state);
                i += 1;
            }
            b'\r' | b'\n' => {
                i += 1;
            }
            b'\\' => {
                i += 1;
                if i >= bytes.len() {
                    break;
                }
                match bytes[i] {
                    b'\\' | b'{' | b'}' => {
                        if !state.skip_group {
                            current_para.push(bytes[i] as char);
                        }
                        i += 1;
                    }
                    b'*' => {
                        state.skip_group = true;
                        i += 1;
                    }
                    b'~' => {
                        if !state.skip_group {
                            current_para.push(' ');
                        }
                        i += 1;
                    }
                    b'\'' => {
                        if i + 2 < bytes.len()
                            && let Ok(byte) = u8::from_str_radix(
                                &String::from_utf8_lossy(&bytes[i + 1..i + 3]),
                                16,
                            )
                        {
                            if !state.skip_group {
                                let ch = char::from(byte);
                                current_para.push_str(&html_escape(&ch.to_string()));
                            }
                            i += 3;
                        } else {
                            i += 1;
                        }
                    }
                    b'a'..=b'z' | b'A'..=b'Z' => {
                        let word_start = i;
                        while i < bytes.len() && bytes[i].is_ascii_alphabetic() {
                            i += 1;
                        }
                        let word = &raw[word_start..i];
                        let param_start = i;
                        if i < bytes.len() && (bytes[i] == b'-' || bytes[i].is_ascii_digit()) {
                            i += 1;
                            while i < bytes.len() && bytes[i].is_ascii_digit() {
                                i += 1;
                            }
                        }
                        let param: Option<i32> = if i > param_start {
                            raw[param_start..i].parse::<i32>().ok()
                        } else {
                            None
                        };
                        if i < bytes.len() && bytes[i] == b' ' {
                            i += 1;
                        }

                        if matches!(
                            word,
                            "fonttbl"
                                | "colortbl"
                                | "stylesheet"
                                | "info"
                                | "pict"
                                | "object"
                                | "header"
                                | "footer"
                        ) {
                            state.skip_group = true;
                            continue;
                        }
                        if state.skip_group {
                            continue;
                        }

                        match word {
                            "par" | "pard" => {
                                if word == "par" {
                                    flush_para(&mut current_para, &mut paragraphs);
                                }
                            }
                            "line" => current_para.push_str("<br/>"),
                            "tab" => current_para.push_str("&emsp;"),
                            "b" => state.bold = param != Some(0),
                            "i" => state.italic = param != Some(0),
                            "uc" => {
                                if let Some(n) = param
                                    && n >= 0
                                {
                                    state.uc = n as usize;
                                }
                            }
                            "u" => {
                                if let Some(code) = param {
                                    let u16_val = if code < 0 {
                                        (65536 + code) as u32
                                    } else {
                                        code as u32
                                    };
                                    if let Some(ch) = char::from_u32(u16_val) {
                                        current_para.push_str(&html_escape(&ch.to_string()));
                                    }
                                    let mut skipped = 0;
                                    while skipped < state.uc && i < bytes.len() {
                                        if bytes[i] == b'\\'
                                            && i + 3 < bytes.len()
                                            && bytes[i + 1] == b'\''
                                        {
                                            i += 4;
                                        } else if bytes[i] != b'{' && bytes[i] != b'}' {
                                            i += 1;
                                        } else {
                                            break;
                                        }
                                        skipped += 1;
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    _ => {
                        i += 1;
                    }
                }
            }
            _ => {
                let ch = raw[i..].chars().next().unwrap_or(' ');
                if !state.skip_group {
                    let escaped = html_escape(&ch.to_string());
                    if state.bold && state.italic {
                        current_para.push_str(&format!("<strong><em>{escaped}</em></strong>"));
                    } else if state.bold {
                        current_para.push_str(&format!("<strong>{escaped}</strong>"));
                    } else if state.italic {
                        current_para.push_str(&format!("<em>{escaped}</em>"));
                    } else {
                        current_para.push_str(&escaped);
                    }
                }
                i += ch.len_utf8();
            }
        }
    }
    flush_para(&mut current_para, &mut paragraphs);

    Ok(RenderedDocument {
        title: None,
        author: None,
        html_body: format!("<article>{}</article>", paragraphs.join("")),
        sections: Vec::new(),
    })
}

fn parse_dublin_core_meta(xml: &str) -> DocumentMetadataSummary {
    parse_xml_with(xml, "invalid metadata XML", |doc| {
        let find_tag = |name: &str| {
            doc.descendants()
                .find(|n| n.is_element() && n.tag_name().name() == name)
                .and_then(|n| n.text())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
        };
        Ok(DocumentMetadataSummary {
            title: find_tag("title"),
            author: find_tag("creator"),
            description: find_tag("description").or_else(|| find_tag("subject")),
        })
    })
    .unwrap_or_default()
}

fn render_docx_document(path: &Path) -> Result<RenderedDocument, CoreError> {
    inspect_zip_file(path, ArchiveLimits::default())?;
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open DOCX: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid DOCX archive: {error}")))?;

    let doc_bytes = read_bounded_entry(&mut archive, "word/document.xml", MAX_DOCUMENT_BYTES)?;
    let doc_xml = String::from_utf8_lossy(&doc_bytes);
    let prepared = prepare_safe_xml(&doc_xml)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("invalid DOCX document.xml: {error}")))?;

    let meta = read_bounded_entry(&mut archive, "docProps/core.xml", 2 * 1024 * 1024)
        .ok()
        .map(|b| parse_dublin_core_meta(&String::from_utf8_lossy(&b)))
        .unwrap_or_default();

    let mut html = String::from("<article>");
    let mut sections = Vec::new();

    for p in doc
        .descendants()
        .filter(|n| n.is_element() && n.tag_name().name() == "p")
    {
        let style_val = p
            .children()
            .find(|n| n.is_element() && n.tag_name().name() == "pPr")
            .and_then(|pr| {
                pr.children()
                    .find(|n| n.is_element() && n.tag_name().name() == "pStyle")
            })
            .and_then(|st| {
                st.attributes()
                    .find(|a| a.name() == "val")
                    .map(|a| a.value().to_ascii_lowercase())
            });

        let heading_level = style_val.as_deref().and_then(|s| {
            s.strip_prefix("heading")
                .and_then(|num| num.parse::<usize>().ok())
                .filter(|&lvl| (1..=6).contains(&lvl))
        });

        let mut inner = String::new();
        let mut plain_acc = String::new();
        for child in p.children().filter(|n| n.is_element()) {
            if child.tag_name().name() == "r" {
                let rpr = child
                    .children()
                    .find(|n| n.is_element() && n.tag_name().name() == "rPr");
                let is_bold = rpr.is_some_and(|r| {
                    r.children()
                        .any(|n| n.is_element() && n.tag_name().name() == "b")
                });
                let is_italic = rpr.is_some_and(|r| {
                    r.children()
                        .any(|n| n.is_element() && n.tag_name().name() == "i")
                });
                let mut run_text = String::new();
                for sub in child.children().filter(|n| n.is_element()) {
                    match sub.tag_name().name() {
                        "t" => {
                            if let Some(t) = sub.text() {
                                run_text.push_str(t);
                            }
                        }
                        "tab" => run_text.push(' '),
                        "br" => run_text.push('\n'),
                        _ => {}
                    }
                }
                if !run_text.is_empty() {
                    plain_acc.push_str(&run_text);
                    let escaped = html_escape(&run_text).replace('\n', "<br/>");
                    if is_bold && is_italic {
                        inner.push_str(&format!("<strong><em>{escaped}</em></strong>"));
                    } else if is_bold {
                        inner.push_str(&format!("<strong>{escaped}</strong>"));
                    } else if is_italic {
                        inner.push_str(&format!("<em>{escaped}</em>"));
                    } else {
                        inner.push_str(&escaped);
                    }
                }
            }
        }

        let clean_plain = plain_acc.trim();
        if clean_plain.is_empty() {
            continue;
        }
        if let Some(level) = heading_level {
            let sec_id = format!("sec-{}", sections.len() + 1);
            sections.push(EpubNavigationItem {
                title: clean_plain.to_owned(),
                href: format!("#{sec_id}"),
            });
            html.push_str(&format!("<h{level} id=\"{sec_id}\">{inner}</h{level}>"));
        } else {
            html.push_str(&format!("<p>{inner}</p>"));
        }
    }
    html.push_str("</article>");

    Ok(RenderedDocument {
        title: meta.title,
        author: meta.author,
        html_body: html,
        sections,
    })
}

fn render_odt_document(path: &Path) -> Result<RenderedDocument, CoreError> {
    inspect_zip_file(path, ArchiveLimits::default())?;
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open ODT: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid ODT archive: {error}")))?;

    let content_bytes = read_bounded_entry(&mut archive, "content.xml", MAX_DOCUMENT_BYTES)?;
    let content_xml = String::from_utf8_lossy(&content_bytes);
    let prepared = prepare_safe_xml(&content_xml)?;
    let doc = roxmltree::Document::parse_with_options(&prepared, SAFE_XML_OPTIONS)
        .map_err(|error| CoreError::Document(format!("invalid ODT content.xml: {error}")))?;

    let meta = read_bounded_entry(&mut archive, "meta.xml", 2 * 1024 * 1024)
        .ok()
        .map(|b| parse_dublin_core_meta(&String::from_utf8_lossy(&b)))
        .unwrap_or_default();

    let mut html = String::from("<article>");
    let mut sections = Vec::new();
    for node in doc.descendants().filter(|n| n.is_element()) {
        match node.tag_name().name() {
            "h" => {
                let text = collect_node_text(node);
                if text.is_empty() {
                    continue;
                }
                let level = node
                    .attributes()
                    .find(|a| a.name() == "outline-level")
                    .and_then(|a| a.value().parse::<usize>().ok())
                    .unwrap_or(1)
                    .clamp(1, 6);
                let sec_id = format!("sec-{}", sections.len() + 1);
                sections.push(EpubNavigationItem {
                    title: text.clone(),
                    href: format!("#{sec_id}"),
                });
                html.push_str(&format!(
                    "<h{level} id=\"{sec_id}\">{}</h{level}>",
                    html_escape(&text)
                ));
            }
            "p" => {
                // Skip paragraphs directly nested inside list items if handled by <p>
                let text = collect_node_text(node);
                if !text.is_empty() {
                    html.push_str(&format!("<p>{}</p>", html_escape(&text)));
                }
            }
            _ => {}
        }
    }
    html.push_str("</article>");

    Ok(RenderedDocument {
        title: meta.title,
        author: meta.author,
        html_body: html,
        sections,
    })
}

pub(crate) fn extract_document_metadata(
    path: &Path,
    format: &BookFormat,
) -> Result<DocumentMetadataSummary, CoreError> {
    match format {
        BookFormat::Fb2 => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            let rendered = render_fb2_document(&decode_text_bytes(&bytes))?;
            Ok(DocumentMetadataSummary {
                title: rendered.title,
                author: rendered.author,
                description: None,
            })
        }
        BookFormat::Docx => {
            inspect_zip_file(path, ArchiveLimits::default())?;
            let file = File::open(path)
                .map_err(|error| CoreError::Document(format!("cannot open DOCX: {error}")))?;
            let mut archive = ZipArchive::new(file)
                .map_err(|error| CoreError::Document(format!("invalid DOCX archive: {error}")))?;
            let _ = read_bounded_entry(&mut archive, "word/document.xml", MAX_DOCUMENT_BYTES)?;
            Ok(
                read_bounded_entry(&mut archive, "docProps/core.xml", 2 * 1024 * 1024)
                    .ok()
                    .map(|b| parse_dublin_core_meta(&String::from_utf8_lossy(&b)))
                    .unwrap_or_default(),
            )
        }
        BookFormat::Odt => {
            inspect_zip_file(path, ArchiveLimits::default())?;
            let file = File::open(path)
                .map_err(|error| CoreError::Document(format!("cannot open ODT: {error}")))?;
            let mut archive = ZipArchive::new(file)
                .map_err(|error| CoreError::Document(format!("invalid ODT archive: {error}")))?;
            let _ = read_bounded_entry(&mut archive, "content.xml", MAX_DOCUMENT_BYTES)?;
            Ok(
                read_bounded_entry(&mut archive, "meta.xml", 2 * 1024 * 1024)
                    .ok()
                    .map(|b| parse_dublin_core_meta(&String::from_utf8_lossy(&b)))
                    .unwrap_or_default(),
            )
        }
        BookFormat::Html => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            let rendered = render_html_document(&bytes);
            Ok(DocumentMetadataSummary {
                title: rendered.title,
                author: None,
                description: None,
            })
        }
        BookFormat::Markdown => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            let rendered = render_markdown(&decode_text_bytes(&bytes));
            Ok(DocumentMetadataSummary {
                title: rendered.title,
                author: None,
                description: None,
            })
        }
        BookFormat::Cbz => {
            inspect_zip_file(path, ArchiveLimits::default())?;
            Ok(DocumentMetadataSummary::default())
        }
        _ => Ok(DocumentMetadataSummary::default()),
    }
}

/// Render a reflowable document (TXT, Markdown, HTML, FB2, RTF, DOCX, ODT) to safe HTML.
#[uniffi::export]
pub fn render_document_html(
    file_path: String,
    format: BookFormat,
) -> Result<RenderedDocument, CoreError> {
    let path = Path::new(&file_path);
    match format {
        BookFormat::Text => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            Ok(render_plain_text(&decode_text_bytes(&bytes)))
        }
        BookFormat::Markdown => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            Ok(render_markdown(&decode_text_bytes(&bytes)))
        }
        BookFormat::Html => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            Ok(render_html_document(&bytes))
        }
        BookFormat::Fb2 => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            render_fb2_document(&decode_text_bytes(&bytes))
        }
        BookFormat::Rtf => {
            let bytes = read_bounded_file(path, MAX_DOCUMENT_BYTES)?;
            render_rtf_document(&decode_text_bytes(&bytes))
        }
        BookFormat::Docx => render_docx_document(path),
        BookFormat::Odt => render_odt_document(path),
        BookFormat::Epub | BookFormat::Pdf | BookFormat::Cbz => Err(CoreError::UnsupportedFormat(
            "format uses its dedicated reader pipeline".to_owned(),
        )),
    }
}

fn image_media_type(path: &str) -> Option<&'static str> {
    let ext = path
        .rsplit('.')
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    match ext.as_str() {
        "png" => Some("image/png"),
        "jpg" | "jpeg" => Some("image/jpeg"),
        "webp" => Some("image/webp"),
        "gif" => Some("image/gif"),
        _ => None,
    }
}

fn natural_compare(a: &str, b: &str) -> std::cmp::Ordering {
    let mut ia = a.as_bytes();
    let mut ib = b.as_bytes();
    while !ia.is_empty() && !ib.is_empty() {
        if ia[0].is_ascii_digit() && ib[0].is_ascii_digit() {
            let na_len = ia.iter().take_while(|b| b.is_ascii_digit()).count();
            let nb_len = ib.iter().take_while(|b| b.is_ascii_digit()).count();
            let na = std::str::from_utf8(&ia[..na_len])
                .unwrap_or("0")
                .trim_start_matches('0');
            let nb = std::str::from_utf8(&ib[..nb_len])
                .unwrap_or("0")
                .trim_start_matches('0');
            let ord = na.len().cmp(&nb.len()).then_with(|| na.cmp(nb));
            if ord != std::cmp::Ordering::Equal {
                return ord;
            }
            ia = &ia[na_len..];
            ib = &ib[nb_len..];
        } else {
            let ord = ia[0].to_ascii_lowercase().cmp(&ib[0].to_ascii_lowercase());
            if ord != std::cmp::Ordering::Equal {
                return ord;
            }
            ia = &ia[1..];
            ib = &ib[1..];
        }
    }
    ia.len().cmp(&ib.len())
}

/// Inspect a CBZ comic archive safely and return naturally ordered image pages.
#[uniffi::export]
pub fn inspect_cbz(file_path: String) -> Result<CbzContents, CoreError> {
    let path = Path::new(&file_path);
    inspect_zip_file(path, ArchiveLimits::default())?;
    let file = File::open(path)
        .map_err(|error| CoreError::Document(format!("cannot open CBZ: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid CBZ archive: {error}")))?;

    let mut items: Vec<(String, &'static str)> = Vec::new();
    for idx in 0..archive.len() {
        let entry = archive
            .by_index_raw(idx)
            .map_err(|error| CoreError::Document(format!("corrupt CBZ entry: {error}")))?;
        if entry.is_dir() {
            continue;
        }
        let name = entry.name().to_owned();
        if name.starts_with("__MACOSX/") {
            continue;
        }
        if let Some(mime) = image_media_type(&name) {
            items.push((name, mime));
        }
    }

    items.sort_by(|(a, _), (b, _)| natural_compare(a, b));
    if items.is_empty() {
        return Err(CoreError::Document(
            "CBZ archive does not contain any supported images".to_owned(),
        ));
    }

    let pages = items
        .into_iter()
        .enumerate()
        .map(|(index, (member_path, media_type))| CbzPage {
            index: index as u32,
            member_path,
            media_type: media_type.to_owned(),
        })
        .collect();

    let title = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Comic")
        .to_owned();

    Ok(CbzContents { title, pages })
}

/// Read a single bounded image page from a CBZ archive without extracting to disk.
#[uniffi::export]
pub fn read_cbz_page(file_path: String, member_path: String) -> Result<EpubResource, CoreError> {
    validate_member_path(&member_path, false)?;
    let media_type = image_media_type(&member_path)
        .ok_or_else(|| CoreError::UnsupportedFormat(member_path.clone()))?;
    let file = File::open(&file_path)
        .map_err(|error| CoreError::Document(format!("cannot open CBZ: {error}")))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|error| CoreError::Document(format!("invalid CBZ archive: {error}")))?;
    let bytes = read_bounded_entry(&mut archive, &member_path, MAX_CBZ_IMAGE_BYTES)?;
    Ok(EpubResource {
        bytes,
        media_type: media_type.to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::{
        inspect_cbz, read_cbz_page, render_document_html, render_fb2_document, render_markdown,
        render_rtf_document,
    };
    use crate::library::BookFormat;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    #[test]
    fn renders_markdown_with_toc_and_blocks_javascript_links() {
        let md = "# Title\n\nIntro with **bold** and *italic* and [bad](javascript:alert(1)).\n\n## Section Two\n\n- Item 1\n- Item 2\n";
        let rendered = render_markdown(md);
        assert_eq!(rendered.title.as_deref(), Some("Title"));
        assert_eq!(rendered.sections.len(), 2);
        assert!(rendered.html_body.contains("<strong>bold</strong>"));
        assert!(rendered.html_body.contains("<em>italic</em>"));
        assert!(rendered.html_body.contains("#blocked"));
        assert!(rendered.html_body.contains("<ul><li>Item 1</li>"));
    }

    #[test]
    fn renders_fb2_metadata_sections_and_embedded_images() {
        let fb2 = r##"<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns:l="http://www.w3.org/1999/xlink">
  <description><title-info>
    <author><first-name>Ada</first-name><last-name>Lovelace</last-name></author>
    <book-title>Notes on the Engine</book-title>
  </title-info></description>
  <body>
    <section><title><p>Note A</p></title><p>First paragraph.</p><image l:href="#img1"/></section>
  </body>
  <binary id="img1" content-type="image/png">AAAA</binary>
</FictionBook>"##;
        let rendered = render_fb2_document(fb2).unwrap();
        assert_eq!(rendered.title.as_deref(), Some("Notes on the Engine"));
        assert_eq!(rendered.author.as_deref(), Some("Ada Lovelace"));
        assert_eq!(rendered.sections.len(), 1);
        assert_eq!(rendered.sections[0].title, "Note A");
        assert!(rendered.html_body.contains("data:image/png;base64,AAAA"));
    }

    #[test]
    fn renders_rtf_paragraphs_and_unicode_escapes() {
        let rtf = r"{\rtf1\ansi{\fonttbl{\f0 Times;}}Hello \b world\b0 !\par Second \u8212? line}";
        let rendered = render_rtf_document(rtf).unwrap();
        assert!(rendered.html_body.contains("Hello "));
        assert!(rendered.html_body.contains("<strong>w</strong>"));
        assert!(rendered.html_body.contains("Second — line"));
        assert!(!rendered.html_body.contains("Times"));
    }

    #[test]
    fn inspects_and_reads_cbz_pages_in_natural_order() {
        let path =
            std::env::temp_dir().join(format!("moonreader-cbz-{}.cbz", uuid::Uuid::new_v4()));
        let file = std::fs::File::create(&path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let opts = SimpleFileOptions::default();
        writer.start_file("page10.png", opts).unwrap();
        writer.write_all(b"\x89PNG\r\n\x1a\n10").unwrap();
        writer.start_file("page2.png", opts).unwrap();
        writer.write_all(b"\x89PNG\r\n\x1a\n2").unwrap();
        writer.start_file("page1.png", opts).unwrap();
        writer.write_all(b"\x89PNG\r\n\x1a\n1").unwrap();
        writer.finish().unwrap();

        let path_str = path.to_string_lossy().into_owned();
        let contents = inspect_cbz(path_str.clone()).unwrap();
        assert_eq!(
            contents
                .pages
                .iter()
                .map(|p| p.member_path.as_str())
                .collect::<Vec<_>>(),
            vec!["page1.png", "page2.png", "page10.png"]
        );
        let page2 = read_cbz_page(path_str, "page2.png".to_owned()).unwrap();
        assert_eq!(page2.media_type, "image/png");
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn renders_docx_and_odt_packages() {
        let docx_path =
            std::env::temp_dir().join(format!("moonreader-test-{}.docx", uuid::Uuid::new_v4()));
        {
            let file = std::fs::File::create(&docx_path).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            let opts = SimpleFileOptions::default();
            writer.start_file("docProps/core.xml", opts).unwrap();
            writer
                .write_all(br#"<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Docx Title</dc:title><dc:creator>Docx Author</dc:creator></cp:coreProperties>"#)
                .unwrap();
            writer.start_file("word/document.xml", opts).unwrap();
            writer
                .write_all(br#"<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Chapter One</w:t></w:r></w:p><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Bold text</w:t></w:r></w:p></w:body></w:document>"#)
                .unwrap();
            writer.finish().unwrap();
        }
        let docx_rendered =
            render_document_html(docx_path.to_string_lossy().into_owned(), BookFormat::Docx)
                .unwrap();
        assert_eq!(docx_rendered.title.as_deref(), Some("Docx Title"));
        assert_eq!(docx_rendered.author.as_deref(), Some("Docx Author"));
        assert_eq!(docx_rendered.sections.len(), 1);
        assert!(
            docx_rendered
                .html_body
                .contains("<strong>Bold text</strong>")
        );
        let _ = std::fs::remove_file(docx_path);

        let odt_path =
            std::env::temp_dir().join(format!("moonreader-test-{}.odt", uuid::Uuid::new_v4()));
        {
            let file = std::fs::File::create(&odt_path).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            let opts = SimpleFileOptions::default();
            writer.start_file("content.xml", opts).unwrap();
            writer
                .write_all(br#"<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:text><text:h text:outline-level="1">ODT Intro</text:h><text:p>Body paragraph.</text:p></office:text></office:body></office:document-content>"#)
                .unwrap();
            writer.finish().unwrap();
        }
        let odt_rendered =
            render_document_html(odt_path.to_string_lossy().into_owned(), BookFormat::Odt).unwrap();
        assert_eq!(odt_rendered.sections.len(), 1);
        assert!(odt_rendered.html_body.contains("ODT Intro"));
        assert!(odt_rendered.html_body.contains("Body paragraph."));
        let _ = std::fs::remove_file(odt_path);
    }

    #[test]
    fn rejects_malformed_and_truncated_documents() {
        let dir = std::env::temp_dir().join(format!("moonreader-bad-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();

        let bad_fb2 = dir.join("bad.fb2");
        std::fs::write(&bad_fb2, b"<FictionBook><unclosed>").unwrap();
        assert!(
            render_document_html(bad_fb2.to_string_lossy().into_owned(), BookFormat::Fb2).is_err()
        );

        let bad_rtf = dir.join("bad.rtf");
        std::fs::write(&bad_rtf, b"plain text pretending to be rtf").unwrap();
        assert!(
            render_document_html(bad_rtf.to_string_lossy().into_owned(), BookFormat::Rtf).is_err()
        );

        let bad_docx = dir.join("bad.docx");
        std::fs::write(&bad_docx, b"PK\x03\x04truncated").unwrap();
        assert!(
            render_document_html(bad_docx.to_string_lossy().into_owned(), BookFormat::Docx)
                .is_err()
        );

        let bad_cbz = dir.join("bad.cbz");
        {
            let f = std::fs::File::create(&bad_cbz).unwrap();
            let mut w = zip::ZipWriter::new(f);
            w.start_file("readme.txt", SimpleFileOptions::default())
                .unwrap();
            w.write_all(b"no images").unwrap();
            w.finish().unwrap();
        }
        assert!(inspect_cbz(bad_cbz.to_string_lossy().into_owned()).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
