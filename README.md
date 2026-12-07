# XML Converter for macOS

XML Converter is a native macOS utility for working with XML data and preparing DSwiki offline dictionaries. Its straightforward Converter and DSwiki Add-on tabs keep general compression tools separate from MediaWiki-specific features; all MediaWiki and DSwiki operations live only in the add-on.

## What it does

### Converter

- Convert plain `.xml`, GZip `.xml.gz`, and BZip2 `.xml.bz2` files.
- Decode through a temporary plain-XML bridge when changing between compressed formats, avoiding nested compression.
- Validate XML structure and compressed-stream integrity.
- Compare plain XML, GZip, and BZip2 output size and local compression time, with practical compatibility notes.

### DSwiki Add-on

- Choose local `.xml.bz2` files or search current Wikimedia content dumps by country.
- Review and edit the suggested wiki ID, snapshot date, and manifest-listed shards.
- Download only from Wikimedia's official current content-dump tree and verify each selected shard against that snapshot's `SHA256SUMS` before use.
- Merge ordered complete dumps or reconstruct ordered fragments, then validate XML and build the indexed DSwiki database.
- Check generated BZip2 database streams before reporting a successful build.

Both tabs show operation status and progress where measurable, and offer a Cancel action for long-running work. The app stays a normal foreground macOS application; closing its last window cancels and waits for active work before quitting.

## Build

From this folder, run:

```sh
./build_app.sh
```

The script compiles the Swift sources with the installed macOS toolchain, bundles the DSwiki indexer and its GPL-3.0 license, and ad-hoc signs `XML Converter.app`. It uses the adjacent DSwiki build resources when available, or retains the bundled indexer/license fallback. The Markdown documentation stays in the project folder and is not copied into the app bundle.

For source layout, merge behavior, progress/cancellation details, dump discovery, country mapping limitations, and checksum rules, see [TECH.md](TECH.md).
