# Technical specifications — XML Converter

## Product and process model

XML Converter is a foreground macOS application with a regular Dock/window identity. It is not a login item, launch agent, menu-bar-only app or daemon. Closing the last window quits the app. Before the app exits, active foreground work is cancelled and the app waits for its child processes and network tasks to stop.

Long-running UI actions run on worker queues only to keep the window responsive. Each action has a cancellable operation controller. Child `gzip`, `bzip2` and DSwiki indexer processes are terminated and awaited on cancellation. Downloads use cancellable URLSession tasks. XML parsers, file-copy loops, hashing loops and shard loops periodically check cancellation. Temporary and partial files are cleaned on exit/cancel; verified source archives and successful outputs are retained.

The Converter tab handles plain XML, GZip XML and BZip2 XML. Compressed-to-compressed conversion always decodes through raw XML before encoding the destination. Validation checks both the compression stream and XML well-formedness. Comparison encodes temporary GZip/BZip2 outputs from one decoded XML input; reported time measures encoding, not the later checksum test.

The DSwiki Add-on is the only part that handles MediaWiki dump selection/merging. It supports local `.xml.bz2` archives and remote Wikimedia catalogue snapshots. Complete-dump mode retains the first root/siteinfo and combines ordered page elements without deduplication. Fragment mode concatenates ordered decompressed byte ranges and accepts the result only if it parses as one complete XML document. The indexer receives validated plain XML; generated database BZip2 streams are integrity-tested.

## Wikimedia catalogue and country resolution

All catalogue requests and dump downloads are rooted at `https://dumps.wikimedia.org/other/mediawiki_content_current/`. The official listing is arranged by `wiki_id`, then snapshot date, then `xml/bzip2`; it is not a country catalogue.[2] Wikimedia documents each wiki export as a per-wiki dataset and gives the `SHA256SUMS` location as `{dataset}/{wiki_id}/{date}/xml/bzip2/SHA256SUMS`.[1]

The app's country selector uses a local country-to-language suggestion table. On selection, it searches the official root listing for matching `xxwiki` editions and checks dates newest-first. Because a wiki ID represents a language/project rather than a country, the user may edit the wiki ID, select another matched language edition, or enter one directly. Countries with several common language editions expose more than one suggestion. The selector is a convenience, not a claim that every country has one unique national Wikipedia.

The application downloads the snapshot `SHA256SUMS` manifest before any archive. A missing manifest means the snapshot is not ready, so search proceeds to the next older listed date. The manifest supplies SHA-256 fingerprints and relative paths; the app only accepts safe `.xml.bz2` entries in that snapshot directory.[1] Each archive is streamed to a temporary file, then SHA-256 is computed incrementally and compared with the manifest before it is admitted to the merge. Any missing, malformed, unexpected-path or mismatched entry fails the remote operation; checksum-mismatched files are removed. The manifest is preserved beside the verified downloads in the DSwiki build folder.

The catalogue search presents the selected wiki ID, ready snapshot date, manifest availability and archive list. The user explicitly starts download/indexing; selecting a country alone never triggers a large download. Progress is reported per shard and by received bytes when the server reports a content length. Local files cannot be checked against a remote manifest; they are checked with the BZip2 stream/CRC test before merging.

## Merge, indexing and integrity

Local inputs must be regular, non-empty `.xml.bz2` files with a shared two-letter language prefix. Complete-dump mode accepts one dump for direct indexing or multiple dumps for merging; fragment mode requires at least two pieces. Remote inputs inherit the language code from the resolved `xxwiki` ID. Complete MediaWiki documents are parsed incrementally to avoid holding large XML files in memory. Only the first dump's root attributes and siteinfo are emitted; page elements are emitted in the selected/listed order. Duplicate page IDs are not reconciled.

The add-on creates a fresh `dswiki-<language>-merged-build/` folder and never overwrites an existing build. The folder retains the original/verified archives, downloaded `SHA256SUMS` when remote, merged plain XML, copied indexer, output database and `automation.log`. Temporary per-shard XML and incomplete downloads are removed when work ends. Every `articles.db*` output must pass BZip2 integrity validation before success is shown.

Disk preflight uses local input sizes where known. Remote file sizes are learned while downloading; users should allow substantial additional room for the downloaded archives, the merged XML, temporary processing and DSwiki index. Disk estimates are advisory, not a guarantee.

## User-facing progress and cancellation

The Converter and DSwiki Add-on each show a phase/status badge, an indeterminate activity indicator for unknown-duration work, and a determinate bar for copy/download/known stage progress. Cancel requests are acknowledged as “Cancelling…”; controls stay locked until the worker and child process have stopped. A successful operation exposes its final output; a cancelled/failed build is not reported as complete. On last-window close or app termination, the same cancellation path runs and the app waits before exiting.

## Build and bundle rules

`build_app.sh` compiles all `Sources/*.swift` files using the installed macOS Swift toolchain, writes the `XMLConverter` executable into `XML Converter.app`, bundles the indexer and its required GPL-3.0 license, and ad-hoc signs the bundle. Project documentation (`README.md` and `TECH.md`) is kept at the project root and is not copied into the `.app` bundle. The license file is retained in Resources for the bundled GPL-licensed indexer.

## Verification performed

The app was rebuilt for ARM64 macOS; `codesign --verify --deep --strict` and app-bundle plist validation passed, with `LSUIElement=false` and `LSBackgroundOnly=false`. Local smoke tests exercised XML → BZip2 → GZip conversion, validation/comparison, complete-dump merge, ordered fragment reconstruction, local BZip2 corruption rejection, successful SHA-256 verification, checksum-mismatch rejection and partial-file removal, parser cancellation, and an isolated end-to-end local DSwiki staging/merge/index/CRC-check run. A live, read-only catalogue check resolved the French country suggestion to `frwiki`, discovered ready snapshot `2026-11-01`, and parsed its four manifest-listed XML shards. No large remote dump shard was downloaded during that check.

## Official references

[1]: https://wikitech.wikimedia.org/wiki/MediaWiki_Content_File_Exports "MediaWiki Content File Exports"
[2]: https://dumps.wikimedia.org/other/mediawiki_content_current/ "Current MediaWiki content dumps"
[3]: https://dumps.wikimedia.org/other/mediawiki_content_current/frwiki/2026-11-01/xml/bzip2/ "Example ready current dump directory"
[4]: https://dumps.wikimedia.org/other/mediawiki_content_current/frwiki/2026-11-01/xml/bzip2/SHA256SUMS "Example SHA256SUMS manifest"
[5]: https://wikitech.wikimedia.org/wiki/MediaWiki_Content_File_Exports/WikiId_Mappings "Wikimedia wiki ID mappings"
