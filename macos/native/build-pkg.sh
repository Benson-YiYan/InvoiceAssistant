#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/native/build-app.sh"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$ROOT/native/Info.plist")"
PKG="$ROOT/发票小秘书-$VERSION-arm64.pkg"
pkgbuild --component "$ROOT/发票小秘书.app" --install-location /Applications "$PKG"
echo "$PKG"
