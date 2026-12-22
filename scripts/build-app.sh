#!/usr/bin/env bash
set -euo pipefail

# Builds a self-contained "KeyPilot.app" macOS menu bar application and packages
# a distributable zip + SHA256SUMS.txt (modeled after Tether's release pipeline).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"
APP_NAME="KeyPilot.app"
APP_BUNDLE="$DIST_DIR/$APP_NAME"
GIT_TAG_VERSION="$(git -C "$REPO_ROOT" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
VERSION="${VERSION:-${GIT_TAG_VERSION:-0.1.0}}"

echo "==> 1/4 Building KeyPilot (release)..."
(
  cd "$REPO_ROOT"
  swift build -c release
)

BIN_DIR="$(cd "$REPO_ROOT" && swift build -c release --show-bin-path)"
SWIFT_BIN="$BIN_DIR/KeyPilot"

echo "==> 2/4 Generating AppIcon.icns..."
ICON_SRC="$REPO_ROOT/Resources/AppIcon.icns"
if [ ! -f "$ICON_SRC" ] && [ -f "$SCRIPT_DIR/generate-icon.swift" ]; then
  swift "$SCRIPT_DIR/generate-icon.swift" "$ICON_SRC"
fi

echo "==> 3/4 Assembling $APP_BUNDLE (v${VERSION})..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$SWIFT_BIN" "$APP_BUNDLE/Contents/MacOS/KeyPilot"
chmod +x "$APP_BUNDLE/Contents/MacOS/KeyPilot"

if [ -f "$ICON_SRC" ]; then
  cp "$ICON_SRC" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh-Hans</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>zh-Hans</string>
    <string>en</string>
  </array>
  <key>CFBundleExecutable</key>
  <string>KeyPilot</string>
  <key>CFBundleIdentifier</key>
  <string>dev.nomanker.keypilot</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>KeyPilot</string>
  <key>CFBundleDisplayName</key>
  <string>KeyPilot</string>
  <key>LSHasLocalizedDisplayName</key>
  <true/>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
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
  <key>NSAccessibilityUsageDescription</key>
  <string>KeyPilot 需要辅助功能权限，以通过全局快捷键读取界面控件并执行点击、滚动、拖拽与窗口平铺。</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>KeyPilot 需要屏幕录制权限用于 100% 本地 Apple Vision OCR 与端侧图标检测，从而兼容不提供无障碍树的所有应用。</string>
</dict>
</plist>
PLIST

mkdir -p "$APP_BUNDLE/Contents/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/zh-Hans.lproj" "$APP_BUNDLE/Contents/Resources/Base.lproj"
for LPROJ in en.lproj zh-Hans.lproj Base.lproj; do
cat > "$APP_BUNDLE/Contents/Resources/$LPROJ/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "KeyPilot";
"CFBundleName" = "KeyPilot";
STRINGS
done

SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}' || true)"
fi
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}' || true)"
fi
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="-"
fi

if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "==> 4/4 Ad-hoc signing $APP_NAME (no Developer/Apple Development cert in Keychain)..."
else
  echo "==> 4/4 Signing $APP_NAME with stable identity ($SIGN_IDENTITY) to preserve macOS TCC permissions..."
fi

codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

ARCH="$(uname -m)"
ZIP_NAME="KeyPilot-macos-${ARCH}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH"
(
  cd "$DIST_DIR"
  ditto -c -k --sequesterRsrc --keepParent "$APP_NAME" "$ZIP_PATH"
  shasum -a 256 "$ZIP_NAME" > SHA256SUMS.txt
)

echo "Built app: $APP_BUNDLE"
echo "Built zip: $ZIP_PATH"
cat "$DIST_DIR/SHA256SUMS.txt"
