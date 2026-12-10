#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CODE_DIR="$ROOT/Code"
RESOURCES_DIR="$ROOT/Resources"
INFO_PLIST="$RESOURCES_DIR/Info.plist"
ICON_SOURCE="$RESOURCES_DIR/AppIcon.icns"
INDEXER_SOURCE="$RESOURCES_DIR/Add-ons/DSwiki/dwiki-indexer-port"
LICENSE_SOURCE="$RESOURCES_DIR/Add-ons/DSwiki/GPL-3.0.txt"
APP="$ROOT/kefoXML.app"
CONTENTS="$APP/Contents"
APP_RESOURCES="$CONTENTS/Resources"
BUILD_CACHE="$ROOT/.build"
MODULE_CACHE="$BUILD_CACHE/ModuleCache"
ROOT_MACOS="$ROOT/MacOS"
ROOT_SIGNATURE="$ROOT/_CodeSignature"
ARCH="$(uname -m)"

cleanup() {
  local status=$?
  trap - EXIT
  # Root-level paths are stale build intermediates; the app's internal signature is preserved.
  rm -rf "$ROOT_MACOS" "$ROOT_SIGNATURE" "$BUILD_CACHE" || true
  if [[ $status -ne 0 ]]; then
    rm -rf "$APP" || true
  fi
  exit "$status"
}
trap cleanup EXIT

# Build directly in the ignored release bundle; no project staging directory is used.
rm -rf "$ROOT_MACOS" "$ROOT_SIGNATURE" "$BUILD_CACHE" "$APP"

if [[ "$ARCH" != "arm64" && "$ARCH" != "x86_64" ]]; then
  echo "Unsupported build architecture: $ARCH" >&2
  exit 1
fi

SOURCES=()
while IFS= read -r -d '' source; do
  SOURCES+=("$source")
done < <(find "$CODE_DIR" -type f -name '*.swift' -print0 | sort -z)
if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "No Swift sources found under $CODE_DIR" >&2
  exit 1
fi

for input in "$INFO_PLIST" "$ICON_SOURCE" "$LICENSE_SOURCE"; do
  if [[ ! -f "$input" ]]; then
    echo "Missing raw project input: $input" >&2
    exit 1
  fi
done
if [[ ! -x "$INDEXER_SOURCE" ]]; then
  echo "Missing executable DSwiki indexer: $INDEXER_SOURCE" >&2
  exit 1
fi

plutil -lint "$INFO_PLIST"
if [[ "$(plutil -extract CFBundleExecutable raw -o - "$INFO_PLIST")" != "kefoXML" ]]; then
  echo "Info.plist CFBundleExecutable must be kefoXML." >&2
  exit 1
fi
if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$INFO_PLIST")" != "com.kefoxml.macos" ]]; then
  echo "Info.plist CFBundleIdentifier must be com.kefoxml.macos." >&2
  exit 1
fi

INDEXER_ARCHS="$(lipo -archs "$INDEXER_SOURCE")"
if [[ " $INDEXER_ARCHS " != *" $ARCH "* ]]; then
  echo "DSwiki indexer does not support $ARCH (available: $INDEXER_ARCHS)." >&2
  exit 1
fi

mkdir -p "$CONTENTS/MacOS" "$APP_RESOURCES/Add-ons/DSwiki" "$MODULE_CACHE"
cp -p "$INFO_PLIST" "$CONTENTS/Info.plist"
cp -p "$ICON_SOURCE" "$APP_RESOURCES/AppIcon.icns"
cp -p "$INDEXER_SOURCE" "$APP_RESOURCES/Add-ons/DSwiki/indexer"
cp -p "$LICENSE_SOURCE" "$APP_RESOURCES/Add-ons/DSwiki/GPL-3.0.txt"
cat > "$APP_RESOURCES/Add-ons/DSwiki/dwiki-indexer-port" <<'EOF'
#!/bin/sh
SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd) || exit 1
exec "$SCRIPT_DIR/indexer" "$@"
EOF
chmod 755 "$APP_RESOURCES/Add-ons/DSwiki/indexer" "$APP_RESOURCES/Add-ons/DSwiki/dwiki-indexer-port"

swiftc \
  -module-cache-path "$MODULE_CACHE" \
  -parse-as-library \
  -swift-version 5 \
  -O \
  -target "$ARCH-apple-macosx13.0" \
  -framework SwiftUI \
  -framework AppKit \
  -framework UniformTypeIdentifiers \
  "${SOURCES[@]}" \
  -o "$CONTENTS/MacOS/kefoXML"

file "$CONTENTS/MacOS/kefoXML"
plutil -lint "$CONTENTS/Info.plist"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
rm -rf "$BUILD_CACHE"
test -x "$CONTENTS/MacOS/kefoXML"
test -x "$APP_RESOURCES/Add-ons/DSwiki/indexer"
test -x "$APP_RESOURCES/Add-ons/DSwiki/dwiki-indexer-port"
echo "Signed manual release app created and verified in place: $APP"
echo "The root .build cache is removed after signing; stale root MacOS/ and _CodeSignature/ are removed on exit."
