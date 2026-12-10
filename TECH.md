# Technical specifications — kefoXML

## Process and cancellation

kefoXML is a normal foreground macOS application, not a login item, launch agent, menu-bar-only app, or daemon. Long operations run on worker queues to keep the window responsive. Each operation has a cancellation token; child processes, network tasks, hashing, copy loops, and XML parsing respond to cancellation. Temporary and partial outputs are cleaned up, and active work is cancelled when the app exits.

## Converter formats

The Converter handles XML, TXT, Markdown (`.md`), JSON, HTML, CSV, and LOG payloads in plain form or wrapped as GZip (`.gz`), BZip2 (`.bz2`), or a single-file ZIP archive (`.zip`). The payload format is inferred from the filename and preserved during compression conversion. Codec changes use a temporary decoded XML or text bridge instead of nesting compressed files. GZip and BZip2 streams and ZIP archive contents are tested; XML is additionally parsed for well-formedness. Compression comparison reports byte sizes and encoding time for plain, GZip, BZip2, and ZIP outputs. Compatibility guidance is advisory and format-specific.

The ZIP contract is deliberately limited to one safe top-level member. ZIP extraction rejects multi-member archives and path-bearing member names. The system `/usr/bin/zip`, `/usr/bin/unzip`, `/usr/bin/gzip`, and `/usr/bin/bzip2` tools perform container operations. The app does not silently rewrite a text document's content or transcode its character encoding.

## DSwiki Add-on and merge modes

MediaWiki-specific discovery, download, merging, and indexing live only in the DSwiki Add-on. Local inputs are non-empty `.xml.bz2` files with a common two-letter language prefix. **Individual** merges complete MediaWiki XML documents, preserving the first document's root/site information and appending page elements in the chosen order without deduplication. **Fragmented** reconstructs genuinely local byte-fragment inputs by ordered decompression/concatenation, then validates the complete XML document.

MWCFE exports are different: their compressed files are XML documents containing page-ID ranges, not raw byte pieces of one XML stream. MWCFE selection automatically chooses **Fragmented** for the user-facing workflow, but processing is routed to the XML parser-based page merger. The parser retains the first site's root and `<siteinfo>`, and emits pages from each selected range in listed order. It never concatenates MWCFE compressed bytes. The DSwiki indexer always receives validated plain XML, and all produced `articles.db*` streams are checked with BZip2 integrity tests.

Wiki IDs map to DSwiki language codes only when the ID is exactly a supported two-letter ASCII prefix followed by `wiki`. For example, `frwiki` maps to `fr` after removing the suffix; the full identifier is not treated as a language prefix.

## Manual DSwiki handoff

The DSwiki add-on uses a sidebar to separate Sources, the MWCFE library, Merge & index, and Handoff while keeping all sections in the same model. Handoff never runs automatically. The user chooses an existing `dswiki-<language>-merged-build/` folder and starts inspection with an explicit button.

Inspection is read-only and cancellable. The interface shows the current archive or validation step and the file being checked. It reads `dswiki-resume.json`, checks staged archive count and BZip2 integrity when the checkpoint says staging completed, and checks index-file presence. It parses a merged XML file only when no checkpoint or trusted legacy log proves that validation already succeeded. For a pre-checkpoint build, the historical `Validated merged XML:` and `Running bundled DSwiki indexer` log entries together prove that merging and validation completed; this avoids rescanning every archive and the full XML before proposing indexing. If the log also says `Indexer completed successfully.` and all required index and database files exist, detection proposes output validation instead of rerunning the indexer. Older builds without reliable log evidence are treated conservatively and may require XML validation or manual phase selection. Inspection does not create directories, write logs, or delete files.

Every detected proposal requires confirmation. If the user declines, the interface shows a phase picker; the selected phase then requires its own final confirmation. Staging requires the user to reselect the original inputs. Before removing the interrupted build folder, it checks the file count, language prefix, regular-file status, and BZip2 integrity; MWCFE inputs also pass their manifest SHA-256 check. Merging starts from the validated staged archives and replaces any partial merged XML. Indexing reuses the existing plain merged XML, skips staging and merging, and does not repeat validation when the checkpoint or trusted legacy log proves it already passed. After confirmation it replaces the old indexer copy with the launcher and core executable, then deletes only `articles.*` outputs before rerunning `dwiki-indexer-port`. Progress messages from the indexer are buffered and logged only at 10% intervals; other diagnostics pass through unchanged. Validation checks the existing index and database streams without rerunning the indexer. Existing partial index files are listed before an indexing restart.

