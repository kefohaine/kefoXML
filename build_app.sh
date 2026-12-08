#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTENTS="$ROOT/Contents"
MODULE_CACHE="$ROOT/.build/ModuleCache"
INFO_PLIST="$CONTENTS/Info.plist"
ICON_SOURCE="$CONTENTS/Resources/AppIcon.icns"
INDEXER_SOURCE="$CONTENTS/Resources/indexer"
LICENSE_SOURCE="$CONTENTS/Resources/GPL-3.0.txt"
OUTPUT_BINARY="$CONTENTS/MacOS/XMLConverter"
ARCH="$(uname -m)"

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

for input in "$INFO_PLIST" "$ICON_SOURCE" "$LICENSE_SOURCE"; do
  if [[ ! -f "$input" ]]; then
    echo "Missing raw Contents input: $input" >&2
    exit 1
  fi
done
if [[ ! -x "$INDEXER_SOURCE" ]]; then
  echo "Missing executable raw Contents indexer: $INDEXER_SOURCE" >&2
  exit 1
fi
INDEXER_ARCHS="$(lipo -archs "$INDEXER_SOURCE")"
if [[ " $INDEXER_ARCHS " != *" $ARCH "* ]]; then
  echo "DSwiki indexer does not support $ARCH (available: $INDEXER_ARCHS)." >&2
  exit 1
fi

# A new compile invalidates any signature mirrored from a prior manual release.
rm -rf "$CONTENTS/_CodeSignature"
mkdir -p "$MODULE_CACHE" "$CONTENTS/MacOS" "$CONTENTS/Resources"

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
  -o "$OUTPUT_BINARY"

plutil -lint "$INFO_PLIST"
file "$OUTPUT_BINARY"
echo "Compiled raw app Contents: $CONTENTS"
