import Foundation

struct DSwikiAddonResult {
    let folderURL: URL
    let articleCount: UInt32
    let mergedPageCount: Int?
    let databaseFileCount: Int
}

enum DSwikiMergeMode: String, CaseIterable, Identifiable {
    case completeDumps
    case orderedFragments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .completeDumps: return "Complete MediaWiki dumps"
        case .orderedFragments: return "Fragments of one XML document"
        }
    }

    var explanation: String {
        switch self {
        case .completeDumps:
            return "Each input is a complete MediaWiki XML document. The first dump supplies root and siteinfo; page elements follow the selected order."
        case .orderedFragments:
            return "Each .xml.bz2 contains a byte-range part of the same XML document. Parts are concatenated in order, then validated."
        }
    }
}

enum DSwikiInputSource {
    case local([URL])
    case wikimedia(snapshot: WikimediaDumpSnapshot, files: [WikimediaDumpFile])
}

enum DSwikiAddonWorkflow {
    static func run(
        source: DSwikiInputSource,
        mode: DSwikiMergeMode,
        outputParentURL: URL,
        cancellation: OperationCancellation,
        onLog: @escaping (String) -> Void,
        onStatus: @escaping (String, String) -> Void,
        onProgress: @escaping (Double?) -> Void
    ) throws -> DSwikiAddonResult {
        try cancellation.check()
        let manager = FileManager.default
        let remoteInfo: (WikimediaDumpSnapshot, [WikimediaDumpFile])?
        let requestedArchives: [URL]
        let languageCode: String
        switch source {
        case .local(let archives):
            remoteInfo = nil
            requestedArchives = archives
            guard !archives.isEmpty else { throw XMLConverterError.message("Select at least one .xml.bz2 input.") }
            let normalizedPaths = archives.map { $0.standardizedFileURL.path }
            guard Set(normalizedPaths).count == archives.count else {
                throw XMLConverterError.message("The input order contains the same file more than once.")
            }
            for archive in archives {
                try cancellation.check()
                guard archive.lastPathComponent.lowercased().hasSuffix(".xml.bz2") else {
                    throw XMLConverterError.message("Only .xml.bz2 inputs are supported by this DSwiki add-on: \(archive.lastPathComponent)")
                }
                let values = try archive.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                    throw XMLConverterError.message("The selected input is not a non-empty regular file: \(archive.path)")
                }
            }
            let languageCodes = Set(archives.map { Self.languageCode(from: $0) })
            guard languageCodes.count == 1, let detected = languageCodes.first, isDSwikiLanguageCode(detected) else {
                throw XMLConverterError.message("Input filenames must share the same two-letter language prefix, such as frwiki-…xml.bz2.")
            }
            languageCode = detected
        case .wikimedia(let snapshot, let files):
            remoteInfo = (snapshot, files)
            guard !files.isEmpty else { throw XMLConverterError.message("Select at least one XML shard from the checksum-verified snapshot.") }
            guard Set(files.map(\.fileName)).count == files.count,
                  files.allSatisfy({ snapshot.files.contains($0) }) else {
                throw XMLConverterError.message("The selected remote shards do not belong to this snapshot manifest.")
            }
            let prefix = String(snapshot.wikiID.prefix(while: { $0.isLetter }))
            guard isDSwikiLanguageCode(prefix) else {
                throw XMLConverterError.message("DSwiki needs a two-letter language code; this wiki ID does not map to a supported DSwiki language prefix.")
            }
            languageCode = prefix.lowercased()
            requestedArchives = []
        }
        let inputCount = remoteInfo?.1.count ?? requestedArchives.count
        if mode == .orderedFragments && inputCount < 2 {
            throw XMLConverterError.message("Fragment mode requires at least two ordered .xml.bz2 inputs.")
        }

        let inputSizes = try requestedArchives.map { url -> Int64 in
            Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        let totalInputBytes = inputSizes.reduce(Int64(0), +)
        let largestInputBytes = inputSizes.max() ?? 0
        let freeAttributes = try manager.attributesOfFileSystem(forPath: outputParentURL.path)
        let freeBytes = (freeAttributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let baseEstimate = max(Int64(1) * 1_073_741_824, totalInputBytes * 12 + largestInputBytes * 8 + 536_870_912)
        let requiredBytes = remoteInfo == nil ? baseEstimate : max(Int64(2) * 1_073_741_824, baseEstimate)
        guard freeBytes >= requiredBytes else {
            throw XMLConverterError.message("Estimated free-space need: \(XMLConverterEngine.byteString(requiredBytes)); available: \(XMLConverterEngine.byteString(freeBytes)). Choose a volume with more space.")
        }

        let buildRoot = outputParentURL.appendingPathComponent("dswiki-\(languageCode)-merged-build", isDirectory: true)
        guard !manager.fileExists(atPath: buildRoot.path) else {
            throw XMLConverterError.message("The output folder already exists: \(buildRoot.path). Choose a different parent folder; existing files are never overwritten.")
        }
        let sourcesFolder = buildRoot.appendingPathComponent("raw/sources", isDirectory: true)
        let rawFolder = buildRoot.appendingPathComponent("raw", isDirectory: true)
        let workingDirectory = rawFolder.appendingPathComponent(".merge-work", isDirectory: true)
        let binFolder = buildRoot.appendingPathComponent("bin", isDirectory: true)
        let outputFolder = buildRoot.appendingPathComponent("output/dswiki", isDirectory: true)
        try manager.createDirectory(at: sourcesFolder, withIntermediateDirectories: true)
        try manager.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: workingDirectory) }
        try manager.createDirectory(at: binFolder, withIntermediateDirectories: true)
        try manager.createDirectory(at: outputFolder, withIntermediateDirectories: true)

