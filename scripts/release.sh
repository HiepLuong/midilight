#!/usr/bin/env bash
set -euo pipefail

# Midilight Universal macOS Release Script (.app + .dmg, arm64 + x86_64)
# Usage:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="midilight-notary" \
#   ./scripts/release.sh
#
# For a local ad-hoc signed build without notarization:
#   LOCAL_ADHOC=1 ./scripts/release.sh

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT_DIR/Midilight.xcodeproj"
SCHEME="Midilight"
BUILD_DIR="$ROOT_DIR/build/release"
ARCHIVE_PATH="$BUILD_DIR/Midilight.xcarchive"
EXPORT_APP="$BUILD_DIR/Midilight.app"
VERSION="${VERSION:-1.0.0}"
DMG_PATH="$BUILD_DIR/Midilight-${VERSION}-Universal.dmg"
COMPONENT_PKG="$BUILD_DIR/Midilight-component.pkg"
INSTALLER_PKG="$BUILD_DIR/Midilight-${VERSION}-Universal.pkg"
ENTITLEMENTS="$ROOT_DIR/Midilight/Midilight.entitlements"

DEVELOPER_ID="${DEVELOPER_ID:-}"
INSTALLER_ID="${INSTALLER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
LOCAL_ADHOC="${LOCAL_ADHOC:-0}"

mkdir -p "$BUILD_DIR"
rm -rf "$ARCHIVE_PATH" "$EXPORT_APP" "$DMG_PATH" "$COMPONENT_PKG" "$INSTALLER_PKG"

echo "==> Archiving Universal Binary (arm64 + x86_64)..."
if [[ "$LOCAL_ADHOC" == "1" ]]; then
  xcodebuild archive \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -archivePath "$ARCHIVE_PATH" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_REQUIRED=NO
else
  if [[ -z "$DEVELOPER_ID" ]]; then
    echo "Error: Set DEVELOPER_ID or run with LOCAL_ADHOC=1" >&2
    exit 1
  fi
  xcodebuild archive \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration Release \
    -archivePath "$ARCHIVE_PATH" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$DEVELOPER_ID" \
    OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime"
fi

echo "==> Exporting Midilight.app..."
cp -R "$ARCHIVE_PATH/Products/Applications/Midilight.app" "$EXPORT_APP"

echo "==> Verifying Universal Binary architectures & bundle size..."
lipo -info "$EXPORT_APP/Contents/MacOS/Midilight"
du -sh "$EXPORT_APP"

if [[ "$LOCAL_ADHOC" != "1" ]]; then
  echo "==> Signing .app with Hardened Runtime..."
  codesign --force --deep --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    --sign "$DEVELOPER_ID" \
    "$EXPORT_APP"
  codesign --verify --deep --strict --verbose=2 "$EXPORT_APP"

  if [[ -n "$NOTARY_PROFILE" ]]; then
    echo "==> Notarizing & stapling Midilight.app..."
    APP_ZIP="$BUILD_DIR/Midilight-app.zip"
    ditto -c -k --keepParent "$EXPORT_APP" "$APP_ZIP"
    xcrun notarytool submit "$APP_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$EXPORT_APP"
    rm -f "$APP_ZIP"
  fi
fi

echo "==> Building Midilight-Universal.dmg..."
if command -v create-dmg >/dev/null 2>&1; then
  create-dmg \
    --volname "Midilight" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 100 \
    --icon "Midilight.app" 175 190 \
    --hide-extension "Midilight.app" \
    --app-drop-link 425 190 \
    "$DMG_PATH" \
    "$EXPORT_APP"
else
  echo "Note: create-dmg not installed; falling back to hdiutil."
  DMG_STAGING="$BUILD_DIR/dmg_staging"
  rm -rf "$DMG_STAGING"
  mkdir -p "$DMG_STAGING"
  cp -R "$EXPORT_APP" "$DMG_STAGING/"
  ln -s /Applications "$DMG_STAGING/Applications"
  hdiutil create -volname "Midilight" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
  rm -rf "$DMG_STAGING"
fi

if [[ "$LOCAL_ADHOC" != "1" && -n "$NOTARY_PROFILE" ]]; then
  echo "==> Signing, notarizing & stapling DMG..."
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG_PATH"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
fi

echo "==> Building native macOS Installer (.pkg)..."
pkgbuild \
  --component "$EXPORT_APP" \
  --install-location "/Applications" \
  --identifier "com.midilight.app.pkg" \
  --version "$VERSION" \
  "$COMPONENT_PKG"

DIST_XML="$BUILD_DIR/distribution.xml"
cat > "$DIST_XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Midilight ${VERSION}</title>
    <organization>com.midilight</organization>
    <domains enable_localSystem="true"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="com.midilight.app.pkg"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="com.midilight.app.pkg" visible="false">
        <pkg-ref id="com.midilight.app.pkg"/>
    </choice>
    <pkg-ref id="com.midilight.app.pkg" version="${VERSION}" onConclusion="none">Midilight-component.pkg</pkg-ref>
</installer-gui-script>
EOF

if [[ "$LOCAL_ADHOC" != "1" && -n "$INSTALLER_ID" ]]; then
  productbuild \
    --distribution "$DIST_XML" \
    --package-path "$BUILD_DIR" \
    --sign "$INSTALLER_ID" \
    "$INSTALLER_PKG"
else
  productbuild \
    --distribution "$DIST_XML" \
    --package-path "$BUILD_DIR" \
    "$INSTALLER_PKG"
fi
rm -f "$COMPONENT_PKG" "$DIST_XML"

echo "==> Release complete:"
ls -lh "$DMG_PATH" "$INSTALLER_PKG"
