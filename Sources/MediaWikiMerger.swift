import Foundation

enum MediaWikiXMLMerger {
    static func mergeCompleteBzip2Dumps(
        _ archives: [URL],
        workingDirectory: URL,
        to outputURL: URL,
        cancellation: OperationCancellation,
        onProgress: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void
    ) throws -> Int {
        guard !archives.isEmpty else {
            throw XMLConverterError.message("Choose at least one complete MediaWiki XML dump to index.")
        }
        let manager = FileManager.default
        let temporaryURL = outputURL.appendingPathExtension("partial-\(UUID().uuidString)")
        guard manager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw XMLConverterError.message("Could not create merged XML output: \(temporaryURL.path)")
        }
        defer { try? manager.removeItem(at: temporaryURL) }
        let handle = try FileHandle(forWritingTo: temporaryURL)
        let context = MediaWikiMergeContext(handle: handle, cancellation: cancellation)
        do {
            for (index, archiveURL) in archives.enumerated() {
                try cancellation.check()
                onProgress("Decoding and merging dump \(index + 1) of \(archives.count): \(archiveURL.lastPathComponent)")
                let documentURL = workingDirectory.appendingPathComponent("complete-dump-\(index + 1).xml")
                do {
                    try XMLConverterEngine.decompress(archiveURL, format: .bzip2, to: documentURL, onOutput: onOutput, cancellation: cancellation)
                    guard let parser = XMLParser(contentsOf: documentURL) else {
                        throw XMLConverterError.message("Could not open XML input: \(archiveURL.lastPathComponent)")
                    }
                    parser.shouldResolveExternalEntities = false
                    let delegate = MediaWikiDocumentEmitter(context: context, documentIndex: index, cancellation: cancellation)
                    parser.delegate = delegate
                    let parsed = parser.parse()
                    try cancellation.check()
                    if let error = context.error ?? delegate.error { throw error }
                    guard parsed else {
                        throw XMLConverterError.message("\(archiveURL.lastPathComponent) is not a complete, well-formed MediaWiki XML document: \(parser.parserError?.localizedDescription ?? "parse failed")")
                    }
                    guard delegate.sawRoot else {
                        throw XMLConverterError.message("\(archiveURL.lastPathComponent) has no <mediawiki> root element.")
                    }
                } catch {
                    try? manager.removeItem(at: documentURL)
                    throw error
                }
                try manager.removeItem(at: documentURL)
                onOutput("Merged source \(index + 1): \(archiveURL.lastPathComponent)\n")
            }
            try cancellation.check()
            guard context.wroteSiteInfo else {
                throw XMLConverterError.message("The first dump has no <siteinfo> element.")
            }
            guard context.pageCount > 0 else {
                throw XMLConverterError.message("The selected dump(s) contain no <page> elements.")
            }
            try context.write("</mediawiki>\n")
            try handle.synchronize()
            try handle.close()
            try XMLConverterEngine.validateXMLFile(temporaryURL, cancellation: cancellation)
            try cancellation.check()
            try manager.moveItem(at: temporaryURL, to: outputURL)
            onOutput("Merged \(context.pageCount) page elements into one XML document.\n")
            return context.pageCount
        } catch {
            try? handle.close()
            throw error
        }
    }

    static func concatenateXMLFragments(
        _ archives: [URL],
        workingDirectory: URL,
        to outputURL: URL,
        cancellation: OperationCancellation,
        onProgress: @escaping (String) -> Void,
        onOutput: @escaping (String) -> Void
    ) throws {
        guard archives.count >= 2 else {
            throw XMLConverterError.message("Choose at least two ordered XML fragment archives.")
        }
        let manager = FileManager.default
        let temporaryURL = outputURL.appendingPathExtension("partial-\(UUID().uuidString)")
        guard manager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw XMLConverterError.message("Could not create merged XML output: \(temporaryURL.path)")
        }
        defer { try? manager.removeItem(at: temporaryURL) }
        let mergedHandle = try FileHandle(forWritingTo: temporaryURL)
        do {
            for (index, archiveURL) in archives.enumerated() {
                try cancellation.check()
                onProgress("Appending XML fragment \(index + 1) of \(archives.count): \(archiveURL.lastPathComponent)")
                let fragmentURL = workingDirectory.appendingPathComponent("fragment-\(index + 1).xml")
                do {
                    try XMLConverterEngine.decompress(archiveURL, format: .bzip2, to: fragmentURL, onOutput: onOutput, cancellation: cancellation)
                    let fragmentHandle = try FileHandle(forReadingFrom: fragmentURL)
                    defer { try? fragmentHandle.close() }
                    while let chunk = try fragmentHandle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                        try cancellation.check()
                        try mergedHandle.write(contentsOf: chunk)
                    }
                } catch {
                    try? manager.removeItem(at: fragmentURL)
                    throw error
                }
                try manager.removeItem(at: fragmentURL)
            }
            try cancellation.check()
            try mergedHandle.synchronize()
            try mergedHandle.close()
            onProgress("Checking merged XML structure…")
            try XMLConverterEngine.validateXMLFile(temporaryURL, cancellation: cancellation)
            try cancellation.check()
            try manager.moveItem(at: temporaryURL, to: outputURL)
            onOutput("Ordered XML fragments concatenated and validated.\n")
        } catch {
            try? mergedHandle.close()
            throw error
        }
    }
}

