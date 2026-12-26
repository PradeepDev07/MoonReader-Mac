# Roadmap

Status key: [ ] not started, [~] in progress, [x] implemented and tested.

## 0.1 Foundation
- [x] Repository structure and engineering guidance
- [ ] Rust workspace compiles in CI
- [ ] Native SwiftUI shell builds in CI
- [ ] UniFFI bridge proof of concept
- [ ] App metadata call from Swift to Rust

## 0.2 Library
- [ ] File import and security-scoped bookmarks
- [ ] Format detection
- [ ] Metadata extraction
- [ ] Cover thumbnails
- [ ] SQLite schema and migrations
- [ ] Bookshelf, collections, tags, sorting and filters

## 0.3 EPUB
- [ ] Safe ZIP/archive inspection
- [ ] EPUB2/EPUB3 package parsing
- [ ] Navigation and spine
- [ ] Controlled WKWebView resource scheme
- [ ] Typography, themes and layout controls
- [ ] Bookmarks and stable reading locations
- [ ] Full-text search

## 0.4 Reading experience
- [ ] Continuous and paginated modes
- [ ] Two-page layout
- [ ] Keyboard and trackpad controls
- [ ] Per-book preferences
- [ ] Reading history and statistics

## 0.5 PDF
- [ ] PDFKit viewer
- [ ] Search and selection
- [ ] Highlights, notes and underlines
- [ ] Handwriting/markup
- [ ] Annotation persistence and export tests

## 0.6 Additional formats
- [ ] TXT, HTML and Markdown
- [ ] CBZ
- [ ] FB2
- [ ] RTF, DOCX and ODT
- [ ] CBR, MOBI, AZW3 and DjVu feasibility/license review

## 0.7 Reading tools
- [ ] macOS text-to-speech
- [ ] Offline dictionary
- [ ] Translation adapter (optional; network use must be explicit)
- [ ] Advanced reading statistics

## 0.8 Library tools
- [ ] Duplicate detection
- [ ] Bulk metadata editing
- [ ] Smart collections
- [ ] OPDS catalog support (explicit network access)
- [ ] Calibre content-server support (explicit network access)

## 0.9 Reliability
- [ ] Backup and restore
- [ ] Large-library performance tests
- [ ] Accessibility audit
- [ ] Crash recovery and malformed-file tests
- [ ] Privacy and security review

## 1.0 Distribution
- [ ] Signed macOS application
- [ ] Notarization
- [ ] DMG packaging
- [ ] Release notes and user documentation

A checkbox is only marked complete after implementation and relevant automated/manual validation.
