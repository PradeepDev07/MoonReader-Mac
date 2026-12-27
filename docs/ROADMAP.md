# Roadmap

Status key: [ ] not started, [~] in progress, [x] implemented and tested.

## 0.1 Foundation
- [x] Repository structure and engineering guidance
- [x] Rust workspace compiles in CI
- [x] Native SwiftUI shell builds in CI
- [x] UniFFI bridge proof of concept
- [x] App metadata call from Swift to Rust

## 0.2 Library
- [x] Native multi-file import picker for EPUB, PDF, TXT, Markdown and HTML
- [x] Rust format detection and basic file-signature validation
- [x] SQLite catalog with versioned schema migrations
- [x] Import records with BLAKE3 fingerprints and duplicate detection
- [x] Bookshelf listing and remove-from-library (source files are retained)
- [x] Persistent security-scoped bookmarks for sandbox-safe access after relaunch
- [x] EPUB package metadata extraction (title, creator, publisher and description)
- [x] PDF title, author and subject metadata extraction through PDFKit
- [x] EPUB cover extraction, thumbnails and safe generated-asset cleanup
- [x] Collections and tags (SQLite relationships and collection creation/list UI), sorting and format filters
- [x] Background batch import with per-file progress, cancellation between files and large-file status

## 0.3 EPUB
- [x] Safe ZIP/archive inspection (bounded entry count, entry/total size caps, compression ratio checks, traversal/symlink rejection, markup/CSS sanitization; Rust and Swift CI passed)
- [x] EPUB package manifest, spine and navigation parsing (EPUB3 nav and EPUB2 NCX fallback; Rust and Swift CI passed)
- [x] EPUB navigation table of contents and spine reading order (unsafe navigation paths are ignored)
- [x] Controlled WKWebView resource scheme (custom scheme handler, 32 MiB resource cap, path checks, allow-listed MIME types, scripts and external navigation blocked; Rust and Swift CI passed)
- [x] Typography, themes and layout controls (Light/Sepia/Dark/High Contrast themes, font families, font scale, line spacing, page width; Rust and Swift CI passed)
- [x] Bookmarks and stable reading locations (SQLite v5 reading positions + bookmarks, structural DOM anchor + quote + scroll fallback; Rust and Swift CI passed)
- [x] Full-text search (SQLite FTS5 indexing + chapter snippet search and match jump; Rust and Swift CI passed)

## 0.4 Reading experience
- [x] Continuous and paginated modes (continuous scroll and CSS multi-column paginated WebKit modes; Rust and Swift CI passed)
- [x] Two-page layout (two-column spread mode with spread-aware page stepping; Rust and Swift CI passed)
- [x] Keyboard and trackpad controls (arrow/Space/PageUp/PageDown/Cmd+B/Cmd+F/Cmd+±/Esc shortcuts and AppKit scroll-wheel horizontal swipe paging; Rust and Swift CI passed)
- [x] Per-book preferences (SQLite v6 book_preferences persistence and restore; Rust and Swift CI passed)
- [x] Reading history and statistics (SQLite v6 reading_sessions, Recently Read list, progress tracking, daily streak and reading time stats; Rust and Swift CI passed)

## 0.5 PDF
- [x] PDFKit viewer (PDFView, thumbnail sidebar, outline tree, zoom and continuous/single/two-up modes; Rust and Swift CI passed)
- [x] Search and selection (PDFDocument search with selection highlights and page navigation; Rust and Swift CI passed)
- [x] Highlights, notes and underlines (selection highlights, underlines, page/selection notes stored in SQLite v7; Rust and Swift CI passed)
- [x] Handwriting/markup (AppKit ink overlay capturing strokes into PDFAnnotation ink and SQLite; Rust and Swift CI passed)
- [x] Annotation persistence and export tests (Markdown and JSON export/import round-trip tests in Rust + annotated PDF copy save; Rust and Swift CI passed)

## 0.6 Additional formats
- [x] TXT, HTML and Markdown rendering (bounded UTF-8/UTF-16 decoding, sanitized HTML, Markdown-to-HTML with TOC and DocumentReaderScreen; Rust and Swift CI passed)
- [x] CBZ (bounded ZIP validation, natural page sorting, on-demand page streaming and CBZReaderScreen; Rust and Swift CI passed)
- [x] FB2 (roxmltree parser with embedded image data URIs, author/title metadata and section TOC; Rust and Swift CI passed)
- [x] RTF, DOCX and ODT (pure-Rust RTF parser and ZIP/XML WordprocessingML & OpenDocument renderers; Rust and Swift CI passed)
- [x] CBR, MOBI, AZW3 and DjVu feasibility/license review (documented in docs/FORMATS.md; Rust and Swift CI passed)

