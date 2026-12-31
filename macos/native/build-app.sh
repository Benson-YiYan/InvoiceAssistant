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
swift native/compile-localizations.swift native/Translations "$APP/Contents/Resources"
dot_clean "$APP"
find "$APP" -name '._*' -type f -delete
codesign --force --deep --sign - "$APP"
echo "$APP"
