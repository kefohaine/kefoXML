import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct XMLConverterApp: App {
    @NSApplicationDelegateAdaptor(XMLConverterAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 1040, height: 820)
    }
}

struct ContentView: View {
    @StateObject private var converter = ConverterModel()
    @StateObject private var dswiki = DSwikiAddonModel()

    var body: some View {
        TabView {
            ConverterTab(model: converter)
                .tabItem { Label("Converter", systemImage: "arrow.left.arrow.right") }
            DSwikiAddonTab(model: dswiki)
                .tabItem { Label("DSwiki Add-on", systemImage: "books.vertical") }
        }
        .padding(16)
        .frame(minWidth: 900, minHeight: 720)
    }
}

private struct OperationProgress: View {
    let isActive: Bool
    let progress: Double?
    let status: String
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if isActive {
                    Label(status, systemImage: "gearshape.2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                    if let progress {
                        Text("\(Int((min(1, max(0, progress)) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel, action: onCancel)
                        .disabled(status == "Cancelling…")
                } else {
                    Label(status, systemImage: status.lowercased().contains("complete") || status == "Ready" ? "checkmark.circle" : "info.circle")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                }
            }
            if isActive {
                if let progress {
                    ProgressView(value: min(1, max(0, progress)))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        }
    }
}

private struct ConverterTab: View {
    @ObservedObject var model: ConverterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("XML Converter").font(.title2.bold())
                    Text("Convert, validate and compare plain XML, GZip and BZip2 streams.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            GroupBox("Input XML") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.sourceURL?.lastPathComponent ?? "No XML file selected")
                            .font(.system(.body, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if let source = model.sourceURL {
                            Text("\(source.deletingLastPathComponent().path)  ·  detected: \(CompressionFormat.detect(source)?.title ?? "Unknown")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    Button("Choose file…", action: model.chooseSource)
                        .disabled(model.isBusy)
                }
                .padding(.vertical, 3)
            }

            GroupBox("Conversion target") {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("Output format")
                        Picker("Output format", selection: Binding(
                            get: { model.targetFormat },
                            set: { model.setTargetFormat($0) }
                        )) {
                            ForEach(CompressionFormat.allCases) { format in Text(format.title).tag(format) }
                        }
                        .frame(width: 250)
                        .disabled(model.isBusy)
                        Spacer()
                        Button("Choose output…", action: model.chooseDestination)
                            .disabled(model.isBusy || model.sourceURL == nil)
                    }
                    Label(model.targetFormat.compatibility, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if model.targetFormat != .xml {
                        Label("Compressed-to-compressed conversion uses one temporary plain-XML bridge; it never nests compressed streams.", systemImage: "arrow.triangle.swap")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let destination = model.destinationURL {
                        Text(destination.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 10) {
                Button { model.convert() } label: { Label("Convert", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canConvert)
                Button { model.validate() } label: { Label("Validate XML", systemImage: "checkmark.seal") }
                    .disabled(model.isBusy || model.sourceURL == nil)
                Button { model.compare() } label: { Label("Compare compression", systemImage: "chart.bar.xaxis") }
                    .disabled(model.isBusy || model.sourceURL == nil)
                Spacer()
            }
            OperationProgress(isActive: model.isBusy, progress: model.progress, status: model.status, onCancel: model.cancel)

            if let results = model.comparison, let rawBytes = results.first(where: { $0.format == .xml })?.bytes {
                GroupBox("Compression comparison") {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(results) { result in
                            HStack {
                                Text(result.format.title).frame(width: 180, alignment: .leading)
                                Text(XMLConverterEngine.byteString(result.bytes))
                                    .font(.system(.body, design: .monospaced))
                                    .frame(width: 115, alignment: .trailing)
                                Text(comparisonText(result, rawBytes: rawBytes))
                                    .frame(width: 130, alignment: .trailing)
                                    .foregroundStyle(result.format == .xml ? .secondary : .primary)
                                Text(result.elapsedSeconds > 0 ? String(format: "%.2f s", result.elapsedSeconds) : "baseline")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(result.format.compatibility)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("Clear") { model.clearLog() }.buttonStyle(.borderless).disabled(model.isBusy)
            }
            ScrollView {
                Text(model.logText.isEmpty ? "Select an XML file. Validation checks both the compression stream and XML well-formedness." : model.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.logText.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            .frame(minHeight: 150)

            Text("Compatibility depends on the receiving software, not the file extension. Choose plain XML when a tool requires an uncompressed document.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .alert("XML Converter", isPresented: $model.showError) {
            Button("OK", role: .cancel) { }
        } message: { Text(model.errorMessage) }
    }
}

private func comparisonText(_ result: CompressionComparison, rawBytes: Int64) -> String {
    guard result.format != .xml else { return "baseline" }
    let difference = result.reduction(from: rawBytes)
    return difference >= 0 ? String(format: "%.1f%% smaller", difference) : String(format: "%.1f%% larger", -difference)
}

private struct DSwikiAddonTab: View {
    @ObservedObject var model: DSwikiAddonModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DSwiki Add-on").font(.title2.bold())
                    Text("Use local archives or find and verify current Wikimedia content dumps.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let output = model.outputURL, model.completed {
                    Button("Reveal build", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([output])
                    }
                }
            }

            GroupBox("Source") {
                Picker("Source", selection: Binding(get: { model.sourceMode }, set: { model.setSourceMode($0) })) {
                    ForEach(DSwikiSourceMode.allCases) { source in Text(source.title).tag(source) }
                }
                .pickerStyle(.segmented)
                .disabled(model.isRunning)
                .padding(.vertical, 3)
            }

            if model.sourceMode == .local {
                localFilesSection
            } else {
                catalogueSection
            }

            GroupBox("Merge mode") {
                VStack(alignment: .leading, spacing: 7) {
                    Picker("Mode", selection: $model.mode) {
                        ForEach(DSwikiMergeMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .disabled(model.isRunning || model.sourceMode == .wikimedia)
                    Text(model.mode.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Complete-dump mode preserves the first source's siteinfo and does not deduplicate duplicate pages. Fragment mode is only for ordered byte ranges from one XML document.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            }

            GroupBox("Build location") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.outputParentURL?.path ?? "Choose a folder for the new build")
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Text("Creates a new dswiki-<language>-merged-build folder; existing output is never overwritten.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Choose folder…", action: model.chooseOutputParent).disabled(model.isRunning)
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 10) {
                Button { model.start() } label: {
                    Label(model.isRunning && model.operationIsBuild ? "Building…" : "Merge and index", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canStart)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.status).font(.callout.weight(.medium))
                    Text(model.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Clear log") { model.clearLog() }.buttonStyle(.borderless).disabled(model.isRunning)
            }
            OperationProgress(isActive: model.isRunning, progress: model.progress, status: model.status, onCancel: model.cancel)

            ScrollView {
                Text(model.logText.isEmpty ? "The add-on keeps local or verified source archives, a validated merged XML bridge, the indexer copy, database files and an activity log in the new build folder." : model.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.logText.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            .frame(minHeight: 120)

            Text("The add-on tests local BZip2 streams and verifies each selected remote shard against its snapshot SHA256SUMS before indexing. Large exports need substantial disk space and time.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fileImporter(
            isPresented: $model.isImporterPresented,
            allowedContentTypes: [UTType(filenameExtension: "bz2") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): model.addArchives(urls)
            case .failure(let error): model.reportImportError(error)
            }
        }
        .alert("DSwiki Add-on", isPresented: $model.showError) {
            Button("OK", role: .cancel) { }
        } message: { Text(model.errorMessage) }
    }

    private var localFilesSection: some View {
        GroupBox("Ordered local .xml.bz2 inputs") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("The list order is the merge order; source copies remain in the build folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add files…") { model.isImporterPresented = true }.disabled(model.isRunning)
                    Button("Remove") { model.removeSelected() }.disabled(model.isRunning || model.selectedArchive == nil)
                }
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(model.archives.indices, id: \.self) { index in
                            let archive = model.archives[index]
                            HStack(spacing: 8) {
                                Button { model.selectedArchive = archive } label: {
                                    HStack(spacing: 8) {
                                        Text(String(format: "%02d", index + 1))
                                            .font(.system(.caption, design: .monospaced).weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(archive.lastPathComponent).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                            Text(archive.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 3)
                                .padding(.horizontal, 6)
                                .background(model.selectedArchive == archive ? Color.accentColor.opacity(0.12) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                Button { model.move(index, by: -1) } label: { Image(systemName: "arrow.up") }
                                    .help("Move earlier").disabled(model.isRunning || index == 0)
                                Button { model.move(index, by: 1) } label: { Image(systemName: "arrow.down") }
                                    .help("Move later").disabled(model.isRunning || index == model.archives.count - 1)
                            }
                        }
                        if model.archives.isEmpty {
                            Text("Add one complete dump to index it, or two or more files to merge.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(minHeight: 64, maxHeight: 125)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .padding(.vertical, 3)
        }
    }

    private var catalogueSection: some View {
        GroupBox("Wikimedia current-dump catalogue") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Country", selection: Binding(get: { model.countryCode }, set: { model.setCountryCode($0) })) {
                        ForEach(WikimediaCatalog.countries) { country in Text(country.name).tag(country.code) }
                    }
                    .frame(width: 230)
                    .disabled(model.isRunning)
                    Button("Search country", systemImage: "magnifyingglass") { model.searchCountry() }
                        .disabled(model.isRunning)
                    Spacer()
                }
                HStack(spacing: 8) {
                    if !model.availableWikiIDs.isEmpty {
                        Picker("Suggested wiki", selection: Binding(
                            get: { model.selectedWikiID },
                            set: { model.selectWikiID($0) }
                        )) {
                            ForEach(model.availableWikiIDs, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(width: 200)
                        .disabled(model.isRunning)
                    }
                    TextField("Editable wiki ID, e.g. frwiki", text: Binding(get: { model.wikiID }, set: { model.editWikiID($0) }))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180)
                        .disabled(model.isRunning)
                    Button("Find latest ready snapshot") { model.findSnapshot() }
                        .disabled(model.isRunning || model.wikiID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let snapshot = model.snapshot {
                    HStack(spacing: 8) {
                        Label("Ready snapshot: \(snapshot.wikiID) · \(snapshot.date)", systemImage: "checkmark.seal.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.green)
                        Text("SHA256SUMS found · \(snapshot.files.count) XML shard(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Select all") { model.selectAllRemoteFiles() }.disabled(model.isRunning)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(snapshot.files) { file in
                                Toggle(isOn: Binding(
                                    get: { model.selectedRemoteFiles.contains(file.fileName) },
                                    set: { model.setRemoteFile(file.fileName, selected: $0) }
                                )) {
                                    HStack {
                                        Text(file.fileName)
                                            .font(.system(.caption, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(String(file.sha256.prefix(12)) + "…")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .disabled(model.isRunning)
                            }
                        }
                        .padding(5)
                    }
                    .frame(minHeight: 50, maxHeight: 100)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                } else {
                    Text("Choose a country and search. Wikimedia is organized by wiki ID, not country; the suggested ID is editable for multilingual or unmapped countries.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
        }
    }
}

enum DSwikiSourceMode: String, CaseIterable, Identifiable {
    case local
    case wikimedia
    var id: String { rawValue }
    var title: String { self == .local ? "Local files" : "Wikimedia catalogue" }
}

@MainActor
final class ConverterModel: ObservableObject {
    @Published var sourceURL: URL?
    @Published var destinationURL: URL?
    @Published var targetFormat: CompressionFormat = .bzip2
    @Published var comparison: [CompressionComparison]?
    @Published var status = "Ready"
    @Published var logText = ""
    @Published var isBusy = false
    @Published var progress: Double?
    @Published var showError = false
    @Published var errorMessage = ""
    private var operationID = UUID()
    private var cancellation: OperationCancellation?
    private var registryID: UUID?

    var canConvert: Bool { !isBusy && sourceURL != nil && destinationURL != nil }

    func setTargetFormat(_ format: CompressionFormat) {
        guard targetFormat != format else { return }
        targetFormat = format
        guard let destinationURL else { return }
        let newName = baseName(for: destinationURL) + format.suffix
        self.destinationURL = destinationURL.deletingLastPathComponent().appendingPathComponent(newName)
    }

    func chooseSource() {
        let panel = NSOpenPanel()
        panel.title = "Choose an XML file or compressed XML stream"
        panel.prompt = "Use file"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml, UTType(filenameExtension: "gz") ?? .data, UTType(filenameExtension: "bz2") ?? .data]
        if panel.runModal() == .OK, let url = panel.url {
            guard CompressionFormat.detect(url) != nil else { failImmediately("Choose an .xml, .xml.gz or .xml.bz2 file."); return }
            sourceURL = url
            destinationURL = nil
            comparison = nil
            append("Selected: \(url.path)\nDetected format: \(CompressionFormat.detect(url)?.title ?? "Unknown")\n")
        }
    }

    func chooseDestination() {
        guard let sourceURL else { return }
        let panel = NSSavePanel()
        panel.title = "Save converted XML"
        panel.prompt = "Choose output"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.data]
        panel.nameFieldStringValue = baseName(for: sourceURL) + targetFormat.suffix
        if panel.runModal() == .OK, let url = panel.url { destinationURL = url }
    }

    func convert() {
        guard let sourceURL, let destinationURL else { return }
        let format = targetFormat
        let (id, token, registry) = begin("Converting…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try XMLConverterEngine.convert(
                    source: sourceURL, destination: destinationURL, targetFormat: format,
                    onStatus: { value in DispatchQueue.main.async { self?.setStatus(value, id: id) } },
                    onOutput: { text in DispatchQueue.main.async { self?.append(text, id: id) } },
                    cancellation: token,
                    onProgress: { value in DispatchQueue.main.async { self?.setProgress(value, id: id) } }
                )
                DispatchQueue.main.async { self?.finishSuccess("Conversion complete", message: "Output: \(destinationURL.path)\n", id: id, registry: registry) }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func validate() {
        guard let sourceURL else { return }
        let (id, token, registry) = begin("Validating…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let result = try XMLConverterEngine.validateXML(
                    source: sourceURL,
                    onStatus: { value in DispatchQueue.main.async { self?.setStatus(value, id: id) } },
                    onOutput: { text in DispatchQueue.main.async { self?.append(text, id: id) } },
                    cancellation: token,
                    onProgress: { value in DispatchQueue.main.async { self?.setProgress(value, id: id) } }
                )
                DispatchQueue.main.async { self?.finishSuccess("Valid XML", message: "\(result)\n", id: id, registry: registry) }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func compare() {
        guard let sourceURL else { return }
        let (id, token, registry) = begin("Comparing compression…")
        comparison = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let result = try XMLConverterEngine.compare(
                    source: sourceURL,
                    onStatus: { value in DispatchQueue.main.async { self?.setStatus(value, id: id) } },
                    onOutput: { text in DispatchQueue.main.async { self?.append(text, id: id) } },
                    cancellation: token,
                    onProgress: { value in DispatchQueue.main.async { self?.setProgress(value, id: id) } }
                )
                DispatchQueue.main.async {
                    guard let self else { ForegroundTaskRegistry.finish(registry); return }
                    self.comparison = result
                    self.finishSuccess("Comparison complete", message: "Benchmarked plain XML, GZip and BZip2. Timings depend on the Mac and storage.\n", id: id, registry: registry)
                }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func cancel() {
        guard isBusy else { return }
        status = "Cancelling…"
        cancellation?.cancel()
    }

    func clearLog() { logText = "" }

    private func baseName(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".xml.bz2") { return String(url.lastPathComponent.dropLast(8)) }
        if name.hasSuffix(".xml.gz") { return String(url.lastPathComponent.dropLast(7)) }
        if name.hasSuffix(".bz2") || name.hasSuffix(".gzip") || name.hasSuffix(".gz") { return url.deletingPathExtension().lastPathComponent }
        if name.hasSuffix(".xml") { return String(url.lastPathComponent.dropLast(4)) }
        return url.deletingPathExtension().lastPathComponent
    }

    private func begin(_ value: String) -> (UUID, OperationCancellation, UUID) {
        operationID = UUID()
        let token = OperationCancellation()
        cancellation = token
        let registry = ForegroundTaskRegistry.begin(token)
        registryID = registry
        isBusy = true
        progress = nil
        showError = false
        errorMessage = ""
        status = value
        logText = "XML Converter operation started.\n"
        return (operationID, token, registry)
    }

    private func setStatus(_ value: String, id: UUID) { if operationID == id && status != "Cancelling…" { status = value } }
    private func setProgress(_ value: Double?, id: UUID) { if operationID == id { progress = value } }

    private func append(_ value: String, id: UUID? = nil) {
        if let id, operationID != id { return }
        logText += value
        if logText.count > 30_000 { logText = String(logText.suffix(25_000)) }
    }

    private func finishSuccess(_ value: String, message: String, id: UUID, registry: UUID) {
        guard operationID == id else { ForegroundTaskRegistry.finish(registry); return }
        isBusy = false
        progress = 1
        status = value
        append(message, id: id)
        cancellation = nil
        registryID = nil
        ForegroundTaskRegistry.finish(registry)
    }

    private func finish(_ error: Error, id: UUID, registry: UUID) {
        guard operationID == id else { ForegroundTaskRegistry.finish(registry); return }
        isBusy = false
        progress = nil
        cancellation = nil
        registryID = nil
        if error is XMLConverterError, case XMLConverterError.cancelled = error {
            status = "Cancelled"
            append("\nOperation cancelled. Temporary output was removed.\n", id: id)
        } else {
            status = "Operation failed"
            errorMessage = error.localizedDescription
            showError = true
            append("\nERROR: \(error.localizedDescription)\n", id: id)
        }
        ForegroundTaskRegistry.finish(registry)
    }

    private func failImmediately(_ message: String) { errorMessage = message; showError = true }
}

@MainActor
final class DSwikiAddonModel: ObservableObject {
    @Published var sourceMode: DSwikiSourceMode = .local
    @Published var archives: [URL] = []
    @Published var isImporterPresented = false
    @Published var selectedArchive: URL?
    @Published var outputParentURL: URL?
    @Published var mode: DSwikiMergeMode = .completeDumps
    @Published var outputURL: URL?
    @Published var status = "Ready"
    @Published var detail = "Add a .xml.bz2 dump or find a Wikimedia snapshot."
    @Published var logText = ""
    @Published var isRunning = false
    @Published var operationIsBuild = false
    @Published var progress: Double?
    @Published var completed = false
    @Published var showError = false
    @Published var errorMessage = ""
    @Published var countryCode = WikimediaCatalog.countries.first(where: { $0.code == "US" })?.code ?? "US"
    @Published var availableWikiIDs: [String] = []
    @Published var selectedWikiID = ""
    @Published var wikiID = ""
    @Published var snapshot: WikimediaDumpSnapshot?
    @Published var selectedRemoteFiles: Set<String> = []
    private var operationID = UUID()
    private var cancellation: OperationCancellation?

    var canStart: Bool {
        guard !isRunning, outputParentURL != nil else { return false }
        let count: Int
        switch sourceMode {
        case .local: count = archives.count
        case .wikimedia: count = selectedRemoteFiles.count
        }
        return count >= (mode == .orderedFragments ? 2 : 1) && (sourceMode == .local || snapshot != nil)
    }

    func setSourceMode(_ value: DSwikiSourceMode) {
        sourceMode = value
        snapshot = nil
        selectedRemoteFiles = []
        if value == .wikimedia { mode = .completeDumps }
    }

    func setCountryCode(_ value: String) {
        countryCode = value
        availableWikiIDs = []
        selectedWikiID = ""
        wikiID = ""
        snapshot = nil
        selectedRemoteFiles = []
    }

    func editWikiID(_ value: String) {
        wikiID = value
        snapshot = nil
        selectedRemoteFiles = []
    }

    func addArchives(_ urls: [URL]) {
        let valid = urls.filter { $0.lastPathComponent.lowercased().hasSuffix(".xml.bz2") }
        let invalidCount = urls.count - valid.count
        let existing = Set(archives.map { $0.standardizedFileURL.path })
        let additions = valid.filter { !existing.contains($0.standardizedFileURL.path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        archives.append(contentsOf: additions)
        if selectedArchive == nil { selectedArchive = archives.first }
        if outputParentURL == nil, let first = additions.first { outputParentURL = first.deletingLastPathComponent() }
        if !additions.isEmpty { append("Added \(additions.count) local input file(s). Use the arrow buttons to set merge order.\n") }
        if invalidCount > 0 { errorMessage = "\(invalidCount) file(s) were skipped; only .xml.bz2 inputs are supported here."; showError = true }
    }

    func removeSelected() {
        guard let selectedArchive else { return }
        archives.removeAll { $0 == selectedArchive }
        self.selectedArchive = archives.first
    }

    func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard archives.indices.contains(index), archives.indices.contains(target) else { return }
        archives.swapAt(index, target)
        selectedArchive = archives[target]
    }

    func chooseOutputParent() {
        let panel = NSOpenPanel()
        panel.title = "Choose DSwiki build location"
        panel.prompt = "Use this folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { outputParentURL = url }
    }

    func searchCountry() {
        let selectedCountry = countryCode
        let fallbackWikiID = wikiID.trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot = nil
        selectedRemoteFiles = []
        let (id, token, registry) = begin("Searching Wikimedia catalogue…", build: false)
        detail = "Matching country language suggestions to live wiki IDs."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let ids = try WikimediaCatalog.searchCountry(selectedCountry, cancellation: token)
                guard !token.isCancelled else { throw XMLConverterError.cancelled }
                var candidates = ids
                if !fallbackWikiID.isEmpty && !candidates.contains(fallbackWikiID) { candidates.append(fallbackWikiID) }
                var chosen = ""
                var found: WikimediaDumpSnapshot?
                var lastError: Error?
                for candidate in candidates {
                    do {
                        found = try WikimediaCatalog.latestReadySnapshot(wikiID: candidate, cancellation: token)
                        chosen = candidate
                        break
                    } catch {
                        if token.isCancelled { throw XMLConverterError.cancelled }
                        lastError = error
                    }
                }
                if found == nil, !candidates.isEmpty {
                    throw lastError ?? XMLConverterError.message("No ready snapshot was found for the matching wiki IDs.")
                }
                DispatchQueue.main.async {
                    guard let self, self.operationID == id else { ForegroundTaskRegistry.finish(registry); return }
                    self.availableWikiIDs = ids
                    self.selectedWikiID = ids.contains(chosen) ? chosen : ""
                    if !chosen.isEmpty { self.wikiID = chosen }
                    if let found {
                        self.snapshot = found
                        self.selectedRemoteFiles = Set(found.files.map(\.fileName))
                        self.status = "Ready snapshot found"
                        self.detail = "\(found.wikiID) · \(found.date) · \(found.files.count) manifest-listed XML shard(s)."
                        self.append("Found ready Wikimedia snapshot \(found.wikiID)/\(found.date); SHA256SUMS lists \(found.files.count) XML archive(s).\n", id: id)
                    } else {
                        self.snapshot = nil
                        self.status = "No wiki ID suggestion"
                        self.detail = "Edit the wiki ID (for example frwiki) and find a snapshot manually."
                    }
                    self.finishCatalog(registry: registry)
                }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func selectWikiID(_ value: String) {
        selectedWikiID = value
        wikiID = value
        snapshot = nil
        selectedRemoteFiles = []
        if !value.isEmpty { findSnapshot() }
    }

    func findSnapshot() {
        let requestedID = wikiID.trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot = nil
        selectedRemoteFiles = []
        let (id, token, registry) = begin("Finding latest ready snapshot…", build: false)
        detail = "Checking official wiki and snapshot listings for SHA256SUMS."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let found = try WikimediaCatalog.latestReadySnapshot(wikiID: requestedID, cancellation: token)
                DispatchQueue.main.async {
                    guard let self, self.operationID == id else { ForegroundTaskRegistry.finish(registry); return }
                    self.snapshot = found
                    self.selectedWikiID = found.wikiID
                    self.wikiID = found.wikiID
                    self.selectedRemoteFiles = Set(found.files.map(\.fileName))
                    self.status = "Ready snapshot found"
                    self.detail = "\(found.wikiID) · \(found.date) · \(found.files.count) manifest-listed XML shard(s)."
                    self.append("Found ready Wikimedia snapshot \(found.wikiID)/\(found.date); SHA256SUMS lists \(found.files.count) XML archive(s).\n", id: id)
                    self.finishCatalog(registry: registry)
                }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func selectAllRemoteFiles() { selectedRemoteFiles = Set(snapshot?.files.map(\.fileName) ?? []) }

    func setRemoteFile(_ fileName: String, selected: Bool) {
        if selected { selectedRemoteFiles.insert(fileName) } else { selectedRemoteFiles.remove(fileName) }
    }

    func start() {
        guard canStart, let outputParentURL else { return }
        let selectedMode = mode
        let selectedSource: DSwikiInputSource
        switch sourceMode {
        case .local:
            selectedSource = .local(archives)
        case .wikimedia:
            guard let snapshot else { return }
            let chosen = snapshot.files.filter { selectedRemoteFiles.contains($0.fileName) }
            selectedSource = .wikimedia(snapshot: snapshot, files: chosen)
        }
        let (id, token, registry) = begin("Preparing build…", build: true)
        completed = false
        outputURL = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let result = try DSwikiAddonWorkflow.run(
                    source: selectedSource,
                    mode: selectedMode,
                    outputParentURL: outputParentURL,
                    cancellation: token,
                    onLog: { text in DispatchQueue.main.async { self?.append(text, id: id) } },
                    onStatus: { status, detail in DispatchQueue.main.async { self?.update(status, detail: detail, id: id) } },
                    onProgress: { value in DispatchQueue.main.async { self?.setProgress(value, id: id) } }
                )
                DispatchQueue.main.async {
                    guard let self, self.operationID == id else { ForegroundTaskRegistry.finish(registry); return }
                    self.completed = true
                    self.outputURL = result.folderURL
                    self.detail = "\(result.articleCount.formatted()) articles; \(result.databaseFileCount) database file(s) passed BZip2 CRC checks."
                    self.finishSuccess("Build complete", message: "\nBuild folder: \(result.folderURL.path)\n", id: id, registry: registry)
                }
            } catch { DispatchQueue.main.async { self?.finish(error, id: id, registry: registry) } }
        }
    }

    func cancel() {
        guard isRunning else { return }
        status = "Cancelling…"
        cancellation?.cancel()
    }

    func reportImportError(_ error: Error) { errorMessage = error.localizedDescription; showError = true }
    func clearLog() { logText = "" }

    private func begin(_ value: String, build: Bool) -> (UUID, OperationCancellation, UUID) {
        operationID = UUID()
        let token = OperationCancellation()
        cancellation = token
        let registry = ForegroundTaskRegistry.begin(token)
        isRunning = true
        operationIsBuild = build
        progress = nil
        showError = false
        errorMessage = ""
        status = value
        logText = "DSwiki Add-on operation started.\n"
        return (operationID, token, registry)
    }

    private func finishCatalog(registry: UUID) {
        isRunning = false
        operationIsBuild = false
        progress = nil
        cancellation = nil
        ForegroundTaskRegistry.finish(registry)
    }

    private func update(_ value: String, detail: String, id: UUID) {
        guard operationID == id, status != "Cancelling…" else { return }
        status = value
        self.detail = detail
    }

    private func setProgress(_ value: Double?, id: UUID) { if operationID == id { progress = value } }

    private func append(_ value: String, id: UUID? = nil) {
        if let id, operationID != id { return }
        logText += value
        if logText.count > 30_000 { logText = String(logText.suffix(25_000)) }
    }

    private func finishSuccess(_ value: String, message: String, id: UUID, registry: UUID) {
        guard operationID == id else { ForegroundTaskRegistry.finish(registry); return }
        isRunning = false
        operationIsBuild = false
        progress = 1
        status = value
        append(message, id: id)
        cancellation = nil
        ForegroundTaskRegistry.finish(registry)
    }

    private func finish(_ error: Error, id: UUID, registry: UUID) {
        guard operationID == id else { ForegroundTaskRegistry.finish(registry); return }
        isRunning = false
        operationIsBuild = false
        progress = nil
        cancellation = nil
        if error is XMLConverterError, case XMLConverterError.cancelled = error {
            status = "Cancelled"
            detail = "The operation stopped; incomplete temporary files were removed."
            append("\nOperation cancelled.\n", id: id)
        } else {
            status = "Operation failed"
            detail = error.localizedDescription
            errorMessage = error.localizedDescription
            showError = true
            append("\nERROR: \(error.localizedDescription)\n", id: id)
        }
        ForegroundTaskRegistry.finish(registry)
    }
}
