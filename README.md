# kefoXML for macOS

A native macOS utility for converting and validating text-file compression, with a separate DSwiki add-on for preparing offline dictionaries. The app remains a foreground windowed application and shows cancellable progress for long-running work.

## Converter

Convert XML, TXT, Markdown, JSON, HTML, CSV, and LOG files between uncompressed, GZip, BZip2, and single-file ZIP containers. Compressed-to-compressed conversions use a temporary uncompressed XML or text bridge; archives are never nested. Validate compression integrity (and XML well-formedness for XML), compare output sizes and compression times, and review compatibility notes.

## DSwiki Add-on

Use local `.xml.bz2` inputs or browse Wikimedia Foundation's **MediaWiki Content File Exports (MWCFE)** by country and wiki ID. The MWCFE area acts as a persistent library: download selected page-range files to Application Support, check each against the snapshot's `SHA256SUMS`, filter wiki suggestions to downloaded editions, and remove downloaded files. Before indexing, every selected library file is checked against its SHA-256 again.

Merge modes are **Individual** for complete local dumps and **Fragmented** for ordered local XML fragments. MWCFE files are page-range XML documents, so the add-on merges their page elements with an XML parser; it does not concatenate archive bytes. The indexed output is built from validated plain XML, and generated BZip2 database streams are integrity-tested.

The add-on is organized into a sidebar for **Sources**, **MWCFE library**, **Merge & index**, and **Handoff**. Handoff is manual: choose an existing build folder and run read-only, cancellable phase detection. kefoXML proposes the detected phase and asks for confirmation before changing files. If that proposal is declined, choose a phase from the list and confirm the selected action before it runs. Resuming at indexing uses the existing merged XML and skips input staging and merging. For older builds, the activity log can prove that XML validation already succeeded, so detection can avoid rescanning very large archives and XML files. Partial index files are identified in the confirmation before they are replaced. `dwiki-indexer-port` remains the launcher name; it runs the legacy DSwiki binary with its required basename, `indexer`. The activity log records indexer progress only at 10% intervals.

## Repository layout and build

Swift sources are in `Code/`. Raw app inputs are in root `Resources/`: `Info.plist`, `AppIcon.icns`, and the DSwiki add-on files under `Resources/Add-ons/DSwiki/` (`dwiki-indexer-port` and its license). There is no root `Contents/` tree; the generated app has its own `kefoXML.app/Contents/` structure.

Run the single build-and-release command:

```sh
./build.sh
```

`build.sh` creates and builds `kefoXML.app` directly: it copies the raw app inputs into the bundle and compiles `Code/*.swift` straight to `kefoXML.app/Contents/MacOS/kefoXML`. It uses the root `.build/` directory only for Swift's compiler cache, then removes that cache after signing; it also removes stale root `MacOS/` and `_CodeSignature/` paths on exit. The app bundle's internal `Contents/_CodeSignature` is retained. The generated `.app` is ignored and untracked, and is only a manual release artifact—not an input required by the project. `README.md` and `TECH.md` remain separate at the repository root and are not copied into the app.

For implementation details and verification, see [TECH.md](TECH.md).
