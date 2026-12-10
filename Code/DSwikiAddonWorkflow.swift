import Foundation

struct DSwikiAddonResult {
    let folderURL: URL
    let articleCount: UInt32
    let mergedPageCount: Int?
    let databaseFileCount: Int
}

enum DSwikiResumePhase: String, CaseIterable, Identifiable, Codable {
    case staging
    case merging
    case indexing
    case validating
    case complete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .staging: return "Copy and validate inputs"
        case .merging: return "Merge XML"
        case .indexing: return "Run DSwiki indexer"
        case .validating: return "Validate indexed output"
        case .complete: return "Complete"
        }
    }
}

struct DSwikiResumePlan {
    let folderURL: URL
    var phase: DSwikiResumePhase
    let mode: DSwikiMergeMode
    let languageCode: String
    let usesMWCFEPageRanges: Bool
    let partialIndexFiles: [String]
    let expectedInputCount: Int
    let mergedXMLPreviouslyValidated: Bool

    var confirmationMessage: String {
        switch phase {
        case .staging:
            return "The incomplete build folder will be removed and recreated from the selected inputs."
        case .merging:
            return "The merge will restart from staged archives. Any partial merged XML and partial index files will be replaced."
        case .indexing:
            return partialIndexFiles.isEmpty
                ? "The validated merged XML will be indexed."
                : "The partial index output will be deleted before the indexer runs: \(partialIndexFiles.joined(separator: ", "))."
        case .validating:
            return "Existing index files will be checked; the indexer will not run again."
        case .complete:
            return "This build is already complete."
        }
    }
}

private struct DSwikiProgressRecord: Codable {
    var phase: DSwikiResumePhase
    var mode: DSwikiMergeMode
    var languageCode: String
    var usesMWCFEPageRanges: Bool
    var expectedInputCount: Int
}

