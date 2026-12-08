import Foundation

// Text payload type remains unchanged; the converter changes only its compression container.
enum TextDocumentType: String, CaseIterable, Identifiable {
    case xml, txt, md, json, html, csv, log

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    var title: String {
        switch self {
        case .xml: return "XML"
        case .txt: return "Text"
        case .md: return "Markdown"
        case .json: return "JSON"
        case .html: return "HTML"
        case .csv: return "CSV"
        case .log: return "Log"
        }
    }

    static func from(fileExtension: String) -> TextDocumentType? {
        TextDocumentType(rawValue: fileExtension.lowercased())
    }
}

enum ConverterCodec: String, CaseIterable, Identifiable {
    case plain, gzip, bzip2, zip

    var id: String { rawValue }
    var title: String {
        switch self {
        case .plain: return "Uncompressed"
        case .gzip: return "GZip (.gz)"
        case .bzip2: return "BZip2 (.bz2)"
        case .zip: return "ZIP (.zip)"
        }
    }
    var filenameSuffix: String {
        switch self {
        case .plain: return ""
        case .gzip: return ".gz"
        case .bzip2: return ".bz2"
        case .zip: return ".zip"
        }
    }
    var compatibility: String {
        switch self {
        case .plain: return "Works with any text editor or XML tool."
        case .gzip: return "Fast and widely supported; stores one compressed stream."
        case .bzip2: return "Often smaller than GZip, with slower compression."
        case .zip: return "Widely supported archive containing one file."
        }
    }

    var executableURL: URL? {
        switch self {
        case .plain: return nil
        case .gzip: return URL(fileURLWithPath: "/usr/bin/gzip")
        case .bzip2: return URL(fileURLWithPath: "/usr/bin/bzip2")
        case .zip: return URL(fileURLWithPath: "/usr/bin/zip")
        }
    }
}

struct DetectedTextFile {
    let documentType: TextDocumentType
    let codec: ConverterCodec
    let baseName: String

    var outputSuffix: String { ".\(documentType.fileExtension)\(codec.filenameSuffix)" }

    static func detect(_ url: URL) -> DetectedTextFile? {
        let filename = url.lastPathComponent
        var payloadName = filename
        var codec: ConverterCodec = .plain
        let lower = filename.lowercased()
        if lower.hasSuffix(".bz2") {
            codec = .bzip2
            payloadName = String(filename.dropLast(4))
        } else if lower.hasSuffix(".gzip") {
            codec = .gzip
            payloadName = String(filename.dropLast(5))
        } else if lower.hasSuffix(".gz") {
            codec = .gzip
            payloadName = String(filename.dropLast(3))
        } else if lower.hasSuffix(".zip") {
            codec = .zip
            payloadName = String(filename.dropLast(4))
        }
        let documentExtension = URL(fileURLWithPath: payloadName).pathExtension
        guard let documentType = TextDocumentType.from(fileExtension: documentExtension) else { return nil }
        let baseName = String(payloadName.dropLast(documentExtension.count + 1))
        guard !baseName.isEmpty else { return nil }
        return DetectedTextFile(documentType: documentType, codec: codec, baseName: baseName)
    }
}

struct TextCompressionComparison: Identifiable {
    let format: ConverterCodec
    let bytes: Int64
    let elapsedSeconds: Double
    var id: String { format.rawValue }

    func reduction(from originalBytes: Int64) -> Double {
        guard originalBytes > 0 else { return 0 }
        return (1.0 - Double(bytes) / Double(originalBytes)) * 100.0
    }
}

enum TextFileConverter {
    private static let unzipURL = URL(fileURLWithPath: "/usr/bin/unzip")

