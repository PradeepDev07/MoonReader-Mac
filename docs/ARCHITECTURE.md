# Architecture

## Product constraints
- Native macOS application.
- Hybrid implementation: SwiftUI interface + Rust core.
- Offline/local-first. No cloud synchronization in the initial product.
- Original book files remain unchanged during normal reading.

## Layering

1. **SwiftUI/AppKit presentation**: windows, navigation, menus, toolbar, settings, accessibility and macOS integration.
2. **Presentation adapters**: view models and typed use-case calls; no document parsing in views.
3. **Rust core**: format detection, metadata extraction, library operations, search/indexing, reading-position models and persistence.
4. **Rendering frameworks**: WKWebView for EPUB XHTML/CSS; PDFKit for PDF. Native rendering is preferred over a custom browser/PDF engine.
5. **Local persistence**: SQLite database plus app-managed caches and user-selected source files.

## Rust/Swift boundary
UniFFI proc-macros define the public Rust API and generate Swift bindings. Export coarse-grained, typed commands and immutable result records. Do not cross the FFI boundary for every scroll event, character typed or rendering callback. Keep implementation modules private unless they are intentionally part of the foreign-language API.

## EPUB pipeline
1. Validate archive limits and entry paths.
2. Parse container.xml and locate the OPF package.
3. Parse metadata, manifest, spine and navigation.
4. Resolve chapter and asset references safely.
5. Provide sanitized/local resources to WKWebView through a controlled scheme handler.
6. Disable scripts and remote network loading by default.
7. Persist reading location and annotations separately from the source EPUB.

EPUB CFI or equivalent structural anchors should be used for robust reading positions and annotations, with quote/context fallbacks.

## PDF pipeline
Use PDFKit for document display, selection, page navigation and supported annotations. Persist application-specific metadata separately and test export/import behavior before promising round-trip compatibility.

## Storage
SQLite is the source of truth for app metadata. Original book files are referenced, not copied by default. Caches (covers, thumbnails, extracted safe assets) are rebuildable. Database migrations must be versioned and tested.

## Security
Imported documents are untrusted. Enforce archive entry count, compressed/uncompressed size and nesting limits; reject path traversal and symlinks where unsafe; prevent remote resource loads; avoid script execution; handle malformed XML/HTML defensively; and never expose arbitrary local filesystem paths to WebKit.

## Platform baseline
Initial deployment target: macOS 13. Verify API availability for every framework/API. Apple Silicon is the first build target; universal Apple Silicon + Intel distribution can be evaluated later.
