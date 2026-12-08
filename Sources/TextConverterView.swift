import AppKit
import SwiftUI

struct ConverterTab: View {
    @ObservedObject var model: TextConverterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "doc.zipper").font(.system(size: 30)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("XML Converter").font(.title2.bold())
                    Text("Convert and compare compression for XML and common text files.").foregroundStyle(.secondary)
                }
                Spacer()
            }
            GroupBox("File") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.sourceURL?.lastPathComponent ?? "Choose a file").font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        if let detected = model.sourceURL.flatMap(DetectedTextFile.detect) {
                            Text("\(detected.documentType.title) · \(detected.codec.title)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Choose file…", action: model.chooseSource).disabled(model.isBusy)
                }.padding(.vertical, 2)
            }
            GroupBox("Output") {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Compression")
                        Picker("Compression", selection: Binding(get: { model.targetCodec }, set: { model.setTargetCodec($0) })) {
                            ForEach(ConverterCodec.allCases) { codec in Text(codec.title).tag(codec) }
                        }.frame(width: 230).disabled(model.isBusy || model.sourceURL == nil)
                        Spacer()
                        Button("Save as…", action: model.chooseDestination).disabled(model.isBusy || model.sourceURL == nil)
                    }
                    Text(model.targetCodec.compatibility).font(.caption).foregroundStyle(.secondary)
                    if let destination = model.destinationURL {
                        Text(destination.path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                }.padding(.vertical, 2)
            }
            HStack(spacing: 8) {
                Button { model.convert() } label: { Label("Convert", systemImage: "arrow.triangle.2.circlepath") }.buttonStyle(.borderedProminent).disabled(!model.canConvert)
                Button("Validate", systemImage: "checkmark.seal", action: model.validate).disabled(model.isBusy || model.sourceURL == nil)
                Button("Compare", systemImage: "chart.bar.xaxis", action: model.compare).disabled(model.isBusy || model.sourceURL == nil)
                Spacer()
                Button("Clear log", action: model.clearLog).buttonStyle(.borderless).disabled(model.isBusy)
            }
            OperationProgress(isActive: model.isBusy, progress: model.progress, status: model.status, onCancel: model.cancel)
            if let results = model.comparison, let originalBytes = results.first(where: { $0.format == .plain })?.bytes {
                GroupBox("Compression comparison") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(results) { result in
                            HStack {
                                Text(result.format.title).frame(width: 150, alignment: .leading)
                                Text(XMLConverterEngine.byteString(result.bytes)).font(.system(.caption, design: .monospaced)).frame(width: 100, alignment: .trailing)
                                Text(comparisonText(result, rawBytes: originalBytes)).frame(width: 105, alignment: .trailing)
                                Text(result.elapsedSeconds > 0 ? String(format: "%.2f s", result.elapsedSeconds) : "baseline").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Spacer()
                                Text(result.format.compatibility).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }.padding(.vertical, 2)
                }
            }
            Text("Activity").font(.headline)
            ScrollView {
                Text(model.logText.isEmpty ? "XML, TXT, Markdown, JSON, HTML, CSV and LOG · plain, GZip, BZip2 and single-file ZIP." : model.logText)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(model.logText.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2))).frame(minHeight: 130)
        }
        .alert("XML Converter", isPresented: $model.showError) {
            Button("OK", role: .cancel) { }
        } message: { Text(model.errorMessage) }
    }

    private func comparisonText(_ result: TextCompressionComparison, rawBytes: Int64) -> String {
        guard result.format != .plain else { return "baseline" }
        let difference = result.reduction(from: rawBytes)
        return difference >= 0 ? String(format: "%.1f%% smaller", difference) : String(format: "%.1f%% larger", -difference)
    }
}