    static func convert(
        source: URL,
        destination: URL,
        targetCodec: ConverterCodec,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws {
        try cancellation?.check()
        guard let input = DetectedTextFile.detect(source) else {
            throw XMLConverterError.message("Choose an .xml, .txt, .md, .json, .html, .csv, or .log file, optionally compressed with .gz, .bz2, or .zip.")
        }
        guard source.standardizedFileURL != destination.standardizedFileURL else {
            throw XMLConverterError.message("Choose a different output path so the original is preserved.")
        }
        guard XMLConverterEngine.fileSize(source) > 0 else {
            throw XMLConverterError.message("The selected file is empty.")
        }
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw XMLConverterError.message("The output file already exists. Choose a new name to avoid overwriting it.")
        }
        let working = try XMLConverterEngine.makeTemporaryDirectory(near: destination.deletingLastPathComponent())
        defer { try? manager.removeItem(at: working) }
        let candidate = working.appendingPathComponent(input.baseName + "." + input.documentType.fileExtension + targetCodec.filenameSuffix)

        if input.codec == targetCodec {
            onStatus("Checking existing \(input.codec.title)…")
            try validateCompressed(source, documentType: input.documentType, codec: input.codec, onOutput: onOutput, cancellation: cancellation)
            try XMLConverterEngine.copyFile(source, to: candidate, cancellation: cancellation, onProgress: onProgress)
        } else {
            let payload: URL
            if input.codec == .plain {
                payload = source
            } else {
                let bridge = working.appendingPathComponent(input.baseName + "." + input.documentType.fileExtension)
                onStatus("Decoding to a temporary \(input.documentType.title) file…")
                onProgress(nil)
                try decompress(source, documentType: input.documentType, codec: input.codec, to: bridge, onOutput: onOutput, cancellation: cancellation)
                payload = bridge
            }
            if targetCodec == .plain {
                onStatus("Writing uncompressed file…")
                try XMLConverterEngine.copyFile(payload, to: candidate, cancellation: cancellation, onProgress: onProgress)
            } else {
                onStatus("Compressing as \(targetCodec.title)…")
                onProgress(nil)
                try compress(payload, codec: targetCodec, to: candidate, onOutput: onOutput, cancellation: cancellation)
                try validateCompressed(candidate, documentType: input.documentType, codec: targetCodec, onOutput: onOutput, cancellation: cancellation)
            }
        }

        try cancellation?.check()
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: candidate, to: destination)
        onProgress(1)
        onStatus("Complete: \(XMLConverterEngine.byteString(XMLConverterEngine.fileSize(destination))) written.")
    }

    static func compare(
        source: URL,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> [TextCompressionComparison] {
        try cancellation?.check()
        guard let input = DetectedTextFile.detect(source) else {
            throw XMLConverterError.message("Choose a supported text or XML file.")
        }
        let working = try XMLConverterEngine.makeTemporaryDirectory(near: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: working) }
        let payload: URL
        if input.codec == .plain {
            payload = source
        } else {
            payload = working.appendingPathComponent("comparison.\(input.documentType.fileExtension)")
            onStatus("Decoding once for comparison…")
            onProgress(nil)
            try decompress(source, documentType: input.documentType, codec: input.codec, to: payload, onOutput: onOutput, cancellation: cancellation)
        }
        try validatePayload(payload, documentType: input.documentType, cancellation: cancellation)
        let originalBytes = XMLConverterEngine.fileSize(payload)
        guard originalBytes > 0 else { throw XMLConverterError.message("The file is empty.") }
        var results = [TextCompressionComparison(format: .plain, bytes: originalBytes, elapsedSeconds: 0)]
        let codecs: [ConverterCodec] = [.gzip, .bzip2, .zip]
        onProgress(0)
        for codec in codecs {
            try cancellation?.check()
            let output = working.appendingPathComponent("comparison.\(input.documentType.fileExtension)\(codec.filenameSuffix)")
            onStatus("Benchmarking \(codec.title)…")
            let start = Date()
            try compress(payload, codec: codec, to: output, onOutput: onOutput, cancellation: cancellation)
            let elapsed = Date().timeIntervalSince(start)
            try validateCompressed(output, documentType: input.documentType, codec: codec, onOutput: onOutput, cancellation: cancellation)
            results.append(TextCompressionComparison(format: codec, bytes: XMLConverterEngine.fileSize(output), elapsedSeconds: elapsed))
            onProgress(Double(results.count - 1) / Double(codecs.count))
        }
        return results
    }

    static func validateFile(
        source: URL,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> String {
        try cancellation?.check()
        guard let input = DetectedTextFile.detect(source) else {
            throw XMLConverterError.message("Choose a supported text or XML file.")
        }
        guard XMLConverterEngine.fileSize(source) > 0 else { throw XMLConverterError.message("The selected file is empty.") }
        try validateCompressed(source, documentType: input.documentType, codec: input.codec, onOutput: onOutput, cancellation: cancellation)
        let payload: URL
        var temporaryDirectory: URL?
        if input.codec == .plain {
            payload = source
        } else {
            let directory = try XMLConverterEngine.makeTemporaryDirectory(near: FileManager.default.temporaryDirectory)
            temporaryDirectory = directory
            payload = directory.appendingPathComponent("check.\(input.documentType.fileExtension)")
            onStatus("Checking compressed file…")
            try decompress(source, documentType: input.documentType, codec: input.codec, to: payload, onOutput: onOutput, cancellation: cancellation)
        }
        defer { if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) } }
        try validatePayload(payload, documentType: input.documentType, cancellation: cancellation)
        onProgress(1)
        let label = input.documentType == .xml ? "Well-formed XML" : "\(input.documentType.title) file"
        return "\(label); \(input.codec == .plain ? "no compression" : "\(input.codec.title) stream intact"); \(XMLConverterEngine.byteString(XMLConverterEngine.fileSize(payload))) decoded."
    }

    private static func validatePayload(_ file: URL, documentType: TextDocumentType, cancellation: OperationCancellation?) throws {
        try cancellation?.check()
        guard XMLConverterEngine.fileSize(file) > 0 else { throw XMLConverterError.message("The decoded file is empty.") }
        if documentType == .xml {
            try XMLConverterEngine.validateXMLFile(file, cancellation: cancellation)
        }
    }

    private static func validateCompressed(
        _ file: URL,
        documentType: TextDocumentType,
        codec: ConverterCodec,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation?
    ) throws {
        try cancellation?.check()
        guard let executable = codec.executableURL else { return }
        switch codec {
        case .plain: return
        case .gzip, .bzip2:
            try ProcessRunner.run(executableURL: executable, arguments: ["-t", file.path], cancellation: cancellation, onOutput: onOutput)
        case .zip:
            _ = try zipMember(in: file, documentType: documentType, cancellation: cancellation, onOutput: onOutput)
            try ProcessRunner.run(executableURL: unzipURL, arguments: ["-tqq", file.path], cancellation: cancellation, onOutput: onOutput)
        }
    }

    private static func decompress(
        _ source: URL,
        documentType: TextDocumentType,
        codec: ConverterCodec,
        to destination: URL,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation?
    ) throws {
        try cancellation?.check()
        guard let executable = codec.executableURL, codec != .plain else {
            throw XMLConverterError.message("The file is already uncompressed.")
        }
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw XMLConverterError.message("Could not create temporary output: \(destination.path)")
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        switch codec {
        case .plain: throw XMLConverterError.message("The file is already uncompressed.")
        case .gzip, .bzip2:
            try ProcessRunner.run(executableURL: executable, arguments: ["-dc", source.path], stdoutFile: handle, cancellation: cancellation, onOutput: onOutput)
        case .zip:
            let member = try zipMember(in: source, documentType: documentType, cancellation: cancellation, onOutput: onOutput)
            try ProcessRunner.run(executableURL: unzipURL, arguments: ["-p", source.path, member], stdoutFile: handle, cancellation: cancellation, onOutput: onOutput)
        }
        try handle.synchronize()
    }

    private static func compress(
        _ source: URL,
        codec: ConverterCodec,
        to destination: URL,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation?
    ) throws {
        try cancellation?.check()
        guard let executable = codec.executableURL, codec != .plain else {
            throw XMLConverterError.message("Choose a compression format.")
        }
        switch codec {
        case .plain: return
        case .gzip, .bzip2:
            let handle = try createOutput(destination)
            defer { try? handle.close() }
            let arguments = codec == .gzip ? ["-n", "-c", source.path] : ["-c", source.path]
            try ProcessRunner.run(executableURL: executable, arguments: arguments, stdoutFile: handle, cancellation: cancellation, onOutput: onOutput)
            try handle.synchronize()
        case .zip:
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ProcessRunner.run(
                executableURL: executable,
                arguments: ["-q", "-X", "-j", "-9", destination.path, source.lastPathComponent],
                workingDirectory: source.deletingLastPathComponent(),
                cancellation: cancellation,
                onOutput: onOutput
            )
        }
    }

    private static func createOutput(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw XMLConverterError.message("Could not create compressed output: \(url.path)")
        }
        return try FileHandle(forWritingTo: url)
    }

    private static func zipMember(
        in file: URL,
        documentType: TextDocumentType,
        cancellation: OperationCancellation?,
        onOutput: @escaping (String) -> Void
    ) throws -> String {
        var listing = ""
        let lock = NSLock()
        try ProcessRunner.run(executableURL: unzipURL, arguments: ["-Z1", file.path], cancellation: cancellation) { text in
            lock.lock()
            listing += text
            lock.unlock()
            onOutput(text)
        }
        lock.lock()
        let output = listing
        lock.unlock()
        let entries = output.split(whereSeparator: \.isNewline).map(String.init)
        guard entries.count == 1, let entry = entries.first,
              !entry.isEmpty, !entry.contains("/"), !entry.contains("\\"),
              entry != ".", entry != "..",
              URL(fileURLWithPath: entry).pathExtension.lowercased() == documentType.fileExtension else {
            throw XMLConverterError.message("ZIP input must contain exactly one safe \(documentType.title) file.")
        }
        return entry
    }
}
