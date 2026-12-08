import CryptoKit
import Foundation

struct WikimediaDumpFile: Identifiable, Hashable {
    let relativePath: String
    let sha256: String
    var fileName: String { URL(fileURLWithPath: relativePath).lastPathComponent }
    var id: String { fileName }
}

struct WikimediaDumpSnapshot: Identifiable {
    let wikiID: String
    let date: String
    let directoryURL: URL
    let manifestURL: URL
    let manifestText: String
    let files: [WikimediaDumpFile]
    var id: String { "\(wikiID)-\(date)" }
}

struct CountryChoice: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }
}

enum WikimediaCatalogError: LocalizedError {
    case message(String)
    case httpStatus(Int, URL)
    case malformedManifest(String)
    case checksumMismatch(String, String, String)

    var errorDescription: String? {
        switch self {
        case .message(let value): return value
        case .httpStatus(let status, let url): return "Wikimedia Foundation returned HTTP \(status) for \(url.absoluteString)."
        case .malformedManifest(let reason): return "The MWCFE SHA256SUMS manifest could not be trusted: \(reason)"
        case .checksumMismatch(let name, let expected, let actual):
            return "SHA-256 verification failed for \(name). Expected \(expected), received \(actual). The downloaded file was removed."
        }
    }
}

enum WikimediaCatalog {
    static let baseURL = URL(string: "https://dumps.wikimedia.org/other/mediawiki_content_current/")!

