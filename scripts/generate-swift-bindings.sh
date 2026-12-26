#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

cargo build -p moonreader-core
mkdir -p target/generated/swift
cargo run -p moonreader-core --bin uniffi-bindgen -- generate \
  --library target/debug/libmoonreader_core.dylib \
  --language swift \
  --out-dir target/generated/swift

echo "UniFFI Swift bindings generated in target/generated/swift"
