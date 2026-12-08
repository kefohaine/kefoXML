# XML Converter for macOS

A native macOS utility for converting and validating text-file compression, with a separate DSwiki add-on for preparing offline dictionaries. The app runs as a foreground windowed application and shows cancellable progress for long-running work.

## Converter

Convert XML, TXT, Markdown, JSON, HTML, CSV, and LOG files between uncompressed, GZip, BZip2, and single-file ZIP containers. Compressed-to-compressed conversions use a temporary uncompressed bridge; archives are never nested. Validate compression integrity (and XML well-formedness for XML), compare output sizes and compression times, and review compatibility notes.

## DSwiki Add-on

Use local `.xml.bz2` inputs or browse Wikimedia Foundation's **MediaWiki Content File Exports (MWCFE)** by country and wiki ID. The MWCFE area acts as a persistent library: download selected page-range files to Application Support, check each against the snapshot's `SHA256SUMS`, filter wiki suggestions to downloaded editions, and remove downloaded files. Before indexing, every selected library file is checked against its SHA-256 again.

Merge modes are **Individual** for complete local dumps and **Fragmented** for ordered local XML fragments. MWCFE files are page-range XML documents, so the add-on merges their page elements with an XML parser; it does not concatenate archive bytes. The indexed output is built from validated plain XML, and generated BZip2 database streams are integrity-tested.

## Build

The root-level `Contents/` directory is the canonical app-content tree and mirrors the structure used by the macOS bundle: `Info.plist`, `MacOS/`, and `Resources/` (icon, DSwiki indexer, and license). Swift sources remain in `Sources/`.

For an ordinary compile, run:

```sh
./build_app.sh
```

This compiles `Sources/*.swift` into `Contents/MacOS/XMLConverter`; it does not create or read `XML Converter.app`. To manually prepare a release bundle, run:

```sh
./package_release.sh
```

That explicit release step copies the root `Contents/` tree into `XML Converter.app` and ad-hoc signs it. The `.app` bundle is ignored and untracked; no source, build, or documentation file depends on it. `README.md` and `TECH.md` remain at the project root and outside the app bundle.

For implementation details and verification, see [TECH.md](TECH.md).
