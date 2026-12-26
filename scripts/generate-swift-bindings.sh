#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

OUTPUT_DIR="$ROOT_DIR/target/generated/swift"
SWIFT_TARGET_DIR="$ROOT_DIR/apps/macos/Sources/MoonReaderCore"
FFI_TARGET_DIR="$ROOT_DIR/apps/macos/Sources/MoonReaderCoreFFI"

cargo build -p moonreader-core
rm -rf "$OUTPUT_DIR" "$SWIFT_TARGET_DIR" "$FFI_TARGET_DIR"
mkdir -p "$OUTPUT_DIR" "$SWIFT_TARGET_DIR" "$FFI_TARGET_DIR"

cargo run -p moonreader-core --bin uniffi-bindgen -- generate \
  --library "$ROOT_DIR/target/debug/libmoonreader_core.dylib" \
  --language swift \
  --out-dir "$OUTPUT_DIR"

shopt -s nullglob
swift_files=("$OUTPUT_DIR"/*.swift)
header_files=("$OUTPUT_DIR"/*.h)
module_maps=("$OUTPUT_DIR"/*.modulemap)

if (( ${#swift_files[@]} == 0 || ${#header_files[@]} == 0 || ${#module_maps[@]} == 0 )); then
  echo "UniFFI did not produce the expected Swift, C header, and module map files." >&2
  find "$OUTPUT_DIR" -maxdepth 1 -type f -print >&2
  exit 1
fi

cp "${swift_files[@]}" "$SWIFT_TARGET_DIR/"
cp "${header_files[@]}" "$FFI_TARGET_DIR/"
cp "${module_maps[0]}" "$FFI_TARGET_DIR/module.modulemap"

echo "Generated Swift bindings and FFI module in apps/macos/Sources."
