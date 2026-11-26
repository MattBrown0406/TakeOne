import SwiftUI
import AVFoundation
import Photos

struct ShareActivity: UIViewControllerRepresentable {
    let urls: [URL]
    let copy: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        var items: [Any] = urls
        if !copy.isEmpty { items.append(copy) }
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ view: UIActivityViewController, context: Context) {}
}

private final class RenderDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    deinit { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class ExportJob: ObservableObject {
    @Published var progress: Float = 0
    @Published var busy = false
    @Published var outputs: [FrameShape: URL] = [:]
    @Published var rendering: FrameShape?
    @Published var error: String?
    private let directory = RenderDirectory()
    private var session: AVAssetExportSession?
    private var task: Task<Void, Never>?
    func start(_ cut: Cut, shapes: [FrameShape]) {
        let pending = shapes.filter { outputs[$0] == nil }
        guard !busy, !pending.isEmpty else { return }
        busy = true; progress = 0; error = nil
        task = Task {
            defer { busy = false; rendering = nil; session = nil }
            do {
                for (i, shape) in pending.enumerated() {
                    try Task.checkCancellation()
                    rendering = shape
                    var variant = cut; variant.shape = shape
                    let timeline = try await Timeline.build(variant)
                    try Task.checkCancellation()
                    guard let exporter = AVAssetExportSession(asset: timeline.asset, presetName: AVAssetExportPresetHighestQuality),
                          exporter.supportedFileTypes.contains(.mp4) else { throw StudioError("MP4 export is unavailable on this device.") }
                    let folder = directory.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appendingPathComponent(cut.exportFileName(for: shape))
                    exporter.videoComposition = timeline.video; exporter.audioMix = timeline.mix
                    exporter.outputURL = file; exporter.outputFileType = .mp4; exporter.shouldOptimizeForNetworkUse = true
                    session = exporter
                    let meter = Task {
                        while !Task.isCancelled {
                            progress = (Float(i) + exporter.progress) / Float(pending.count)
                            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                        }
                    }
                    await exporter.export(); meter.cancel()
                    guard !Task.isCancelled, exporter.status == .completed else {
                        try? FileManager.default.removeItem(at: folder)
                        try Task.checkCancellation()
                        throw exporter.error ?? StudioError("The export did not complete.")
                    }
                    outputs[shape] = file
                }
                progress = 1
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func cancel() { task?.cancel(); session?.cancelExport() }
}

struct ExportSheet: View {
    let cut: Cut
    @Environment(\.dismiss) var dismiss
    @StateObject private var job = ExportJob()
    @State private var selected: Set<FrameShape>
    @State private var share = false
    @State private var cloud = false
    @State private var saved = Set<URL>()
    @State private var saving = false
    init(cut: Cut) { self.cut = cut; _selected = State(initialValue: [cut.shape]) }
    private var shapes: [FrameShape] { FrameShape.allCases.filter { selected.contains($0) } }
    private var urls: [URL] { shapes.compactMap { job.outputs[$0] } }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        if let clip = cut.clips.first { Thumbnail(file: clip.file, time: clip.start).frame(width: 72, height: 82).clipShape(RoundedRectangle(cornerRadius: 11)) }
                        VStack(alignment: .leading) {
                            Text(cut.name).font(.headline); Text("\(cut.definition.rawValue) · 30 fps · MP4")
                            Text(clockText(cut.duration, precise: true)).font(.caption.monospacedDigit())
                        }
                    }
                }
                Section("Export formats") {
                    ForEach(FrameShape.allCases) { shape in
                        Toggle(isOn: Binding(get: { selected.contains(shape) }, set: { if $0 { selected.insert(shape) } else { selected.remove(shape) } })) {
                            Label(shape.rawValue + (job.outputs[shape] == nil ? "" : " · Ready"), systemImage: shape.symbol)
                        }
                    }
                }.disabled(job.busy || saving)
                if let post = cut.postCopy, !post.isEmpty {
                    Section("Post caption & hashtags") {
                        Text(post).textSelection(.enabled)
                        Button("Copy caption & hashtags") { UIPasteboard.general.string = post }
                    }
                }
                Section {
                    if job.busy {
                        Text("Rendering " + (job.rendering?.rawValue ?? "") + " · \(Int(job.progress * 100))%")
                        ProgressView(value: Double(job.progress))
                        Button("Cancel export") { job.cancel() }
                    } else {
                        if shapes.contains(where: { job.outputs[$0] == nil }) {
                            Button("Render selected formats") { job.start(cut, shapes: shapes) }
                        }
                        if !urls.isEmpty {
                            Button("Save finished project to cloud") { cloud = true }
                                .disabled(urls.count != shapes.count)
                            Button("Share rendered video" + (urls.count > 1 ? "s" : "")) { share = true }
                            Button(urls.allSatisfy(saved.contains) ? "Saved to Photos" : "Save rendered videos to Photos") { Task { await save() } }
                                .disabled(saving || urls.allSatisfy(saved.contains))
                        }
                    }
                    if let error = job.error { Text(error).foregroundStyle(Color.coral) }
                } footer: { Text("Some social apps accept only the video. Copy your caption and hashtags to paste into the post.") }
            }.navigationTitle("Export cut").toolbar { Button("Done") { dismiss() }.disabled(job.busy || saving) }
        }.presentationDetents([.medium, .large]).interactiveDismissDisabled(job.busy || saving)
        .sheet(isPresented: $cloud) { CloudProjectsView(cut: cut, renders: job.outputs.filter { selected.contains($0.key) }) }
        .sheet(isPresented: $share) { ShareActivity(urls: urls, copy: cut.postCopy ?? "") }
    }
    @MainActor private func save() async {
        saving = true; defer { saving = false }
        let pending = urls.filter { !saved.contains($0) }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { job.error = "Enable Photos access in Settings or use Share."; return }
        do {
            try await PHPhotoLibrary.shared().performChanges { for url in pending { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) } }
            saved.formUnion(pending); job.error = nil
        } catch { job.error = error.localizedDescription }
    }
}
