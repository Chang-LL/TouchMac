#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/TouchMac.app"

VERSION="0.1.0"
MAKE_ARCHIVE=false
LAUNCH_APP=false
INSTALL_APP=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2#v}"
      shift 2
      ;;
    --archive)
      MAKE_ARCHIVE=true
      shift
      ;;
    --open)
      LAUNCH_APP=true
      shift
      ;;
    --install)
      INSTALL_APP=true
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

ARCH="$(uname -m)"
echo "[TouchMac] Building release binary (v$VERSION, $ARCH)..."
cd "$SCRIPT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/TouchMacApp"

echo "[TouchMac] Packaging $APP_BUNDLE ..."
mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/TouchMacApp"
cp -R "$ROOT_DIR/pwa" "$APP_BUNDLE/Contents/Resources/pwa"
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>TouchMacApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.changll.TouchMac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TouchMac</string>
    <key>CFBundleDisplayName</key>
    <string>TouchMac</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>TouchMac 需要屏幕录制权限以将 Mac 画面与游戏声音实时传输到局域网内的 iPad。</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${TOUCHMAC_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  if security find-identity -p codesigning 2>/dev/null | grep -q '"TouchMac Local Signing"'; then
    SIGN_IDENTITY="TouchMac Local Signing"
  else
    APPLE_DEV="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1 || true)"
    if [[ -n "$APPLE_DEV" ]]; then
      SIGN_IDENTITY="$APPLE_DEV"
    else
      SIGN_IDENTITY="-"
    fi
  fi
fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "[TouchMac] Ad-hoc signing app bundle (permissions may reset on rebuild)..."
else
  echo "[TouchMac] Signing app bundle with persistent identity: $SIGN_IDENTITY"
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

if [[ "$MAKE_ARCHIVE" == "true" ]]; then
  ZIP_NAME="TouchMac-v${VERSION}-macos-${ARCH}.zip"
  DMG_NAME="TouchMac-v${VERSION}-macos-${ARCH}.dmg"
  ZIP_PATH="$DIST_DIR/$ZIP_NAME"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  DMG_STAGING="$DIST_DIR/dmg-staging"

  echo "[TouchMac] Creating $ZIP_NAME ..."
  rm -f "$ZIP_PATH" "$DMG_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

  echo "[TouchMac] Creating $DMG_NAME ..."
  rm -rf "$DMG_STAGING"
  mkdir -p "$DMG_STAGING"
  cp -R "$APP_BUNDLE" "$DMG_STAGING/TouchMac.app"
  ln -s /Applications "$DMG_STAGING/Applications"
  hdiutil create -volname "TouchMac v${VERSION}" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
  rm -rf "$DMG_STAGING"

  echo "[TouchMac] Writing SHA256SUMS.txt ..."
  (
    cd "$DIST_DIR"
    shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > SHA256SUMS.txt
  )
  echo "[TouchMac] Release artifacts ready in $DIST_DIR:"
  ls -lh "$ZIP_PATH" "$DMG_PATH" "$DIST_DIR/SHA256SUMS.txt"
fi

INSTALLED_BUNDLE="/Applications/TouchMac.app"
SHOULD_INSTALL="$INSTALL_APP"
if [[ "$LAUNCH_APP" == "true" && -d "$INSTALLED_BUNDLE" ]]; then
  SHOULD_INSTALL=true
fi

TARGET_TO_OPEN="$APP_BUNDLE"
if [[ "$SHOULD_INSTALL" == "true" || "$LAUNCH_APP" == "true" ]]; then
  # Gracefully quit any running TouchMac instance before replacing or relaunching
  if pgrep -x TouchMacApp >/dev/null 2>&1; then
    echo "[TouchMac] Stopping running TouchMac instance..."
    osascript -e 'tell application "TouchMac" to quit' >/dev/null 2>&1 || true
    sleep 0.5
    pkill -x TouchMacApp >/dev/null 2>&1 || true
  fi
fi

if [[ "$SHOULD_INSTALL" == "true" ]]; then
  echo "[TouchMac] Installing to $INSTALLED_BUNDLE ..."
  rm -rf "$INSTALLED_BUNDLE"
  ditto "$APP_BUNDLE" "$INSTALLED_BUNDLE"
  TARGET_TO_OPEN="$INSTALLED_BUNDLE"
fi

if [[ "$LAUNCH_APP" == "true" ]]; then
  echo "[TouchMac] Launching $TARGET_TO_OPEN ..."
  open "$TARGET_TO_OPEN"
  echo "[TouchMac] Done! Look for the TouchMac icon in your top menu bar."
fi
