import Foundation

/// Supported XML stream encodings.
enum CompressionFormat: String, CaseIterable, Identifiable {
    case xml
    case gzip
    case bzip2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xml: return "Plain XML"
        case .gzip: return "GZip (.xml.gz)"
        case .bzip2: return "BZip2 (.xml.bz2)"
        }
    }

    var suffix: String {
        switch self {
        case .xml: return ".xml"
        case .gzip: return ".xml.gz"
        case .bzip2: return ".xml.bz2"
        }
    }

    var compatibility: String {
        switch self {
        case .xml: return "Broadest interoperability; uncompressed and largest. Also the safe bridge between codecs."
        case .gzip: return "Fast and broadly supported; check whether the receiving tool accepts compressed XML streams."
        case .bzip2: return "Often smaller than GZip but slower. The DSwiki Add-on decodes .xml.bz2 inputs before indexing."
        }
    }

    var executableURL: URL? {
        switch self {
        case .xml: return nil
        case .gzip: return URL(fileURLWithPath: "/usr/bin/gzip")
        case .bzip2: return URL(fileURLWithPath: "/usr/bin/bzip2")
        }
    }

    static func detect(_ url: URL) -> CompressionFormat? {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".xml.bz2") || name.hasSuffix(".bz2") { return .bzip2 }
        if name.hasSuffix(".xml.gz") || name.hasSuffix(".gz") { return .gzip }
        if name.hasSuffix(".xml") { return .xml }
        return nil
    }
}

struct CompressionComparison: Identifiable {
    let format: CompressionFormat
    let bytes: Int64
    let elapsedSeconds: Double
    var id: String { format.rawValue }

    func reduction(from originalBytes: Int64) -> Double {
        guard originalBytes > 0 else { return 0 }
        return (1.0 - Double(bytes) / Double(originalBytes)) * 100.0
    }
}

enum XMLConverterError: LocalizedError {
    case message(String)
    case processFailed(String, Int32)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .processFailed(let name, let status): return "\(name) exited with status \(status). See the activity log for details."
        case .cancelled: return "Cancelled by the user."
        }
    }
}

enum ProcessRunner {
    static func run(
        executableURL: URL,
        arguments: [String],
        workingDirectory: URL? = nil,
        stdoutFile: FileHandle? = nil,
        cancellation: OperationCancellation? = nil,
        onOutput: @escaping (String) -> Void = { _ in }
    ) throws {
        try cancellation?.check()
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw XMLConverterError.message("Required command is unavailable: \(executableURL.path)")
        }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        let pipe = Pipe()
        if let stdoutFile {
            process.standardOutput = stdoutFile
            process.standardError = pipe
        } else {
            process.standardOutput = pipe
            process.standardError = pipe
        }
        try process.run()
        cancellation?.attach(process)
        defer { cancellation?.detach(process) }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                onOutput(String(decoding: data, as: UTF8.self))
            }
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        pipe.fileHandleForReading.closeFile()
        try cancellation?.check()
        guard process.terminationStatus == 0 else {
            throw XMLConverterError.processFailed(executableURL.lastPathComponent, process.terminationStatus)
        }
    }
}

