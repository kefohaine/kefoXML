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
        case .completeDumps: return "Individual"
        case .orderedFragments: return "Fragmented"
        }
    }

    var explanation: String {
        switch self {
        case .completeDumps:
            return "Each input is an individual XML dump."
        case .orderedFragments:
            return "Local parts follow list order. MWCFE page-range files are merged as XML dumps."
        }
    }
}

enum DSwikiInputSource {
    case local([URL])
    case mwcfe(snapshot: WikimediaDumpSnapshot, files: [WikimediaDumpFile])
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
        let mwcfeInfo: (WikimediaDumpSnapshot, [WikimediaDumpFile])?
        let requestedArchives: [URL]
        let languageCode: String
        switch source {
        case .local(let archives):
            mwcfeInfo = nil
            requestedArchives = archives
            guard !archives.isEmpty else { throw KefoXMLError.message("Select at least one .xml.bz2 input.") }
            let normalizedPaths = archives.map { $0.standardizedFileURL.path }
            guard Set(normalizedPaths).count == archives.count else {
                throw KefoXMLError.message("The input order contains the same file more than once.")
            }
            for archive in archives {
                try cancellation.check()
                guard archive.lastPathComponent.lowercased().hasSuffix(".xml.bz2") else {
                    throw KefoXMLError.message("Only .xml.bz2 inputs are supported by this DSwiki add-on: \(archive.lastPathComponent)")
                }
                let values = try archive.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                    throw KefoXMLError.message("The selected input is not a non-empty regular file: \(archive.path)")
                }
            }
            let languageCodes = Set(archives.map { Self.languageCode(from: $0) })
            guard languageCodes.count == 1, let detected = languageCodes.first, isDSwikiLanguageCode(detected) else {
                throw KefoXMLError.message("Input filenames must share the same two-letter language prefix, such as frwiki-…xml.bz2.")
            }
            languageCode = detected
        case .mwcfe(let snapshot, let files):
            mwcfeInfo = (snapshot, files)
            guard !files.isEmpty else { throw KefoXMLError.message("Select at least one XML shard from the checksum-verified snapshot.") }
            guard Set(files.map(\.fileName)).count == files.count,
                  files.allSatisfy({ snapshot.files.contains($0) }) else {
                throw KefoXMLError.message("The selected files do not belong to this MWCFE snapshot manifest.")
            }
            guard let prefix = WikimediaCatalog.dswikiLanguageCode(forWikiID: snapshot.wikiID) else {
                throw KefoXMLError.message("No supported two-letter DSwiki language code can be derived from the MWCFE wiki ID \(snapshot.wikiID).")
            }
            languageCode = prefix
            requestedArchives = files.map { snapshot.directoryURL.appendingPathComponent($0.fileName) }
        }
        let inputCount = mwcfeInfo?.1.count ?? requestedArchives.count
        if mode == .orderedFragments && inputCount < 2 {
            throw KefoXMLError.message("Fragment mode requires at least two ordered .xml.bz2 inputs.")
        }

        let inputSizes = try requestedArchives.map { url -> Int64 in
            Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        let totalInputBytes = inputSizes.reduce(Int64(0), +)
        let largestInputBytes = inputSizes.max() ?? 0
        let freeAttributes = try manager.attributesOfFileSystem(forPath: outputParentURL.path)
        let freeBytes = (freeAttributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let baseEstimate = max(Int64(1) * 1_073_741_824, totalInputBytes * 12 + largestInputBytes * 8 + 536_870_912)
        let requiredBytes = mwcfeInfo == nil ? baseEstimate : max(Int64(2) * 1_073_741_824, baseEstimate)
        guard freeBytes >= requiredBytes else {
            throw KefoXMLError.message("Estimated free-space need: \(KefoXMLEngine.byteString(requiredBytes)); available: \(KefoXMLEngine.byteString(freeBytes)). Choose a volume with more space.")
        }

        let buildRoot = outputParentURL.appendingPathComponent("dswiki-\(languageCode)-merged-build", isDirectory: true)
        guard !manager.fileExists(atPath: buildRoot.path) else {
            throw KefoXMLError.message("The output folder already exists: \(buildRoot.path). Choose a different parent folder; existing files are never overwritten.")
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
        if let (snapshot, _) = mwcfeInfo {
            sourceLabel = "Wikimedia Foundation MWCFE \(snapshot.wikiID), snapshot \(snapshot.date)"
        } else {
            sourceLabel = "Local files"
        }
        log("kefoXML — DSwiki Add-on\nMode: \(mode.title)\nSource: \(sourceLabel)\nPreserved input order:\n")

        var stagedArchives: [URL] = []
        switch source {
        case .local(let archives):
            for (index, sourceURL) in archives.enumerated() {
                try cancellation.check()
                let staged = sourcesFolder.appendingPathComponent(String(format: "%02d-", index + 1) + sourceURL.lastPathComponent)
                onStatus("Staging input \(index + 1) of \(archives.count)…", sourceURL.lastPathComponent)
                try KefoXMLEngine.copyFile(sourceURL, to: staged, cancellation: cancellation) { fraction in
                    let local = fraction ?? 0
                    onProgress((Double(index) + local) / Double(max(1, archives.count)) * 0.16)
                }
                try KefoXMLEngine.validateCompressed(staged, format: .bzip2, onOutput: log, cancellation: cancellation)
                stagedArchives.append(staged)
                log(String(format: "%02d. %@\n", index + 1, sourceURL.path))
            }
        case .mwcfe(let snapshot, let files):
            for (index, file) in files.enumerated() {
                try cancellation.check()
                let sourceURL = snapshot.directoryURL.appendingPathComponent(file.fileName)
                let archive = sourcesFolder.appendingPathComponent(String(format: "%02d-", index + 1) + file.fileName)
                onStatus("Copying MWCFE file \(index + 1) of \(files.count)…", file.fileName)
                try KefoXMLEngine.copyFile(sourceURL, to: archive, cancellation: cancellation) { fraction in
                    onProgress(0.16 + ((Double(index) + (fraction ?? 0)) / Double(max(1, files.count))) * 0.42)
                }
                _ = try WikimediaCatalog.verifySHA256(of: archive, expected: file.sha256, cancellation: cancellation)
                onStatus("Checking BZip2 stream \(index + 1) of \(files.count)…", file.fileName)
                try KefoXMLEngine.validateCompressed(archive, format: .bzip2, onOutput: log, cancellation: cancellation)
                stagedArchives.append(archive)
                log(String(format: "%02d. SHA-256 verified %@\n", index + 1, file.fileName))
            }
        }
        onProgress(0.58)
        log("\n")

        guard let bundledIndexer = Bundle.main.resourceURL?
            .appendingPathComponent("Add-ons", isDirectory: true)
            .appendingPathComponent("DSwiki", isDirectory: true)
            .appendingPathComponent("dwiki-indexer-port"),
              manager.isExecutableFile(atPath: bundledIndexer.path) else {
            throw KefoXMLError.message("The bundled DSwiki indexer is missing. Build the app using build.sh.")
        }
        let indexerURL = binFolder.appendingPathComponent("dwiki-indexer-port")
        try cancellation.check()
        try manager.copyItem(at: bundledIndexer, to: indexerURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexerURL.path)

        let mergedURL = rawFolder.appendingPathComponent("\(languageCode)-merged.xml")
        let mergedPageCount: Int?
        switch mode {
        case .completeDumps:
            onStatus("Merging individual dumps…", "Keeping page order and the first dump's site information.")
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
            if mwcfeInfo != nil {
                onStatus("Merging fragmented MWCFE files…", "Combining page ranges from their XML documents in file order.")
                onProgress(nil)
                mergedPageCount = try MediaWikiXMLMerger.mergeCompleteBzip2Dumps(
                    stagedArchives,
                    workingDirectory: workingDirectory,
                    to: mergedURL,
                    cancellation: cancellation,
                    onProgress: { onStatus($0, "Page-range files follow the order shown in the library.") },
                    onOutput: log
                )
            } else {
                onStatus("Joining XML fragments…", "Rebuilding one document in file order.")
                onProgress(nil)
                try MediaWikiXMLMerger.concatenateXMLFragments(
                    stagedArchives,
                    workingDirectory: workingDirectory,
                    to: mergedURL,
                    cancellation: cancellation,
                    onProgress: { onStatus($0, "Fragment order follows the list.") },
                    onOutput: log
                )
                mergedPageCount = nil
            }
        }
        try cancellation.check()
        log("Validated merged XML: raw/\(mergedURL.lastPathComponent) (\(KefoXMLEngine.byteString(KefoXMLEngine.fileSize(mergedURL))))\n")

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
            guard KefoXMLEngine.fileSize(outputFolder.appendingPathComponent(name)) > 0 else {
                throw KefoXMLError.message("Missing or empty indexer output: output/dswiki/\(name)")
            }
        }
        let databaseFiles = try manager.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.hasPrefix("articles.db") && KefoXMLEngine.fileSize($0) > 0 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !databaseFiles.isEmpty else {
            throw KefoXMLError.message("The indexer did not create any non-empty articles.db* files.")
        }
        for (index, database) in databaseFiles.enumerated() {
            try cancellation.check()
            onStatus("Checking \(database.lastPathComponent)…", "Verifying BZip2 stream and CRC.")
            onProgress(0.86 + Double(index) / Double(max(1, databaseFiles.count)) * 0.12)
            log("Checking \(database.lastPathComponent)… ")
            try KefoXMLEngine.validateCompressed(database, format: .bzip2, onOutput: log, cancellation: cancellation)
            log("PASS\n")
        }

        try cancellation.check()
        let ifoData = try Data(contentsOf: outputFolder.appendingPathComponent("articles.ifo"))
        let reportedLanguage = String(bytes: ifoData.prefix(2), encoding: .ascii)?.lowercased()
        guard ifoData.count >= 6, reportedLanguage == languageCode else {
            throw KefoXMLError.message("The generated articles.ifo language code does not match the DSwiki language prefix (expected \(languageCode)).")
        }
        let articleCount = UInt32(ifoData[2]) | (UInt32(ifoData[3]) << 8) | (UInt32(ifoData[4]) << 16) | (UInt32(ifoData[5]) << 24)
        guard articleCount > 0 else { throw KefoXMLError.message("The generated .ifo header reports zero indexed articles.") }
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
                .reduce(Int64(0)) { $0 + KefoXMLEngine.fileSize($1) }
            onStatus("Indexing merged XML…", "Current indexed output: \(KefoXMLEngine.byteString(total))")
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
