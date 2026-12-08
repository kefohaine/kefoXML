#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$ROOT/.." && pwd)"
APP="$ROOT/XML Converter.app"
MODULE_CACHE="$ROOT/.build/ModuleCache"
INDEXER_SOURCE="$PROJECT_ROOT/dswiki-build/bin/indexer"
LICENSE_SOURCE="$PROJECT_ROOT/dswiki-build/src/dswiki/tags/indexer-1.1.0/COPYING"
INDEXER_BUNDLE="$APP/Contents/Resources/indexer"
LICENSE_BUNDLE="$APP/Contents/Resources/GPL-3.0.txt"
ARCH="$(uname -m)"
ICON_SOURCE="$ROOT/AppIcon.icns"
ICON_BUNDLE="$APP/Contents/Resources/AppIcon.icns"

if [[ "$ARCH" != "arm64" && "$ARCH" != "x86_64" ]]; then
  echo "Unsupported build architecture: $ARCH" >&2
  exit 1
fi
SOURCES=()
while IFS= read -r -d '' source; do
  SOURCES+=("$source")
done < <(find "$ROOT/Sources" -type f -name '*.swift' -print0 | sort -z)
if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "No Swift sources found under $ROOT/Sources" >&2
  exit 1
fi

mkdir -p "$MODULE_CACHE" "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "Missing app icon source: $ICON_SOURCE" >&2
  exit 1
fi
cp "$ICON_SOURCE" "$ICON_BUNDLE"
if [[ -x "$INDEXER_SOURCE" ]]; then
  cp "$INDEXER_SOURCE" "$INDEXER_BUNDLE"
elif [[ ! -x "$INDEXER_BUNDLE" ]]; then
  echo "Missing corrected DSwiki indexer source and bundled fallback." >&2
  exit 1
fi
if [[ -f "$LICENSE_SOURCE" ]]; then
  cp "$LICENSE_SOURCE" "$LICENSE_BUNDLE"
elif [[ ! -f "$LICENSE_BUNDLE" ]]; then
  echo "Missing DSwiki indexer GPL-3.0 license source and bundled fallback." >&2
  exit 1
fi
chmod 755 "$INDEXER_BUNDLE"
rm -f "$APP/Contents/MacOS/DSwikiBuilder"

swiftc \
  -parse-as-library \
  -module-cache-path "$MODULE_CACHE" \
  -swift-version 5 \
  -O \
  -target "$ARCH-apple-macosx13.0" \
  -framework SwiftUI \
  -framework AppKit \
  -framework UniformTypeIdentifiers \
  "${SOURCES[@]}" \
  -o "$APP/Contents/MacOS/XMLConverter"

plutil -lint "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
echo "Built: $APP"
file "$APP/Contents/MacOS/XMLConverter"