private final class MediaWikiMergeContext {
    let handle: FileHandle
    let cancellation: OperationCancellation
    var wroteRoot = false
    var wroteSiteInfo = false
    var pageCount = 0
    var error: Error?

    init(handle: FileHandle, cancellation: OperationCancellation) {
        self.handle = handle
        self.cancellation = cancellation
    }

    func write(_ text: String, parser: XMLParser? = nil) throws {
        try cancellation.check()
        guard error == nil else { throw error! }
        do {
            try handle.write(contentsOf: Data(text.utf8))
        } catch {
            self.error = error
            parser?.abortParsing()
            throw error
        }
    }

    func escapeText(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    func escapeAttribute(_ text: String) -> String {
        escapeText(text).replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    func startTag(_ name: String, attributes: [String: String], parser: XMLParser) throws {
        var tag = "<\(name)"
        for key in attributes.keys.sorted() {
            tag += " \(key)=\"\(escapeAttribute(attributes[key] ?? ""))\""
        }
        tag += ">"
        try write(tag, parser: parser)
    }
}

private final class MediaWikiDocumentEmitter: NSObject, XMLParserDelegate {
    private let context: MediaWikiMergeContext
    private let documentIndex: Int
    private let cancellation: OperationCancellation
    private var depth = 0
    private var activeSubtreeDepth: Int?
    private(set) var sawRoot = false
    var error: Error?

    init(context: MediaWikiMergeContext, documentIndex: Int, cancellation: OperationCancellation) {
        self.context = context
        self.documentIndex = documentIndex
        self.cancellation = cancellation
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard checkCancellation(parser) else { return }
        depth += 1
        do {
            if depth == 1 {
                guard elementName.lowercased() == "mediawiki" else {
                    throw XMLConverterError.message("Expected a <mediawiki> root element, found <\(elementName)>.")
                }
                sawRoot = true
                if !context.wroteRoot {
                    try context.write("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n", parser: parser)
                    try context.startTag(elementName, attributes: attributeDict, parser: parser)
                    try context.write("\n", parser: parser)
                    context.wroteRoot = true
                }
                return
            }
            if activeSubtreeDepth != nil {
                try context.startTag(elementName, attributes: attributeDict, parser: parser)
                return
            }
            guard depth == 2 else { return }
            if elementName == "siteinfo" {
                if documentIndex == 0 && !context.wroteSiteInfo {
                    activeSubtreeDepth = depth
                    context.wroteSiteInfo = true
                    try context.startTag(elementName, attributes: attributeDict, parser: parser)
                }
            } else if elementName == "page" {
                activeSubtreeDepth = depth
                context.pageCount += 1
                try context.startTag(elementName, attributes: attributeDict, parser: parser)
            }
        } catch {
            self.error = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard checkCancellation(parser) else { return }
        defer { depth -= 1 }
        if depth == 1 { return }
        guard let activeSubtreeDepth else { return }
        do {
            try context.write("</\(elementName)>\n", parser: parser)
            if depth == activeSubtreeDepth { self.activeSubtreeDepth = nil }
        } catch {
            self.error = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard checkCancellation(parser), activeSubtreeDepth != nil else { return }
        do { try context.write(context.escapeText(string), parser: parser) }
        catch { self.error = error; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        guard checkCancellation(parser), activeSubtreeDepth != nil else { return }
        do { try context.write(context.escapeText(whitespaceString), parser: parser) }
        catch { self.error = error; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard checkCancellation(parser), activeSubtreeDepth != nil else { return }
        let text = String(decoding: CDATABlock, as: UTF8.self)
        let safeText = text.replacingOccurrences(of: "]]>", with: "]]]]><![CDATA[>")
        do { try context.write("<![CDATA[\(safeText)]]>", parser: parser) }
        catch { self.error = error; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        guard checkCancellation(parser), activeSubtreeDepth != nil else { return }
        do { try context.write("<!--\(comment)-->", parser: parser) }
        catch { self.error = error; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if error == nil { error = parseError }
    }

    private func checkCancellation(_ parser: XMLParser) -> Bool {
        guard cancellation.isCancelled else { return true }
        error = XMLConverterError.cancelled
        parser.abortParsing()
        return false
    }
}
