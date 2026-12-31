#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/native/build-app.sh"
PKG="$ROOT/发票小秘书-2.1.0-arm64.pkg"
pkgbuild --component "$ROOT/发票小秘书.app" --install-location /Applications "$PKG"
echo "$PKG"