enum DSwikiMergeMode: String, CaseIterable, Identifiable, Codable {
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
    static func inspectResume(
        at buildRoot: URL,
        cancellation: OperationCancellation? = nil,
        onStatus: @escaping (String, String) -> Void = { _, _ in }
    ) throws -> DSwikiResumePlan {
        try cancellation?.check()
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: buildRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw KefoXMLError.message("Choose an existing DSwiki build folder.")
        }
        let recordURL = buildRoot.appendingPathComponent("dswiki-resume.json")
        let record = (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(DSwikiProgressRecord.self, from: $0) }
        let prefix = "dswiki-"
        let suffix = "-merged-build"
        let folderLanguage = buildRoot.lastPathComponent.hasPrefix(prefix) && buildRoot.lastPathComponent.hasSuffix(suffix)
            ? String(buildRoot.lastPathComponent.dropFirst(prefix.count).dropLast(suffix.count)) : ""
        let languageCode = record?.languageCode ?? folderLanguage
        guard languageCode.count == 2 else { throw KefoXMLError.message("The selected folder is not a recognized DSwiki build.") }
        let rawFolder = buildRoot.appendingPathComponent("raw", isDirectory: true)
        let sourcesFolder = rawFolder.appendingPathComponent("sources", isDirectory: true)
        let staged = (try? manager.contentsOfDirectory(at: sourcesFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let stagedArchives = staged.filter { $0.lastPathComponent.lowercased().hasSuffix(".xml.bz2") && KefoXMLEngine.fileSize($0) > 0 }
        let mergedXML = rawFolder.appendingPathComponent("\(languageCode)-merged.xml")
        let outputFolder = buildRoot.appendingPathComponent("output/dswiki", isDirectory: true)
        let logURL = outputFolder.appendingPathComponent("automation.log")
        let logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let legacyMergeWasValidated = record == nil
            && logText.contains("Validated merged XML:")
            && logText.contains("Running bundled DSwiki indexer")
        let legacyIndexerFinished = record == nil && logText.contains("Indexer completed successfully.")
        let expectedInputCount = record?.expectedInputCount ?? 0
        let mergedFileExists = KefoXMLEngine.fileSize(mergedXML) > 0
        let checkpointProvesMerge = record.map { [.indexing, .validating, .complete].contains($0.phase) } ?? false
        let mergedIsValid: Bool
        let mergedXMLPreviouslyValidated: Bool
        if mergedFileExists && (checkpointProvesMerge || legacyMergeWasValidated) {
            mergedIsValid = true
            mergedXMLPreviouslyValidated = true
        } else if mergedFileExists {
            onStatus("Validating merged XML…", "Reading \(KefoXMLEngine.byteString(KefoXMLEngine.fileSize(mergedXML))); large dumps can take a while.")
            do {
                try KefoXMLEngine.validateXMLFile(mergedXML, cancellation: cancellation)
                mergedIsValid = true
                mergedXMLPreviouslyValidated = true
            }
            catch {
                if cancellation?.isCancelled == true { throw KefoXMLError.cancelled }
                mergedIsValid = false
                mergedXMLPreviouslyValidated = false
            }
        } else {
            mergedIsValid = false
            mergedXMLPreviouslyValidated = false
        }
        let outputFiles = (try? manager.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: nil)) ?? []
        let partialIndexFiles = outputFiles.map(\.lastPathComponent).filter { $0.hasPrefix("articles.") }.sorted()
        if record?.phase == .complete, mergedIsValid, !partialIndexFiles.isEmpty {
            throw KefoXMLError.message("This DSwiki build is already marked complete. Choose its output folder to review the files instead of resuming it.")
        }
        let requiredIndexFilesAreReady = ["articles.ifo", "articles.idx", "articles.ao1", "articles.ao2"].allSatisfy {
            KefoXMLEngine.fileSize(outputFolder.appendingPathComponent($0)) > 0
        }
        let hasDatabaseOutput = outputFiles.contains { $0.lastPathComponent.hasPrefix("articles.db") && KefoXMLEngine.fileSize($0) > 0 }
        let outputIsReady = requiredIndexFilesAreReady && hasDatabaseOutput
        let stagedInputsAreComplete: Bool
        if mergedIsValid {
            stagedInputsAreComplete = false
        } else if record != nil, expectedInputCount > 0, stagedArchives.count == expectedInputCount {
            var allValid = true
            for (index, archive) in stagedArchives.enumerated() {
                try cancellation?.check()
                onStatus("Checking staged archive \(index + 1) of \(stagedArchives.count)…", archive.lastPathComponent)
                do {
                    try KefoXMLEngine.validateCompressed(archive, format: .bzip2, onOutput: { _ in }, cancellation: cancellation)
                } catch {
                    if cancellation?.isCancelled == true { throw KefoXMLError.cancelled }
                    allValid = false
                    break
                }
            }
            stagedInputsAreComplete = allValid
        } else {
            // Older builds without a journal cannot prove that staging had finished.
            stagedInputsAreComplete = false
        }
        let phase: DSwikiResumePhase
        if mergedIsValid {
            phase = (record?.phase == .validating || legacyIndexerFinished) && outputIsReady ? .validating : .indexing
        } else if stagedInputsAreComplete {
            phase = .merging
        } else {
            phase = .staging
        }
        return DSwikiResumePlan(
            folderURL: buildRoot,
            phase: phase,
            mode: record?.mode ?? (logText.contains("Mode: Fragmented") ? .orderedFragments : .completeDumps),
            languageCode: languageCode,
            usesMWCFEPageRanges: record?.usesMWCFEPageRanges ?? logText.contains("Source: Wikimedia Foundation MWCFE"),
            partialIndexFiles: partialIndexFiles,
            expectedInputCount: expectedInputCount,
            mergedXMLPreviouslyValidated: mergedXMLPreviouslyValidated
        )
    }

    private static func writeCheckpoint(_ phase: DSwikiResumePhase, mode: DSwikiMergeMode, languageCode: String, usesMWCFEPageRanges: Bool, expectedInputCount: Int, to buildRoot: URL) throws {
        let record = DSwikiProgressRecord(phase: phase, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: usesMWCFEPageRanges, expectedInputCount: expectedInputCount)
        try JSONEncoder().encode(record).write(to: buildRoot.appendingPathComponent("dswiki-resume.json"), options: .atomic)
    }

