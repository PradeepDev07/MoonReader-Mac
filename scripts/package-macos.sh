#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/MoonReader.app"
DMG_STAGING="$DIST_DIR/dmg-staging"
DMG_PATH="$DIST_DIR/MoonReader-Mac-arm64.dmg"

echo "1/6 Building moonreader-core (release)..."
cargo build -p moonreader-core --release

echo "2/6 Generating UniFFI Swift bindings..."
bash "$ROOT_DIR/scripts/generate-swift-bindings.sh"

echo "3/6 Building MoonReader macOS app (release)..."
SWIFT_FLAGS=(-c release --jobs 2)
if [[ "${SWIFT_DISABLE_SANDBOX:-0}" == "1" ]]; then
  SWIFT_FLAGS+=(--disable-sandbox)
fi
(cd "$ROOT_DIR/apps/macos" && swift build "${SWIFT_FLAGS[@]}")

SWIFT_BIN_DIR="$(cd "$ROOT_DIR/apps/macos" && swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
EXECUTABLE_PATH="$SWIFT_BIN_DIR/MoonReader"
DYLIB_PATH="$ROOT_DIR/target/release/libmoonreader_core.dylib"

if [[ ! -x "$EXECUTABLE_PATH" ]]; then
  echo "Missing release executable at $EXECUTABLE_PATH" >&2
  exit 1
fi
if [[ ! -f "$DYLIB_PATH" ]]; then
  echo "Missing release dylib at $DYLIB_PATH" >&2
  exit 1
fi

echo "4/6 Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Resources"

cp "$ROOT_DIR/packaging/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"
cp "$EXECUTABLE_PATH" "$APP_BUNDLE/Contents/MacOS/MoonReader"
cp "$DYLIB_PATH" "$APP_BUNDLE/Contents/Frameworks/libmoonreader_core.dylib"

ICON_PATH="$ROOT_DIR/packaging/AppIcon.icns"
if [ ! -f "$ICON_PATH" ]; then
  echo "error: missing app icon at $ICON_PATH" >&2
  exit 1
fi
cp "$ICON_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

chmod +x "$APP_BUNDLE/Contents/MacOS/MoonReader"
install_name_tool -delete_rpath "$ROOT_DIR/target/debug" "$APP_BUNDLE/Contents/MacOS/MoonReader" 2>/dev/null || true
install_name_tool -id "@rpath/libmoonreader_core.dylib" "$APP_BUNDLE/Contents/Frameworks/libmoonreader_core.dylib"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/MoonReader" 2>/dev/null || true
if otool -L "$APP_BUNDLE/Contents/MacOS/MoonReader" | grep -q "libmoonreader_core.dylib"; then
  OLD_DEP="$(otool -L "$APP_BUNDLE/Contents/MacOS/MoonReader" | awk '/libmoonreader_core.dylib/{print $1; exit}')"
  if [[ -n "$OLD_DEP" && "$OLD_DEP" != "@rpath/libmoonreader_core.dylib" ]]; then
    install_name_tool -change "$OLD_DEP" "@rpath/libmoonreader_core.dylib" "$APP_BUNDLE/Contents/MacOS/MoonReader"
  fi
fi

echo "5/6 Code signing..."
ENTITLEMENTS="$ROOT_DIR/packaging/MoonReader.entitlements"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" \
    "$APP_BUNDLE/Contents/Frameworks/libmoonreader_core.dylib"
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" \
    --sign "$DEVELOPER_ID_APPLICATION" "$APP_BUNDLE"
else
  echo "DEVELOPER_ID_APPLICATION not set; applying ad-hoc signature for local verification."
  codesign --force --sign - "$APP_BUNDLE/Contents/Frameworks/libmoonreader_core.dylib"
  codesign --force --entitlements "$ENTITLEMENTS" --sign - "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ "${SKIP_DMG:-0}" == "1" ]]; then
  echo "6/6 Skipping DMG creation (SKIP_DMG=1)."
  exit 0
fi

echo "6/6 Packaging DMG at $DMG_PATH..."
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/MoonReader.app"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "MoonReader Mac" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
hdiutil verify "$DMG_PATH"
rm -rf "$DMG_STAGING"

if [[ -n "${DEVELOPER_ID_APPLICATION:-}" && -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  echo "Submitting DMG for Apple notarization..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$APPLE_NOTARY_KEYCHAIN_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
else
  echo "Skipping Apple notarization (requires DEVELOPER_ID_APPLICATION and APPLE_NOTARY_KEYCHAIN_PROFILE)."
fi

echo "Packaged: $APP_BUNDLE and $DMG_PATH"
