#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Sia"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

XCODE_SDK="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
if [ -d "$XCODE_SDK" ]; then
  export SDKROOT="$XCODE_SDK"
fi

mkdir -p /tmp/sia-module-cache /tmp/sia-swiftpm-cache
export CLANG_MODULE_CACHE_PATH="/tmp/sia-module-cache"
export SWIFT_MODULECACHE_PATH="/tmp/sia-module-cache"
export TMPDIR="/tmp"

echo "Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release \
  --cache-path /tmp/sia-swiftpm-cache \
  --disable-sandbox \
  -Xswiftc -module-cache-path -Xswiftc /tmp/sia-module-cache

BIN_PATH="$(swift build -c release --cache-path /tmp/sia-swiftpm-cache --disable-sandbox --show-bin-path)/$APP_NAME"
if [ ! -f "$BIN_PATH" ]; then
  echo "Error: Built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

swift -module-cache-path /tmp/sia-module-cache "$ROOT_DIR/scripts/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Sia</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.sia.assistant</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Sia</string>
    <key>CFBundleDisplayName</key>
    <string>Sia</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.1.2</string>
    <key>CFBundleVersion</key>
    <string>18</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Sia listens on your default MacBook microphone for “Hey Sia” and your voice requests.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Sia uses on-device speech recognition to transcribe your voice privately on your Mac.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Sia uses Automation to open apps, control system settings, and automate tasks when you ask.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Sia uses Screen Recording only when you ask her to look at or read your screen locally.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Sia reads and creates Calendar events on your Mac when you ask about your schedule.</string>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>Sia reads and creates Apple Reminders on your Mac when you ask her to manage reminders.</string>
</dict>
</plist>
PLIST

SIGN_ID="${SIA_CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Sia Local Dev[^"]*\)".*/\1/p; s/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [ -n "$SIGN_ID" ]; then
  echo "Signing $APP_BUNDLE with identity: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
else
  echo "Signing $APP_BUNDLE (ad-hoc)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE successfully!"