    static func run(
        source: DSwikiInputSource,
        mode: DSwikiMergeMode,
        outputParentURL: URL,
        resumePlan: DSwikiResumePlan? = nil,
        cancellation: OperationCancellation,
        onLog: @escaping (String) -> Void,
        onStatus: @escaping (String, String) -> Void,
        onProgress: @escaping (Double?) -> Void
    ) throws -> DSwikiAddonResult {
        try cancellation.check()
        if let resumePlan {
            return try resumeExisting(resumePlan, source: source, cancellation: cancellation, onLog: onLog, onStatus: onStatus, onProgress: onProgress)
        }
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
        try writeCheckpoint(.staging, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: mwcfeInfo != nil, expectedInputCount: inputCount, to: buildRoot)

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
        try writeCheckpoint(.merging, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: mwcfeInfo != nil, expectedInputCount: inputCount, to: buildRoot)

        guard let addonResources = Bundle.main.resourceURL?
            .appendingPathComponent("Add-ons", isDirectory: true)
            .appendingPathComponent("DSwiki", isDirectory: true) else {
            throw KefoXMLError.message("The bundled DSwiki indexer resources are missing. Build the app using build.sh.")
        }
        let bundledIndexer = addonResources.appendingPathComponent("dwiki-indexer-port")
        let bundledIndexerCore = addonResources.appendingPathComponent("indexer")
        guard manager.isExecutableFile(atPath: bundledIndexer.path),
              manager.isExecutableFile(atPath: bundledIndexerCore.path) else {
            throw KefoXMLError.message("The bundled DSwiki launcher or indexer core is missing. Build the app using build.sh.")
        }
        let indexerURL = binFolder.appendingPathComponent("dwiki-indexer-port")
        let indexerCoreURL = binFolder.appendingPathComponent("indexer")
        try cancellation.check()
        try manager.copyItem(at: bundledIndexer, to: indexerURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexerURL.path)
        try manager.copyItem(at: bundledIndexerCore, to: indexerCoreURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: indexerCoreURL.path)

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
        try writeCheckpoint(.indexing, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: mwcfeInfo != nil, expectedInputCount: inputCount, to: buildRoot)

        onStatus("Indexing merged XML…", "This may take a while; generated database sizes are monitored.")
        onProgress(nil)
        log("\nRunning bundled DSwiki indexer…\n")
        let indexerTimer = makeOutputMonitor(folder: outputFolder, onStatus: onStatus)
        defer { indexerTimer.cancel() }
        try runIndexer(indexerURL, input: mergedURL, workingDirectory: outputFolder, cancellation: cancellation, onOutput: log)
        try cancellation.check()
        indexerTimer.cancel()
        log("\nIndexer completed successfully.\n")
        try writeCheckpoint(.validating, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: mwcfeInfo != nil, expectedInputCount: inputCount, to: buildRoot)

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
        try writeCheckpoint(.complete, mode: mode, languageCode: languageCode, usesMWCFEPageRanges: mwcfeInfo != nil, expectedInputCount: inputCount, to: buildRoot)
        onProgress(1)
        log("\nVerified \(articleCount) indexed articles; \(databaseFiles.count) database file(s) passed CRC checks.\n")
        return DSwikiAddonResult(folderURL: buildRoot, articleCount: articleCount, mergedPageCount: mergedPageCount, databaseFileCount: databaseFiles.count)
    }

