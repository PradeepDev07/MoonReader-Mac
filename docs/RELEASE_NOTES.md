# MoonReader Mac v0.1.0 Release Notes

## Highlights
- **Native macOS 13+ Core & UI**: SwiftUI + AppKit interface backed by a pure-safe Rust (`unsafe_code = "forbid"`) core bridged via UniFFI and SQLite (migrations v1–v8).
- **Multi-Format Reader**:
  - Hardened EPUB 2/3 reader with bounded ZIP inspection, markup/CSS sanitization, controlled `WKURLSchemeHandler`, isolated `WKContentWorld.defaultClient` styling, Scroll / Single / Two-Page modes, bookmarks, structural reading position restore, and SQLite FTS5 search.
  - Native PDFKit viewer with thumbnails, outline, search, highlights, underlines, notes, freehand ink markup, and Markdown / JSON / annotated-copy export.
  - Dedicated readers for CBZ comics and reflowable TXT, Markdown, HTML, FB2, RTF, DOCX, and ODT documents.
- **Library Management & Productivity**:
  - Security-scoped bookmarks, EPUB/PDF/FB2/DOCX/ODT metadata extraction, cover thumbnails, collections, tags, smart collections, duplicate detection & merge, and bulk metadata editing.
  - Offline macOS Text-to-Speech, offline macOS Dictionary lookup, optional explicit-opt-in translation adapter, optional explicit-opt-in OPDS & Calibre catalog import, and 14-day reading statistics.
- **Reliability & Packaging**:
  - Atomic `.mrbackup` backup/restore with BLAKE3 verification and pre-restore safety copies, WAL crash recovery, missing-file relinking, 10k-book query benchmarks, and automated `.app` + `.dmg` packaging via `scripts/package-macos.sh`.

## Known Distribution Limitation
- Local and CI packaging currently applies ad-hoc code signing (`codesign --sign -`) when `DEVELOPER_ID_APPLICATION` and `APPLE_NOTARY_KEYCHAIN_PROFILE` are not provided. Apple Developer ID signing and notarization require valid Apple Developer credentials and Xcode `notarytool`.
