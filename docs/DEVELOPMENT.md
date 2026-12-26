# Development setup

## Requirements
- macOS 13+ recommended for running the application.
- Xcode with macOS SDK and command-line tools.
- Rust stable (edition 2024 support).
- Git.

## Verify tools

```sh
xcodebuild -version
swift --version
rustc --version
cargo --version
```

## Build the Rust core and Swift bridge

From the repository root:

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
bash scripts/generate-swift-bindings.sh
```

The binding script builds the Rust dynamic library, generates the UniFFI Swift wrapper, and places the generated Swift, C header, and module map into the Swift package source tree. These generated files are build artifacts and should not be committed.

## Build and test the macOS app

After generating the bridge:

```sh
cd apps/macos
swift package dump-package
swift build --jobs 2
swift test --jobs 2
```

The package links against `target/debug/libmoonreader_core.dylib` and embeds its directory as a runtime search path for local development.

## Xcode
Run the binding generation script before opening/building the Swift package in Xcode, so SwiftPM can discover the generated bridge target.

## Resource constraints
For an 8 GB Apple Silicon Mac, build one target at a time, avoid unnecessary parallel builds, and keep generated artifacts out of Git. Use `CARGO_BUILD_JOBS=2` if memory pressure becomes an issue.

## Current limitation
The Rust-to-Swift bridge currently exposes application metadata as a smoke-test API. Library import, book parsing, reading progress, and reader screens are still planned features; see `docs/ROADMAP.md`.
