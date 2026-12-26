# MoonReader Mac

A native macOS eBook library and reader, built with SwiftUI and a Rust core.

> Project status: Phases 0.1–0.9 implemented and CI-tested; `.app` bundle and `.dmg` packaging implemented in `scripts/package-macos.sh` (Developer ID signing and Apple notarization require Apple Developer credentials).

## Product direction

- Native macOS interface using SwiftUI and AppKit where appropriate.
- Rust core for document inspection, metadata, library operations, indexing and persistence.
- UniFFI as the planned Rust/Swift boundary.
- WebKit for EPUB content rendering and PDFKit for PDF viewing/annotation.
- Local-first storage using SQLite. No account or cloud sync is required.

## Repository layout

- `crates/moonreader-core`: Rust domain/core library.
- `apps/macos`: Swift Package containing the native macOS shell.
- `docs`: architecture, roadmap and development guidance.
- `.github/workflows`: continuous integration.

## Development prerequisites

- macOS 13 or later (deployment target; verify API availability before using newer APIs).
- Xcode and its command-line tools.
- Rust stable toolchain.
- Git.

## Build and test

Rust:

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

Swift macOS shell:

```sh
cd apps/macos
swift build
swift test
```

The Swift package builds both a development shell and a packaged `.app`/DMG via `bash scripts/package-macos.sh`. Developer ID signing and notarization require `DEVELOPER_ID_APPLICATION` and `APPLE_NOTARY_KEYCHAIN_PROFILE` environment variables.

## Engineering principles

1. Preserve original imported book files; never silently rewrite them.
2. Treat imported archives and document markup as untrusted input.
3. Keep normal reading fully offline.
4. Use stable document locations for bookmarks and annotations, not page numbers alone.
5. Keep UI concerns in Swift and document/domain logic in Rust.
6. Add tests and update `docs/ROADMAP.md` with every meaningful feature.

See [Architecture](docs/ARCHITECTURE.md), [Roadmap](docs/ROADMAP.md), [Development](docs/DEVELOPMENT.md), [User Guide](docs/USER_GUIDE.md), [Security](docs/SECURITY.md), [Formats](docs/FORMATS.md), and [Release Notes](docs/RELEASE_NOTES.md).
