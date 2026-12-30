#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
swift build -c release --package-path native
APP="$ROOT/发票小秘书.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp native/.build/release/InvoiceAssistant "$APP/Contents/MacOS/InvoiceAssistant"
cp native/Info.plist "$APP/Contents/Info.plist"
cp assets/InvoiceIcon.icns "$APP/Contents/Resources/InvoiceIcon.icns"
dot_clean "$APP"
find "$APP" -name '._*' -type f -delete
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 2.0.0" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 2.0.0" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string InvoiceIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
codesign --force --deep --sign - "$APP"
echo "$APP"