    private static func resumeExisting(
        _ plan: DSwikiResumePlan,
        source: DSwikiInputSource,
        cancellation: OperationCancellation,
        onLog: @escaping (String) -> Void,
        onStatus: @escaping (String, String) -> Void,
        onProgress: @escaping (Double?) -> Void
    ) throws -> DSwikiAddonResult {
        try cancellation.check()
        let manager = FileManager.default
        let buildRoot = plan.folderURL
        if plan.phase == .staging {
            let inputsAreReady: Bool
            switch source {
            case .local(let archives):
                inputsAreReady = !archives.isEmpty
                    && (plan.expectedInputCount == 0 || archives.count == plan.expectedInputCount)
                    && (plan.mode != .orderedFragments || archives.count >= 2)
                    && archives.allSatisfy { $0.lastPathComponent.lowercased().hasSuffix(".xml.bz2") }
                    && Set(archives.map { languageCode(from: $0) }) == [plan.languageCode]
                guard inputsAreReady else {
                    throw KefoXMLError.message("Re-select the original local inputs for this staging phase, with the same file count and language code.")
                }
                for archive in archives {
                    try cancellation.check()
                    let values = try archive.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                        throw KefoXMLError.message("The selected input is missing or empty: \(archive.path)")
                    }
                    try KefoXMLEngine.validateCompressed(archive, format: .bzip2, onOutput: { _ in }, cancellation: cancellation)
                }
            case .mwcfe(let snapshot, let files):
                inputsAreReady = !files.isEmpty
                    && (plan.expectedInputCount == 0 || files.count == plan.expectedInputCount)
                    && (plan.mode != .orderedFragments || files.count >= 2)
                    && WikimediaCatalog.dswikiLanguageCode(forWikiID: snapshot.wikiID) == plan.languageCode
                    && files.allSatisfy { snapshot.files.contains($0) }
                guard inputsAreReady else {
                    throw KefoXMLError.message("Re-select the original MWCFE snapshot files for this staging phase, with the same file count and language code.")
                }
                for file in files {
                    try cancellation.check()
                    let archive = snapshot.directoryURL.appendingPathComponent(file.fileName)
                    guard KefoXMLEngine.fileSize(archive) > 0 else { throw KefoXMLError.message("The selected MWCFE file is missing: \(file.fileName)") }
                    _ = try WikimediaCatalog.verifySHA256(of: archive, expected: file.sha256, cancellation: cancellation)
                    try KefoXMLEngine.validateCompressed(archive, format: .bzip2, onOutput: { _ in }, cancellation: cancellation)
                }
            }
            try manager.removeItem(at: buildRoot)
            return try run(source: source, mode: plan.mode, outputParentURL: buildRoot.deletingLastPathComponent(), cancellation: cancellation, onLog: onLog, onStatus: onStatus, onProgress: onProgress)
        }

        let rawFolder = buildRoot.appendingPathComponent("raw", isDirectory: true)
        let sourcesFolder = rawFolder.appendingPathComponent("sources", isDirectory: true)
        let workingDirectory = rawFolder.appendingPathComponent(".merge-work", isDirectory: true)
        let binFolder = buildRoot.appendingPathComponent("bin", isDirectory: true)
        let outputFolder = buildRoot.appendingPathComponent("output/dswiki", isDirectory: true)
        let mergedURL = rawFolder.appendingPathComponent("\(plan.languageCode)-merged.xml")

        var stagedForMerge: [URL] = []
        if plan.phase == .merging {
            stagedForMerge = (try? manager.contentsOfDirectory(at: sourcesFolder, includingPropertiesForKeys: [.fileSizeKey]))?
                .filter { $0.lastPathComponent.lowercased().hasSuffix(".xml.bz2") && KefoXMLEngine.fileSize($0) > 0 }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
            guard !stagedForMerge.isEmpty,
                  (plan.expectedInputCount == 0 || stagedForMerge.count == plan.expectedInputCount),
                  plan.mode != .orderedFragments || stagedForMerge.count >= 2 else {
                throw KefoXMLError.message("The staged input set is incomplete for the selected merge phase. Choose the input-staging phase instead.")
            }
            for archive in stagedForMerge {
                try cancellation.check()
                try KefoXMLEngine.validateCompressed(archive, format: .bzip2, onOutput: { _ in }, cancellation: cancellation)
            }
        } else {
            guard KefoXMLEngine.fileSize(mergedURL) > 0 else {
                throw KefoXMLError.message("The merged XML required for this phase is missing. Choose the merge phase instead.")
            }
            if !plan.mergedXMLPreviouslyValidated {
                onStatus("Validating merged XML…", "Reading \(KefoXMLEngine.byteString(KefoXMLEngine.fileSize(mergedURL))).")
                try KefoXMLEngine.validateXMLFile(mergedURL, cancellation: cancellation)
            }
        }
        let addonResources = Bundle.main.resourceURL?
            .appendingPathComponent("Add-ons", isDirectory: true)
            .appendingPathComponent("DSwiki", isDirectory: true)
        let bundledIndexerLauncher = addonResources?.appendingPathComponent("dwiki-indexer-port")
        let bundledIndexerCore = addonResources?.appendingPathComponent("indexer")
        if plan.phase != .validating {
            guard let bundledIndexerLauncher, let bundledIndexerCore,
                  manager.isExecutableFile(atPath: bundledIndexerLauncher.path),
                  manager.isExecutableFile(atPath: bundledIndexerCore.path) else {
                throw KefoXMLError.message("The bundled DSwiki launcher or indexer core is missing. Build the app using build.sh.")
            }
        }