## 0.7 Reading tools
- [x] macOS text-to-speech (AVSpeechSynthesizer chunked reader with pause/resume, rate, and voice selection; Rust and Swift CI passed)
- [x] Offline dictionary (CoreServices DCSCopyTextDefinition lookup integrated across EPUB, PDF, and Document readers; Rust and Swift CI passed)
- [x] Translation adapter (optional; network use must be explicit) (opt-in TranslationAdapter gated by Settings toggle and explicit user action; Rust and Swift CI passed)
- [x] Advanced reading statistics (14-day activity buckets, session averages/longest, format breakdown in SQLite and UI; Rust and Swift CI passed)

## 0.8 Library tools
- [x] Duplicate detection improvements and merge UI (exact BLAKE3, normalized title+author, title+size groups and transactional merge UI; Rust and Swift CI passed)
- [x] Bulk metadata editing (atomic multi-book author/publisher/tag/collection batch editor; Rust and Swift CI passed)
- [x] Smart collections (SQLite v8 rule-based smart collections evaluated across format/author/query/tag/reading state; Rust and Swift CI passed)
- [x] OPDS catalog support (explicit network access) (Atom XML parser + opt-in CatalogBrowserView with download & import; Rust and Swift CI passed)
- [x] Calibre content-server support (explicit network access) (Calibre /ajax/books JSON parser + opt-in CatalogBrowserView; Rust and Swift CI passed)

## 0.9 Reliability
- [x] Backup and restore (atomic SQLite VACUUM INTO + BLAKE3-verified .mrbackup ZIP + pre-restore safety snapshot; Rust and Swift CI passed)
- [x] Large-library performance tests (10,000-book SQLite seed and query budget test in backup.rs; Rust and Swift CI passed)
- [x] Accessibility audit (VoiceOver labels/hints across Library, Settings, stats chart, and reader controls; Rust and Swift CI passed)
- [x] Crash recovery and malformed-file tests (WAL checkpoint + integrity check + missing-file relink + truncated/malformed EPUB/FB2/RTF/DOCX/CBZ/backup tests; Rust and Swift CI passed)
- [x] Privacy and security review (documented in docs/SECURITY.md; Rust and Swift CI passed)

## 1.0 Distribution
- [~] Signed macOS application (automated .app bundle, entitlements, and codesign script in scripts/package-macos.sh; ad-hoc signed and verified in CI, Developer ID signing requires Apple Developer certificate)
- [!] Notarization (xcrun notarytool + stapler automated in scripts/package-macos.sh; blocked on Apple Developer ID credentials and Xcode notarytool)
- [x] DMG packaging (hdiutil UDZO DMG creation and hdiutil verify passed in GitHub Actions CI)
- [x] Release notes and user documentation (docs/USER_GUIDE.md, docs/RELEASE_NOTES.md, README.md, docs/DEVELOPMENT.md updated; CI passed)

## 1.1 EPUB-First macOS Redesign
- [x] Unified Design System & native macOS foundation (semantic Dynamic Type tokens, 2:3 cover grid, `⌘,` Settings scene, menu commands, shared security-scoped bookmark resolver)
- [x] Library, Collections & Navigation redesign (contextual toolbar search, Grid/List parity, keyboard arrow/`Return`/`⌘O` navigation, collection rename/delete overlay, scalable progress hydration, duplicate merge confirmation, smart rule validation)
- [x] Flagship EPUB reader redesign (`⇧⌘F` distraction-free mode, extended per-book preference persistence preserving custom font, periodic session checkpointing, scoped keyboard routing)
- [x] EPUB passage highlights & notes (4-color highlights, floating selection bar, attached notes, sidebar filter & jump-to-passage, atomic `.bak`-recoverable per-book storage)
- [x] Settings & Reading Statistics redesign (single-navigation horizontal Settings tabs without double sidebar, Swift Charts 14-day calendar chart, `MoonReaderNoticeBanner` feedback)
- [x] EPUB-first UI scope cleanup (removed PDF, CBZ, and Document SwiftUI readers while preserving Rust core, UniFFI ABI stability, and existing SQLite records)

A checkbox is only marked complete after implementation and relevant automated/manual validation.
