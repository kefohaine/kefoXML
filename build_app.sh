#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/XML Converter.app"
MODULE_CACHE="$ROOT/.build/ModuleCache"
APP_INFO_SOURCE="$ROOT/AppInfo.plist"
APP_INFO_BUNDLE="$APP/Contents/Info.plist"
INDEXER_SOURCE="$ROOT/Resources/indexer"
LICENSE_SOURCE="$ROOT/Resources/GPL-3.0.txt"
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

for input in "$APP_INFO_SOURCE" "$ICON_SOURCE" "$LICENSE_SOURCE"; do
  if [[ ! -f "$input" ]]; then
    echo "Missing raw project build input: $input" >&2
    exit 1
  fi
done
if [[ ! -x "$INDEXER_SOURCE" ]]; then
  echo "Missing executable raw project DSwiki indexer: $INDEXER_SOURCE" >&2
  exit 1
fi
INDEXER_ARCHS="$(lipo -archs "$INDEXER_SOURCE")"
if [[ " $INDEXER_ARCHS " != *" $ARCH "* ]]; then
  echo "DSwiki indexer does not support $ARCH (available: $INDEXER_ARCHS)." >&2
  exit 1
fi

mkdir -p "$MODULE_CACHE" "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$APP_INFO_SOURCE" "$APP_INFO_BUNDLE"
cp "$ICON_SOURCE" "$ICON_BUNDLE"
cp "$INDEXER_SOURCE" "$INDEXER_BUNDLE"
cp "$LICENSE_SOURCE" "$LICENSE_BUNDLE"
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
