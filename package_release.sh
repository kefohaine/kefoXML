#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTENTS="$ROOT/Contents"
APP="$ROOT/XML Converter.app"
STAGING_ROOT="$ROOT/.build/release"
STAGING_APP="$STAGING_ROOT/XML Converter.app"

# Release packaging is explicit; the ordinary build only compiles into root Contents.
"$ROOT/build_app.sh"
for required in \
  "$CONTENTS/Info.plist" \
  "$CONTENTS/MacOS/XMLConverter" \
  "$CONTENTS/Resources/AppIcon.icns" \
  "$CONTENTS/Resources/indexer" \
  "$CONTENTS/Resources/GPL-3.0.txt"; do
  if [[ ! -f "$required" ]]; then
    echo "Missing release input: $required" >&2
    exit 1
  fi
done

rm -rf "$STAGING_APP"
mkdir -p "$STAGING_APP"
ditto "$CONTENTS" "$STAGING_APP/Contents"
plutil -lint "$STAGING_APP/Contents/Info.plist"
codesign --force --deep --sign - "$STAGING_APP"
codesign --verify --deep --strict "$STAGING_APP"

# Replace only the ignored release artifact after the staged app has passed signing.
rm -rf "$APP"
mv "$STAGING_APP" "$APP"
# Keep the root Contents tree as an exact mirror of the signed release bundle.
ditto "$APP/Contents" "$CONTENTS"
codesign --verify --deep --strict "$APP"
echo "Manual release app created: $APP"