        let logger = try AddonWorkflowLogger(url: outputFolder.appendingPathComponent("automation.log"))
        func log(_ text: String) {
            logger.write(text)
            onLog(text)
        }
        let sourceLabel: String
        if let (snapshot, _) = remoteInfo {
            sourceLabel = "Wikimedia \(snapshot.wikiID), snapshot \(snapshot.date) (SHA256SUMS verified)"
        } else {
            sourceLabel = "Local files"
        }
        log("XML Converter — DSwiki Add-on\nMode: \(mode.title)\nSource: \(sourceLabel)\nPreserved input order:\n")

        var stagedArchives: [URL] = []
        switch source {
        case .local(let archives):
            for (index, sourceURL) in archives.enumerated() {
                try cancellation.check()
                let staged = sourcesFolder.appendingPathComponent(String(format: "%02d-", index + 1) + sourceURL.lastPathComponent)
                onStatus("Staging input \(index + 1) of \(archives.count)…", sourceURL.lastPathComponent)
                try XMLConverterEngine.copyFile(sourceURL, to: staged, cancellation: cancellation) { fraction in
                    let local = fraction ?? 0
                    onProgress((Double(index) + local) / Double(max(1, archives.count)) * 0.16)
                }
                try XMLConverterEngine.validateCompressed(staged, format: .bzip2, onOutput: log, cancellation: cancellation)
                stagedArchives.append(staged)
                log(String(format: "%02d. %@\n", index + 1, sourceURL.path))
            }
        case .wikimedia(let snapshot, let files):
            let selectedSnapshot = WikimediaDumpSnapshot(
                wikiID: snapshot.wikiID,
                date: snapshot.date,
                directoryURL: snapshot.directoryURL,
                manifestURL: snapshot.manifestURL,
                manifestText: snapshot.manifestText,
                files: files
            )
            onStatus("Downloading verified Wikimedia shards…", "Every selected archive is checked against SHA256SUMS before use.")
            stagedArchives = try WikimediaCatalog.downloadAndVerify(
                selectedSnapshot,
                to: sourcesFolder,
                cancellation: cancellation,
                onStatus: { status in onStatus(status, "Downloaded content is streamed to disk and SHA-256 checked.") },
                onProgress: { fraction in onProgress(0.16 + (fraction ?? 0) * 0.42) }
            )
            for (index, archive) in stagedArchives.enumerated() {
                try cancellation.check()
                onStatus("Testing BZip2 stream \(index + 1) of \(stagedArchives.count)…", archive.lastPathComponent)
                try XMLConverterEngine.validateCompressed(archive, format: .bzip2, onOutput: log, cancellation: cancellation)
                log(String(format: "%02d. verified %@\n", index + 1, archive.lastPathComponent))
            }
        }
        onProgress(0.58)
        log("\n")

        guard let bundledIndexer = Bundle.main.resourceURL?.appendingPathComponent("indexer"),
              manager.isExecutableFile(atPath: bundledIndexer.path) else {
            throw XMLConverterError.message("The bundled DSwiki indexer is missing. Build the app using build_app.sh.")
        }
        let indexerURL = binFolder.appendingPathComponent("indexer")
        try cancellation.check()
        try manager.copyItem(at: bundledIndexer, to: indexerURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexerURL.path)