    static var libraryRootURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("XML Converter/MWCFE", isDirectory: true)
    }

    static func storedSnapshots(root: URL = libraryRootURL) throws -> [WikimediaDumpSnapshot] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let manager = FileManager.default
        let wikiFolders = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        var snapshots: [WikimediaDumpSnapshot] = []
        for wikiFolder in wikiFolders where isSafeWikiID(wikiFolder.lastPathComponent) {
            let dateFolders = try manager.contentsOfDirectory(at: wikiFolder, includingPropertiesForKeys: [.isDirectoryKey])
            for dateFolder in dateFolders {
                let date = dateFolder.lastPathComponent
                guard date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { continue }
                let wikiID = wikiFolder.lastPathComponent
                let namedManifest = dateFolder.appendingPathComponent("SHA256SUMS-\(wikiID)-\(date).txt")
                let manifestURL = manager.fileExists(atPath: namedManifest.path) ? namedManifest : dateFolder.appendingPathComponent("SHA256SUMS")
                guard let data = try? Data(contentsOf: manifestURL), let text = String(data: data, encoding: .utf8),
                      let listedFiles = try? parseManifest(text) else { continue }
                let downloadedFiles = listedFiles.filter { entry in
                    let url = dateFolder.appendingPathComponent(entry.fileName)
                    return manager.fileExists(atPath: url.path) && XMLConverterEngine.fileSize(url) > 0
                }
                guard !downloadedFiles.isEmpty else { continue }
                snapshots.append(WikimediaDumpSnapshot(
                    wikiID: wikiID,
                    date: date,
                    directoryURL: dateFolder,
                    manifestURL: manifestURL,
                    manifestText: text,
                    files: downloadedFiles
                ))
            }
        }
        return snapshots.sorted {
            $0.wikiID == $1.wikiID ? $0.date > $1.date : $0.wikiID.localizedStandardCompare($1.wikiID) == .orderedAscending
        }
    }

    static func downloadToLibrary(
        _ snapshot: WikimediaDumpSnapshot,
        files: [WikimediaDumpFile],
        cancellation: OperationCancellation,
        onStatus: @escaping (String) -> Void,
        onProgress: @escaping (Double?) -> Void
    ) throws -> [URL] {
        guard !files.isEmpty, Set(files.map(\.fileName)).count == files.count,
              files.allSatisfy({ snapshot.files.contains($0) }) else {
            throw WikimediaCatalogError.malformedManifest("the selected library download does not match the snapshot manifest")
        }
        let folder = libraryRootURL
            .appendingPathComponent(snapshot.wikiID, isDirectory: true)
            .appendingPathComponent(snapshot.date, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [URL] = []
        for (index, file) in files.enumerated() {
            try cancellation.check()
            let local = folder.appendingPathComponent(file.fileName)
            if FileManager.default.fileExists(atPath: local.path) {
                _ = try verifySHA256(of: local, expected: file.sha256, cancellation: cancellation)
                saved.append(local)
                onProgress(Double(index + 1) / Double(files.count))
                continue
            }
            let oneFileSnapshot = WikimediaDumpSnapshot(
                wikiID: snapshot.wikiID,
                date: snapshot.date,
                directoryURL: snapshot.directoryURL,
                manifestURL: snapshot.manifestURL,
                manifestText: snapshot.manifestText,
                files: [file]
            )
            let downloaded = try downloadAndVerify(
                oneFileSnapshot,
                to: folder,
                numberWithOrder: false,
                cancellation: cancellation,
                onStatus: onStatus,
                onProgress: { fraction in
                    let bounded = min(1, max(0, fraction ?? 0))
                    onProgress((Double(index) + bounded) / Double(files.count))
                }
            )
            saved.append(contentsOf: downloaded)
        }
        return saved
    }

    static func deleteLibraryFiles(from snapshot: WikimediaDumpSnapshot, fileNames: Set<String>) throws {
        guard !fileNames.isEmpty, fileNames.allSatisfy({ name in snapshot.files.contains(where: { $0.fileName == name }) }) else {
            throw WikimediaCatalogError.message("Select downloaded files from this MWCFE library snapshot to delete.")
        }
        for name in fileNames {
            let file = snapshot.directoryURL.appendingPathComponent(name).standardizedFileURL
            let parent = file.deletingLastPathComponent().standardizedFileURL
            guard parent == snapshot.directoryURL.standardizedFileURL,
                  name.range(of: #"^[A-Za-z0-9._-]+\.xml\.bz2$"#, options: .regularExpression) != nil else {
                throw WikimediaCatalogError.message("The selected library path is not safe to remove.")
            }
            try FileManager.default.removeItem(at: file)
        }
        let manifestCandidates = [
            snapshot.directoryURL.appendingPathComponent("SHA256SUMS-\(snapshot.wikiID)-\(snapshot.date).txt"),
            snapshot.directoryURL.appendingPathComponent("SHA256SUMS")
        ]
        if (try? FileManager.default.contentsOfDirectory(atPath: snapshot.directoryURL.path).filter { $0.lowercased().hasSuffix(".xml.bz2") }.isEmpty) == true {
            for manifest in manifestCandidates where FileManager.default.fileExists(atPath: manifest.path) {
                try? FileManager.default.removeItem(at: manifest)
            }
            try? FileManager.default.removeItem(at: snapshot.directoryURL)
        }
    }

    static func dswikiLanguageCode(forWikiID wikiID: String) -> String? {
        let normalized = wikiID.lowercased()
        guard isSafeWikiID(normalized), normalized.hasSuffix("wiki") else { return nil }
        let code = String(normalized.dropLast(4))
        guard code.count == 2, code.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        return code
    }

    static var countries: [CountryChoice] {
        let locale = Locale.current
        return Locale.Region.isoRegions.compactMap { region in
            let code = region.identifier
            guard let name = locale.localizedString(forRegionCode: code) else { return nil }
            return CountryChoice(code: code, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func languageSuggestions(for countryCode: String) -> [String] {
        guard let codes = countryLanguageHints[countryCode.uppercased()] else { return [] }
        return codes.split(separator: ",").map(String.init)
    }

    static func searchCountry(_ countryCode: String, cancellation: OperationCancellation) throws -> [String] {
        try cancellation.check()
        let languages = languageSuggestions(for: countryCode)
        guard !languages.isEmpty else { return [] }
        let available = try listWikiIDs(cancellation: cancellation)
        return languages.map { "\($0)wiki" }.filter { available.contains($0) }
    }

    static func latestReadySnapshot(wikiID: String, cancellation: OperationCancellation) throws -> WikimediaDumpSnapshot {
        guard isSafeWikiID(wikiID) else {
            throw WikimediaCatalogError.message("Enter a valid wiki ID such as frwiki or enwiki.")
        }
        let wikiURL = baseURL.appendingPathComponent(wikiID, isDirectory: true)
        let (wikiData, wikiResponse) = try get(wikiURL, cancellation: cancellation)
        guard wikiResponse.statusCode == 200 else { throw WikimediaCatalogError.httpStatus(wikiResponse.statusCode, wikiURL) }
        let dates = directoryNames(in: String(decoding: wikiData, as: UTF8.self))
            .filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }
            .sorted(by: >)
        guard !dates.isEmpty else {
            throw WikimediaCatalogError.message("No dated current snapshots were listed for \(wikiID).")
        }

        for date in dates {
            try cancellation.check()
            let directory = baseURL.appendingPathComponent("\(wikiID)/\(date)/xml/bzip2/", isDirectory: true)
            let manifestURL = directory.appendingPathComponent("SHA256SUMS")
            let (manifestData, response) = try get(manifestURL, cancellation: cancellation)
            guard response.statusCode == 200 else { continue }
            let text = String(decoding: manifestData, as: UTF8.self)
            let files = try parseManifest(text)
            guard !files.isEmpty else { continue }
            return WikimediaDumpSnapshot(
                wikiID: wikiID,
                date: date,
                directoryURL: directory,
                manifestURL: manifestURL,
                manifestText: text,
                files: files
            )
        }
        throw WikimediaCatalogError.message("No complete snapshot with a readable SHA256SUMS manifest is currently available for \(wikiID). Try again later.")
    }

    static func downloadAndVerify(
        _ snapshot: WikimediaDumpSnapshot,
        to folder: URL,
        numberWithOrder: Bool = true,
        cancellation: OperationCancellation,
        onStatus: @escaping (String) -> Void,
        onProgress: @escaping (Double?) -> Void
    ) throws -> [URL] {
        try cancellation.check()
        guard !snapshot.files.isEmpty else {
            throw WikimediaCatalogError.malformedManifest("it contains no XML archive entries")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifestCopy = folder.appendingPathComponent("SHA256SUMS-\(snapshot.wikiID)-\(snapshot.date).txt")
        try Data(snapshot.manifestText.utf8).write(to: manifestCopy, options: .atomic)

        var downloaded: [URL] = []
        for (index, entry) in snapshot.files.enumerated() {
            try cancellation.check()
            let numberedName = String(format: "%02d-", index + 1) + entry.fileName
            let destinationName = numberWithOrder ? numberedName : entry.fileName
            let destination = folder.appendingPathComponent(destinationName)
            let partial = folder.appendingPathComponent(".\(destinationName).partial-\(UUID().uuidString)")
            let fileURL = snapshot.directoryURL.appendingPathComponent(entry.relativePath)
            onStatus("Downloading \(index + 1) of \(snapshot.files.count): \(entry.fileName)")
            do {
                try downloadFile(from: fileURL, to: partial, cancellation: cancellation) { fraction in
                    guard let fraction else { onProgress(nil); return }
                    let bounded = min(1, max(0, fraction))
                    onProgress((Double(index) + bounded) / Double(snapshot.files.count))
                }
                try cancellation.check()
                onStatus("Checking SHA-256 \(index + 1) of \(snapshot.files.count): \(entry.fileName)")
                _ = try verifySHA256(of: partial, expected: entry.sha256, cancellation: cancellation) { fraction in
                    let bounded = min(1, max(0, fraction ?? 0))
                    onProgress((Double(index) + bounded) / Double(snapshot.files.count))
                }
                try cancellation.check()
                try FileManager.default.moveItem(at: partial, to: destination)
                downloaded.append(destination)
                onProgress(Double(index + 1) / Double(snapshot.files.count))
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }
        return downloaded
    }

    static func sha256(
        of file: URL,
        cancellation: OperationCancellation,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> String {
        try cancellation.check()
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let total = fileSize(file)
        var processed: Int64 = 0
        var hasher = SHA256()
        while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            try cancellation.check()
            hasher.update(data: chunk)
            processed += Int64(chunk.count)
            onProgress(total > 0 ? Double(processed) / Double(total) : nil)
        }
        try cancellation.check()
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func verifySHA256(
        of file: URL,
        expected: String,
        cancellation: OperationCancellation,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> String {
        let actual = try sha256(of: file, cancellation: cancellation, onProgress: onProgress)
        guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
            try? FileManager.default.removeItem(at: file)
            throw WikimediaCatalogError.checksumMismatch(file.lastPathComponent, expected, actual)
        }
        return actual
    }

    private static func listWikiIDs(cancellation: OperationCancellation) throws -> Set<String> {
        let (data, response) = try get(baseURL, cancellation: cancellation)
        guard response.statusCode == 200 else { throw WikimediaCatalogError.httpStatus(response.statusCode, baseURL) }
        return Set(directoryNames(in: String(decoding: data, as: UTF8.self)).filter(isSafeWikiID))
    }

    private static func directoryNames(in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)href\s*=\s*[\"']([^\"'#?]+/)[\"']"#) else { return [] }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let capture = Range(match.range(at: 1), in: html) else { return nil }
            let link = String(html[capture])
            guard link != "../", !link.hasPrefix("http"), !link.hasPrefix("/") else { return nil }
            let name = String(link.dropLast())
            guard !name.isEmpty, name != "./", name.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil else { return nil }
            return name
        }
    }

    static func parseManifest(_ text: String) throws -> [WikimediaDumpFile] {
        var result: [WikimediaDumpFile] = []
        for (lineNumber, line) in text.split(whereSeparator: \.isNewline).enumerated() {
            let pieces = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard pieces.count == 2 else {
                throw WikimediaCatalogError.malformedManifest("line \(lineNumber + 1) is not a checksum/path pair")
            }
            let digest = String(pieces[0]).lowercased()
            var relativePath = String(pieces[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if relativePath.hasPrefix("*") { relativePath.removeFirst() }
            while relativePath.hasPrefix("./") { relativePath.removeFirst(2) }
            guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit }) else {
                throw WikimediaCatalogError.malformedManifest("line \(lineNumber + 1) does not contain a SHA-256 hex digest")
            }
            guard !relativePath.isEmpty,
                  !relativePath.contains("/"),
                  !relativePath.contains("\\"),
                  relativePath != ".",
                  relativePath != "..",
                  relativePath.lowercased().hasSuffix(".xml.bz2") else {
                throw WikimediaCatalogError.malformedManifest("line \(lineNumber + 1) is not a safe .xml.bz2 filename")
            }
            result.append(WikimediaDumpFile(relativePath: relativePath, sha256: digest))
        }
        guard Set(result.map(\.fileName)).count == result.count else {
            throw WikimediaCatalogError.malformedManifest("it contains duplicate XML archive names")
        }
        return result.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    private static func get(_ url: URL, cancellation: OperationCancellation) throws -> (Data, HTTPURLResponse) {
        try cancellation.check()
        guard url.absoluteString.hasPrefix(baseURL.absoluteString) else {
            throw WikimediaCatalogError.message("The MWCFE request is outside the required Wikimedia Foundation content-export root.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 90
        request.setValue("XMLConverter/1.0", forHTTPHeaderField: "User-Agent")
        let box = HTTPDataBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.set(data: data, response: response as? HTTPURLResponse, error: error)
            semaphore.signal()
        }
        let handlerID = cancellation.registerCancelHandler { task.cancel() }
        task.resume()
        while semaphore.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation.isCancelled { task.cancel() }
        }
        cancellation.unregisterCancelHandler(handlerID)
        try cancellation.check()
        let result = box.get()
        if let error = result.error { throw error }
        guard let response = result.response, let data = result.data else {
            throw WikimediaCatalogError.message("Wikimedia Foundation returned an empty response for \(url.absoluteString).")
        }
        guard response.url?.absoluteString.hasPrefix(baseURL.absoluteString) == true else {
            throw WikimediaCatalogError.message("Wikimedia Foundation redirected outside the required MWCFE root.")
        }
        return (data, response)
    }

    private static func downloadFile(
        from source: URL,
        to destination: URL,
        cancellation: OperationCancellation,
        onProgress: @escaping (Double?) -> Void
    ) throws {
        try cancellation.check()
        guard source.absoluteString.hasPrefix(baseURL.absoluteString) else {
            throw WikimediaCatalogError.message("Archive URL is outside the required Wikimedia Foundation MWCFE root.")
        }
        var request = URLRequest(url: source)
        request.httpMethod = "GET"
        request.timeoutInterval = 3600
        request.setValue("XMLConverter/1.0", forHTTPHeaderField: "User-Agent")
        let delegate = FileDownloadDelegate(destination: destination, onProgress: onProgress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: queue)
        let task = session.downloadTask(with: request)
        let handlerID = cancellation.registerCancelHandler { task.cancel() }
        task.resume()
        while delegate.semaphore.wait(timeout: .now() + 0.25) == .timedOut {
            if cancellation.isCancelled { task.cancel() }
        }
        cancellation.unregisterCancelHandler(handlerID)
        session.invalidateAndCancel()
        try cancellation.check()
        if let error = delegate.completionError { throw error }
        guard FileManager.default.fileExists(atPath: destination.path) else {
            throw WikimediaCatalogError.message("The archive download did not produce a file: \(source.lastPathComponent)")
        }
    }

    private static func isSafeWikiID(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9-]+wiki$"#, options: .regularExpression) != nil
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static let countryLanguageHints: [String: String] = [
        "US":"en", "GB":"en", "IE":"en,ga", "CA":"en,fr", "AU":"en", "NZ":"en,mi", "FR":"fr", "DE":"de", "AT":"de", "CH":"de,fr,it", "BE":"nl,fr,de", "NL":"nl", "LU":"fr,de,lb", "ES":"es,ca,eu,gl", "MX":"es", "AR":"es", "CL":"es", "CO":"es", "PE":"es,qu", "BO":"es,qu,ay", "EC":"es,qu", "GT":"es", "CU":"es", "DO":"es", "UY":"es", "PY":"es,gn", "BR":"pt", "PT":"pt", "IT":"it", "SM":"it", "VA":"it", "JP":"ja", "KR":"ko", "KP":"ko", "CN":"zh", "TW":"zh,nan", "HK":"zh,yue", "MO":"zh", "RU":"ru", "BY":"be,ru", "UA":"uk", "PL":"pl", "CZ":"cs", "SK":"sk", "HU":"hu", "RO":"ro", "BG":"bg", "GR":"el", "TR":"tr", "SE":"sv", "NO":"no,nn", "DK":"da", "FI":"fi,sv", "IS":"is", "EE":"et", "LV":"lv", "LT":"lt", "RS":"sr", "HR":"hr", "BA":"bs,sr,hr", "ME":"sr", "MK":"mk", "AL":"sq", "SI":"sl", "GE":"ka", "AM":"hy", "AZ":"az", "KZ":"kk,ru", "UZ":"uz", "KG":"ky", "TJ":"tg", "TM":"tk", "IR":"fa", "AF":"ps,fa", "PK":"ur,en", "IN":"hi,bn,ta,te,mr,gu,kn,ml,pa,or,as,sa,sd", "BD":"bn", "NP":"ne", "LK":"si,ta", "BT":"dz", "MM":"my", "TH":"th", "VN":"vi", "KH":"km", "LA":"lo", "MY":"ms", "ID":"id", "PH":"tl", "SG":"en,zh,ms,ta", "BN":"ms", "TL":"tet,pt", "IL":"he", "PS":"ar", "SA":"ar", "AE":"ar", "EG":"ar", "DZ":"ar", "MA":"ar,ary", "TN":"ar", "LY":"ar", "SD":"ar", "SS":"en", "ET":"am", "ER":"ti", "SO":"so", "KE":"sw,en", "TZ":"sw", "UG":"en,lg", "RW":"rw", "BI":"rn", "CD":"fr,ln", "CG":"fr,ln", "GA":"fr", "CM":"fr,en", "CI":"fr", "SN":"fr", "ML":"fr", "NE":"fr", "BF":"fr", "TG":"fr", "BJ":"fr", "MG":"mg,fr", "ZA":"af,en,zu,xh", "NG":"en,ha,ig,yo", "GH":"en", "BW":"en,tn", "ZW":"en,sn,nd", "MW":"en,ny", "ZM":"en,bem", "MZ":"pt", "AO":"pt", "GW":"pt", "CV":"pt", "ST":"pt", "MU":"en,fr", "SC":"en,fr", "HT":"ht,fr", "JM":"en", "TT":"en", "FJ":"en", "PG":"en", "WS":"sm", "TO":"to", "VU":"bi,en", "SB":"en"
    ]
}

private final class HTTPDataBox {
    private let lock = NSLock()
    private var storedData: Data?
    private var storedResponse: HTTPURLResponse?
    private var storedError: Error?

    func set(data: Data?, response: HTTPURLResponse?, error: Error?) {
        lock.lock()
        storedData = data
        storedResponse = response
        storedError = error
        lock.unlock()
    }

    func get() -> (data: Data?, response: HTTPURLResponse?, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (storedData, storedResponse, storedError)
    }
}

private final class FileDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let semaphore = DispatchSemaphore(value: 0)
    private let destination: URL
    private let onProgress: (Double?) -> Void
    private let lock = NSLock()
    private var storedError: Error?
    private var signalled = false

    var completionError: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    init(destination: URL, onProgress: @escaping (Double?) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil
        onProgress(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
            setError(WikimediaCatalogError.httpStatus(status, downloadTask.originalRequest?.url ?? destination))
            return
        }
        guard response.url?.absoluteString.hasPrefix(WikimediaCatalog.baseURL.absoluteString) == true else {
            setError(WikimediaCatalogError.message("Wikimedia Foundation redirected outside the required MWCFE root."))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            setError(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { setError(error) }
        lock.lock()
        let shouldSignal = !signalled
        signalled = true
        lock.unlock()
        if shouldSignal { semaphore.signal() }
    }

    private func setError(_ error: Error) {
        lock.lock()
        if storedError == nil { storedError = error }
        lock.unlock()
    }
}