        try manager.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: workingDirectory) }
        try manager.createDirectory(at: binFolder, withIntermediateDirectories: true)
        try manager.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        let logger = try AddonWorkflowLogger(url: outputFolder.appendingPathComponent("automation.log"))
        func log(_ text: String) { logger.write(text); onLog(text) }
        log("\nkefoXML — DSwiki manual handoff\nResume phase: \(plan.phase.title)\n")

        var mergedPageCount: Int?
        if plan.phase == .merging {
            let staged = stagedForMerge
            for archive in staged { onStatus("Validated staged archive", archive.lastPathComponent) }
            if manager.fileExists(atPath: mergedURL.path) { try manager.removeItem(at: mergedURL) }
            switch plan.mode {
            case .completeDumps:
                mergedPageCount = try MediaWikiXMLMerger.mergeCompleteBzip2Dumps(staged, workingDirectory: workingDirectory, to: mergedURL, cancellation: cancellation, onProgress: { onStatus($0, "Resuming from staged archives.") }, onOutput: log)
            case .orderedFragments where plan.usesMWCFEPageRanges:
                mergedPageCount = try MediaWikiXMLMerger.mergeCompleteBzip2Dumps(staged, workingDirectory: workingDirectory, to: mergedURL, cancellation: cancellation, onProgress: { onStatus($0, "Merging MWCFE page ranges in saved file order.") }, onOutput: log)
            case .orderedFragments:
                try MediaWikiXMLMerger.concatenateXMLFragments(staged, workingDirectory: workingDirectory, to: mergedURL, cancellation: cancellation, onProgress: { onStatus($0, "Joining local XML fragments in saved file order.") }, onOutput: log)
                mergedPageCount = nil
            }
            try writeCheckpoint(.indexing, mode: plan.mode, languageCode: plan.languageCode, usesMWCFEPageRanges: plan.usesMWCFEPageRanges, expectedInputCount: plan.expectedInputCount, to: buildRoot)
        }

        let indexerURL = binFolder.appendingPathComponent("dwiki-indexer-port")
        let indexerCoreURL = binFolder.appendingPathComponent("indexer")
        if plan.phase != .validating {
            guard let bundledIndexerLauncher, let bundledIndexerCore else {
                throw KefoXMLError.message("The bundled DSwiki launcher or indexer core is missing. Build the app using build.sh.")
            }
            for (source, destination) in [(bundledIndexerCore, indexerCoreURL), (bundledIndexerLauncher, indexerURL)] {
                if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                try manager.copyItem(at: source, to: destination)
                try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            }
        }

        if plan.phase != .validating {
            for file in try manager.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: nil) where file.lastPathComponent.hasPrefix("articles.") {
                try cancellation.check()
                try manager.removeItem(at: file)
            }
            try writeCheckpoint(.indexing, mode: plan.mode, languageCode: plan.languageCode, usesMWCFEPageRanges: plan.usesMWCFEPageRanges, expectedInputCount: plan.expectedInputCount, to: buildRoot)
            onStatus("Indexing merged XML…", "The previous partial index output was cleared after confirmation.")
            let timer = makeOutputMonitor(folder: outputFolder, onStatus: onStatus)
            defer { timer.cancel() }
            try runIndexer(indexerURL, input: mergedURL, workingDirectory: outputFolder, cancellation: cancellation, onOutput: log)
            try cancellation.check()
            timer.cancel()
            try writeCheckpoint(.validating, mode: plan.mode, languageCode: plan.languageCode, usesMWCFEPageRanges: plan.usesMWCFEPageRanges, expectedInputCount: plan.expectedInputCount, to: buildRoot)
        }

        for name in ["articles.ifo", "articles.idx", "articles.ao1", "articles.ao2"] {
            try cancellation.check()
            guard KefoXMLEngine.fileSize(outputFolder.appendingPathComponent(name)) > 0 else {
                throw KefoXMLError.message("Missing or empty indexer output: output/dswiki/\(name)")
            }
        }
        let databaseFiles = try manager.contentsOfDirectory(at: outputFolder, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.hasPrefix("articles.db") && KefoXMLEngine.fileSize($0) > 0 }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !databaseFiles.isEmpty else { throw KefoXMLError.message("The indexer did not create any non-empty articles.db* files.") }
        for (index, database) in databaseFiles.enumerated() {
            try cancellation.check()
            onStatus("Checking \(database.lastPathComponent)…", "Verifying BZip2 stream and CRC.")
            onProgress(0.86 + Double(index) / Double(max(1, databaseFiles.count)) * 0.12)
            try KefoXMLEngine.validateCompressed(database, format: .bzip2, onOutput: log, cancellation: cancellation)
        }
        let ifoData = try Data(contentsOf: outputFolder.appendingPathComponent("articles.ifo"))
        let reportedLanguage = String(bytes: ifoData.prefix(2), encoding: .ascii)?.lowercased()
        guard ifoData.count >= 6, reportedLanguage == plan.languageCode else {
            throw KefoXMLError.message("The generated articles.ifo language code does not match the expected prefix (\(plan.languageCode)).")
        }
        let articleCount = UInt32(ifoData[2]) | (UInt32(ifoData[3]) << 8) | (UInt32(ifoData[4]) << 16) | (UInt32(ifoData[5]) << 24)
        guard articleCount > 0 else { throw KefoXMLError.message("The generated .ifo header reports zero indexed articles.") }
        try writeCheckpoint(.complete, mode: plan.mode, languageCode: plan.languageCode, usesMWCFEPageRanges: plan.usesMWCFEPageRanges, expectedInputCount: plan.expectedInputCount, to: buildRoot)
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

    private static func runIndexer(
        _ launcher: URL,
        input: URL,
        workingDirectory: URL,
        cancellation: OperationCancellation,
        onOutput: @escaping (String) -> Void
    ) throws {
        let filter = DSwikiIndexerOutputFilter(onOutput: onOutput)
        defer { filter.finish() }
        try ProcessRunner.run(
            executableURL: launcher,
            arguments: [input.path],
            workingDirectory: workingDirectory,
            cancellation: cancellation,
            onOutput: { filter.consume($0) }
        )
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


private final class DSwikiIndexerOutputFilter {
    private let lock = NSLock()
    private let onOutput: (String) -> Void
    private var pending = ""
    private var printedDeciles = Set<Int>()
    private static let progressPattern = try! NSRegularExpression(
        pattern: #"^\s*Processed:\s*\d+\s+articles\s+\((\d+)%\)\s*$"#
    )

    init(onOutput: @escaping (String) -> Void) {
        self.onOutput = onOutput
    }

    func consume(_ chunk: String) {
        lock.lock()
        pending.append(chunk)
        var lines: [(String, String)] = []
        var lineStart = pending.startIndex
        var cursor = lineStart
        while cursor < pending.endIndex {
            let character = pending[cursor]
            guard character == "\n" || character == "\r" else {
                cursor = pending.index(after: cursor)
                continue
            }
            var delimiter = String(character)
            var next = pending.index(after: cursor)
            if character == "\r", next < pending.endIndex, pending[next] == "\n" {
                delimiter = "\r\n"
                next = pending.index(after: next)
            }
            lines.append((String(pending[lineStart..<cursor]), delimiter))
            lineStart = next
            cursor = next
        }
        pending = String(pending[lineStart...])
        lock.unlock()

        for (line, delimiter) in lines { emit(line, delimiter: delimiter) }
    }

    func finish() {
        lock.lock()
        let trailing = pending
        pending = ""
        lock.unlock()
        if !trailing.isEmpty { emit(trailing, delimiter: "") }
    }

    private func emit(_ line: String, delimiter: String) {
        let range = NSRange(line.startIndex..., in: line)
        if let match = Self.progressPattern.firstMatch(in: line, range: range),
           let percentageRange = Range(match.range(at: 1), in: line),
           let percentage = Int(line[percentageRange]) {
            guard percentage > 0, percentage <= 100, percentage.isMultiple(of: 10) else { return }
            lock.lock()
            let isNewDecile = printedDeciles.insert(percentage).inserted
            lock.unlock()
            if isNewDecile { onOutput(line + "\n") }
            return
        }
        onOutput(line + delimiter)
    }
}
