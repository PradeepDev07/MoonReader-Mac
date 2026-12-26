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

## Rust

From repository root:

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

## Swift

Generate the Rust-to-Swift UniFFI bindings before building the app:

```sh
bash scripts/generate-swift-bindings.sh
cd apps/macos
swift build
swift test
```

The generated files are written to `target/generated/swift` and are build artifacts, not source files.

## Xcode
Open the Swift package folder in Xcode, or later open the generated Xcode project/workspace once app packaging is introduced.

## Resource constraints
For an 8 GB Apple Silicon Mac, build one target at a time, avoid unnecessary parallel builds, and keep generated artifacts out of Git. Use `CARGO_BUILD_JOBS=2` if memory pressure becomes an issue.

## Current limitation
The initial repository bootstrap is a scaffold, not a complete reader. Feature status is tracked in docs/ROADMAP.md.