The atomic JSON checkpoint records the current phase, merge mode, language code, whether input files are MWCFE page ranges, and expected input count. The workflow updates it at staging, merging, indexing, validation, and completion boundaries. Artifact checks remain necessary because a process can stop between writing an output and updating its checkpoint.

## MWCFE catalogue, verification, and local library

All discovery and downloads use the official root `https://dumps.wikimedia.org/other/mediawiki_content_current/`. MWCFE directories are organized by wiki ID, snapshot date, and `xml/bzip2`; country selection supplies language suggestions, not a claim that each country has one national wiki.[2]

The app fetches a ready snapshot manifest before exposing downloadable entries. Only safe `.xml.bz2` filenames listed in that snapshot's `SHA256SUMS` are accepted. Each selected file is streamed to a temporary file, hashed incrementally, compared with the manifest, and only then moved into the local library. The persistent library is under `~/Library/Application Support/kefoXML/MWCFE/<wiki-id>/<snapshot-date>/`; files retain their official names rather than order-number prefixes. The library explorer lists stored snapshots, provides a downloaded-only filter for country-search wiki suggestions, and supports deleting selected downloaded files.

Before staging a library file for indexing, the add-on copies it into the new build folder and recomputes SHA-256 against the retained snapshot manifest. It then tests the BZip2 stream/CRC. A changed or corrupted library file cannot proceed to merging. Local user-provided files have no official checksum, so their BZip2 integrity is checked before merge.

## Storage, output, and app bundle

Each new DSwiki build is created in a new `dswiki-<language>-merged-build/` directory and never overwrites an existing build. The build preserves staged inputs, merged XML, the copied indexer, indexed database, activity log, and `dswiki-resume.json`; scratch files are removed. Manual handoff is the only path that resumes an existing build. Disk preflight is advisory and allows substantial working room for downloads, merged XML, and indexed output.

The repository has no root `Contents/` directory. Swift sources live in `Code/`. Raw app inputs live in root `Resources/`: `Resources/Info.plist`, `Resources/AppIcon.icns`, and `Resources/Add-ons/DSwiki/dwiki-indexer-port` plus `Resources/Add-ons/DSwiki/GPL-3.0.txt`. The packaged `dwiki-indexer-port` is a launcher; it runs the bundled DSwiki binary under its required original basename, `indexer`. New and resumed build folders contain both `bin/dwiki-indexer-port` and `bin/indexer` for the same reason.

The single `build.sh` creates `kefoXML.app` and performs app compilation and packaging directly in that bundle. It copies the raw indexer binary to `Contents/Resources/Add-ons/DSwiki/indexer`, creates the `dwiki-indexer-port` launcher beside it, and compiles `Code/*.swift` to `Contents/MacOS/kefoXML`. Swift's compiler cache lives temporarily in the ignored root `.build/` directory and is deleted after signing; the exit trap also removes it after a failed build. Root `MacOS/` and `_CodeSignature/` are cleaned on entry and exit if stale. The app's own `Contents/_CodeSignature` is retained. The `.app` is ignored and untracked; no project file or documentation depends on an existing bundle. `README.md` and `TECH.md` remain separate and outside the app.

## Verification status

The converter and DSwiki workflow previously passed ARM64 builds and fixture-based tests for TXT GZip/ZIP/BZip2 conversions and comparison, XML bridge conversion and validation, `frwiki`/`enwiki` code mapping, SHA-256 verification, page-range merging, local fragment reconstruction, and MWCFE library scans. Current handoff changes pass an ARM64 Swift typecheck, and `build.sh` compiles and signature-verifies the app bundle. The indexer launcher was checked without input to verify that it calls the core under the required `indexer` basename. No resume or processing was started on the Seagate build, and no new fixture suite or live multi-gigabyte XML scan was run. The live network download action has not been end-to-end exercised in these fixture tests.

## References

[1]: https://wikitech.wikimedia.org/wiki/MediaWiki_Content_File_Exports "MediaWiki Content File Exports"
[2]: https://dumps.wikimedia.org/other/mediawiki_content_current/ "Wikimedia Foundation current content exports"
[3]: https://dumps.wikimedia.org/other/mediawiki_content_current/frwiki/2026-11-01/xml/bzip2/ "Example MWCFE snapshot directory"
[4]: https://dumps.wikimedia.org/other/mediawiki_content_current/frwiki/2026-11-01/xml/bzip2/SHA256SUMS "Example snapshot SHA256SUMS manifest"
[5]: https://wikitech.wikimedia.org/wiki/MediaWiki_Content_File_Exports/WikiId_Mappings "Wikimedia Foundation wiki ID mappings"