        let mergedURL = rawFolder.appendingPathComponent("\(languageCode)-merged.xml")
        let mergedPageCount: Int?
        switch mode {
        case .completeDumps:
            onStatus("Merging complete MediaWiki dumps…", "Streaming pages in source order; retaining siteinfo from the first dump.")
            onProgress(nil)
            mergedPageCount = try MediaWikiXMLMerger.mergeCompleteBzip2Dumps(
                stagedArchives,
                workingDirectory: workingDirectory,
                to: mergedURL,
                cancellation: cancellation,
                onProgress: { onStatus($0, "Original or SHA-256-verified inputs remain preserved in raw/sources/.") },
                onOutput: log
            )
        case .orderedFragments:
            onStatus("Combining ordered XML fragments…", "Decompressing each part once and validating the reconstructed document.")
            onProgress(nil)
            try MediaWikiXMLMerger.concatenateXMLFragments(
                stagedArchives,
                workingDirectory: workingDirectory,
                to: mergedURL,
                cancellation: cancellation,
                onProgress: { onStatus($0, "Fragment order is the order shown in the list.") },
                onOutput: log
            )
            mergedPageCount = nil
        }
        try cancellation.check()
        log("Validated merged XML: raw/\(mergedURL.lastPathComponent) (\(XMLConverterEngine.byteString(XMLConverterEngine.fileSize(mergedURL))))\n")

        onStatus("Indexing merged XML…", "This may take a while; generated database sizes are monitored.")
        onProgress(nil)
        log("\nRunning bundled DSwiki indexer…\n")
        let indexerTimer = makeOutputMonitor(folder: outputFolder, onStatus: onStatus)
        defer { indexerTimer.cancel() }
        try ProcessRunner.run(
            executableURL: indexerURL,
            arguments: [mergedURL.path],
            workingDirectory: outputFolder,
            cancellation: cancellation,
            onOutput: log
        )
        try cancellation.check()
        indexerTimer.cancel()
        log("\nIndexer completed successfully.\n")

        for name in ["articles.ifo", "articles.idx", "articles.ao1", "articles.ao2"] {
            try cancellation.check()
            guard XMLConverterEngine.fileSize(outputFolder.appendingPathComponent(name)) > 0 else {
                throw XMLConverterError.message("Missing or empty indexer output: output/dswiki/\(name)")
            }
        }
        let databaseFiles = try manager.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.hasPrefix("articles.db") && XMLConverterEngine.fileSize($0) > 0 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !databaseFiles.isEmpty else {
            throw XMLConverterError.message("The indexer did not create any non-empty articles.db* files.")
        }
        for (index, database) in databaseFiles.enumerated() {
            try cancellation.check()
            onStatus("Checking \(database.lastPathComponent)…", "Verifying BZip2 stream and CRC.")
            onProgress(0.86 + Double(index) / Double(max(1, databaseFiles.count)) * 0.12)
            log("Checking \(database.lastPathComponent)… ")
            try XMLConverterEngine.validateCompressed(database, format: .bzip2, onOutput: log, cancellation: cancellation)
            log("PASS\n")
        }

        try cancellation.check()
        let ifoData = try Data(contentsOf: outputFolder.appendingPathComponent("articles.ifo"))
        let reportedLanguage = String(bytes: ifoData.prefix(2), encoding: .ascii)?.lowercased()
        guard ifoData.count >= 6, reportedLanguage == languageCode else {
            throw XMLConverterError.message("The generated articles.ifo language code does not match the DSwiki language prefix (expected \(languageCode)).")
        }
        let articleCount = UInt32(ifoData[2]) | (UInt32(ifoData[3]) << 8) | (UInt32(ifoData[4]) << 16) | (UInt32(ifoData[5]) << 24)
        guard articleCount > 0 else { throw XMLConverterError.message("The generated .ifo header reports zero indexed articles.") }
        onProgress(1)
        log("\nVerified \(articleCount) indexed articles; \(databaseFiles.count) database file(s) passed CRC checks.\n")
        return DSwikiAddonResult(folderURL: buildRoot, articleCount: articleCount, mergedPageCount: mergedPageCount, databaseFileCount: databaseFiles.count)
    }

    private static func languageCode(from url: URL) -> String {
        let withoutBZ2 = url.deletingPathExtension().lastPathComponent
        let stem = withoutBZ2.lowercased().hasSuffix(".xml") ? String(withoutBZ2.dropLast(4)) : withoutBZ2
        return String(stem.prefix(2)).lowercased()
    }

    private static func isDSwikiLanguageCode(_ value: String) -> Bool {
        value.count == 2 && value.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
    }

    private static func makeOutputMonitor(folder: URL, onStatus: @escaping (String, String) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .seconds(3))
        timer.setEventHandler {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let total = files.filter { $0.lastPathComponent.hasPrefix("articles.") }
                .reduce(Int64(0)) { $0 + XMLConverterEngine.fileSize($1) }
            onStatus("Indexing merged XML…", "Current indexed output: \(XMLConverterEngine.byteString(total))")
        }
        timer.resume()
        return timer
    }
}

private final class AddonWorkflowLogger {
    private let lock = NSLock()
    private let handle: FileHandle

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    func write(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        try? handle.write(contentsOf: data)
    }

    deinit { try? handle.close() }
}