enum XMLConverterEngine {
    static func convert(
        source: URL,
        destination: URL,
        targetFormat: CompressionFormat,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws {
        try cancellation?.check()
        guard let sourceFormat = CompressionFormat.detect(source) else {
            throw XMLConverterError.message("Choose an .xml, .xml.gz, or .xml.bz2 input.")
        }
        guard source.standardizedFileURL != destination.standardizedFileURL else {
            throw XMLConverterError.message("Choose a different output path so the original is preserved.")
        }
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw XMLConverterError.message("The output file already exists. Choose a new name to avoid overwriting it.")
        }
        let working = try makeTemporaryDirectory(near: destination.deletingLastPathComponent())
        defer { try? manager.removeItem(at: working) }
        let candidate = working.appendingPathComponent("converted" + targetFormat.suffix)

        if sourceFormat == targetFormat {
            onStatus("Checking existing \(sourceFormat.title) stream…")
            try validateCompressed(source, format: sourceFormat, onOutput: onOutput, cancellation: cancellation)
            try copyFile(source, to: candidate, cancellation: cancellation, onProgress: onProgress)
        } else {
            let xmlSource: URL
            if sourceFormat == .xml {
                xmlSource = source
            } else {
                let bridge = working.appendingPathComponent("bridge.xml")
                onStatus("Decoding input to an XML bridge…")
                onProgress(nil)
                try decompress(source, format: sourceFormat, to: bridge, onOutput: onOutput, cancellation: cancellation)
                xmlSource = bridge
            }

            if targetFormat == .xml {
                onStatus("Writing plain XML…")
                try copyFile(xmlSource, to: candidate, cancellation: cancellation, onProgress: onProgress)
            } else {
                onStatus("Compressing XML as \(targetFormat.title)…")
                onProgress(nil)
                try compress(xmlSource, format: targetFormat, to: candidate, onOutput: onOutput, cancellation: cancellation)
                try validateCompressed(candidate, format: targetFormat, onOutput: onOutput, cancellation: cancellation)
            }
        }

        try cancellation?.check()
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: candidate, to: destination)
        onProgress(1)
        onStatus("Conversion complete: \(byteString(fileSize(destination))) written.")
    }

    static func compare(
        source: URL,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> [CompressionComparison] {
        try cancellation?.check()
        guard let sourceFormat = CompressionFormat.detect(source) else {
            throw XMLConverterError.message("Choose an .xml, .xml.gz, or .xml.bz2 input.")
        }
        let working = try makeTemporaryDirectory(near: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: working) }
        let xmlSource: URL
        if sourceFormat == .xml {
            xmlSource = source
        } else {
            xmlSource = working.appendingPathComponent("comparison-bridge.xml")
            onStatus("Decoding once to a temporary XML bridge…")
            onProgress(nil)
            try decompress(source, format: sourceFormat, to: xmlSource, onOutput: onOutput, cancellation: cancellation)
        }
        try validateXMLFile(xmlSource, cancellation: cancellation)
        let originalBytes = fileSize(xmlSource)
        guard originalBytes > 0 else { throw XMLConverterError.message("The XML file is empty.") }
        var results = [CompressionComparison(format: .xml, bytes: originalBytes, elapsedSeconds: 0)]
        onProgress(0)
        for format in [CompressionFormat.gzip, .bzip2] {
            try cancellation?.check()
            let output = working.appendingPathComponent("comparison" + format.suffix)
            onStatus("Benchmarking \(format.title)…")
            let start = Date()
            try compress(xmlSource, format: format, to: output, onOutput: onOutput, cancellation: cancellation)
            let compressionSeconds = Date().timeIntervalSince(start)
            try validateCompressed(output, format: format, onOutput: onOutput, cancellation: cancellation)
            results.append(CompressionComparison(format: format, bytes: fileSize(output), elapsedSeconds: compressionSeconds))
            onProgress(Double(results.count - 1) / 2.0)
        }
        return results
    }

    static func validateXML(
        source: URL,
        onStatus: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws -> String {
        try cancellation?.check()
        guard let format = CompressionFormat.detect(source) else {
            throw XMLConverterError.message("Choose an .xml, .xml.gz, or .xml.bz2 input.")
        }
        let working = try makeTemporaryDirectory(near: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: working) }
        let xml: URL
        if format == .xml {
            xml = source
        } else {
            xml = working.appendingPathComponent("validation-bridge.xml")
            onStatus("Decoding to a temporary XML bridge…")
            onProgress(nil)
            try decompress(source, format: format, to: xml, onOutput: onOutput, cancellation: cancellation)
        }
        try validateXMLFile(xml, cancellation: cancellation)
        onProgress(1)
        return "Well-formed XML. \(byteString(fileSize(xml))) decoded."
    }

    static func decompress(
        _ source: URL,
        format: CompressionFormat,
        to destination: URL,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil
    ) throws {
        try cancellation?.check()
        guard let tool = format.executableURL, format != .xml else {
            throw XMLConverterError.message("Plain XML does not need decompression.")
        }
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw XMLConverterError.message("Could not create temporary XML file: \(destination.path)")
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        try ProcessRunner.run(executableURL: tool, arguments: ["-dc", source.path], stdoutFile: handle, cancellation: cancellation, onOutput: onOutput)
        try handle.synchronize()
    }

    static func compress(
        _ xml: URL,
        format: CompressionFormat,
        to destination: URL,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil
    ) throws {
        try cancellation?.check()
        guard format != .xml, let tool = format.executableURL else {
            throw XMLConverterError.message("Choose GZip or BZip2 for compression.")
        }
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw XMLConverterError.message("Could not create compressed output: \(destination.path)")
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        let arguments = format == .gzip ? ["-n", "-c", xml.path] : ["-c", xml.path]
        try ProcessRunner.run(executableURL: tool, arguments: arguments, stdoutFile: handle, cancellation: cancellation, onOutput: onOutput)
        try handle.synchronize()
    }

    static func validateCompressed(
        _ file: URL,
        format: CompressionFormat,
        onOutput: @escaping (String) -> Void,
        cancellation: OperationCancellation? = nil
    ) throws {
        try cancellation?.check()
        guard format != .xml, let tool = format.executableURL else { return }
        try ProcessRunner.run(executableURL: tool, arguments: ["-t", file.path], cancellation: cancellation, onOutput: onOutput)
    }

    static func validateXMLFile(_ file: URL, cancellation: OperationCancellation? = nil) throws {
        try cancellation?.check()
        guard let parser = XMLParser(contentsOf: file) else {
            throw XMLConverterError.message("Could not open XML for validation: \(file.path)")
        }
        parser.shouldResolveExternalEntities = false
        let delegate = XMLValidationDelegate(cancellation: cancellation)
        parser.delegate = delegate
        guard parser.parse() else {
            if cancellation?.isCancelled == true { throw XMLConverterError.cancelled }
            let detail = delegate.error?.localizedDescription ?? parser.parserError?.localizedDescription ?? "XML is not well formed."
            throw XMLConverterError.message(detail)
        }
        try cancellation?.check()
    }

    static func copyFile(
        _ source: URL,
        to destination: URL,
        cancellation: OperationCancellation? = nil,
        onProgress: @escaping (Double?) -> Void = { _ in }
    ) throws {
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw XMLConverterError.message("Could not create output file: \(destination.path)")
        }
        do {
            let input = try FileHandle(forReadingFrom: source)
            let output = try FileHandle(forWritingTo: destination)
            defer { try? input.close(); try? output.close() }
            let total = fileSize(source)
            var copied: Int64 = 0
            while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try cancellation?.check()
                try output.write(contentsOf: chunk)
                copied += Int64(chunk.count)
                onProgress(total > 0 ? Double(copied) / Double(total) : nil)
            }
            try output.synchronize()
            try cancellation?.check()
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    static func makeTemporaryDirectory(near parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(".xml-converter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private final class XMLValidationDelegate: NSObject, XMLParserDelegate {
    private let cancellation: OperationCancellation?
    var error: Error?

    init(cancellation: OperationCancellation?) { self.cancellation = cancellation }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        abortIfCancelled(parser)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { abortIfCancelled(parser) }
    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) { abortIfCancelled(parser) }
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { error = parseError }
    func parser(_ parser: XMLParser, validationErrorOccurred validationError: Error) { error = validationError }

    private func abortIfCancelled(_ parser: XMLParser) {
        guard cancellation?.isCancelled == true else { return }
        error = XMLConverterError.cancelled
        parser.abortParsing()
    }
}
