import AVKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

private struct ImportedStill: Transferable {
    let media: StagedMedia
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { Self(media: try StagedMedia(copying: $0.file)) }
    }
}

enum RollGenerator {
    private static let network = URLSession(configuration: .ephemeral, delegate: FixedHost(), delegateQueue: nil)

    static func openAIImage(prompt: String, shape: FrameShape) async throws -> StagedMedia {
        guard let key = try Credentials.read(.openAI), !key.isEmpty else { throw StudioError("Add your OpenAI key in the editor’s AI settings.") }
        let request = try RollRequest.openAIImage(prompt: prompt, shape: shape, key: key)
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StudioError("OpenAI image generation failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)). Check image model access and account credits.")
        }
        let bytes = try RollRequest.openAIResult(data)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file)
        return try StagedMedia(copying: file)
    }

    static func submit(kind: RollKind, prompt: String, shape: FrameShape, key: String) async throws -> FalJob {
        let request = try RollRequest.submit(kind: kind, prompt: prompt, shape: shape, key: key)
        let data = try await execute(request)
        return try JSONDecoder().decode(FalJob.self, from: data)
    }

    private static func call(_ url: URL, method: String = "GET", key: String, body: Data? = nil) async throws -> Data {
        try await execute(RollRequest.queueRequest(url, method: method, key: key, body: body))
    }
    private static func execute(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await network.data(for: request)
        guard let reply = response as? HTTPURLResponse, (200..<300).contains(reply.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw StudioError("Generation service returned HTTP \(code). Check your fal key, available credits, and prompt.")
        }
        return data
    }

    static func cancel(_ job: FalJob, key: String) async throws { _ = try await call(job.cancel_url, method: "PUT", key: key) }

    static func result(_ job: FalJob, kind: RollKind, key: String) async throws -> StagedMedia {
        struct Status: Decodable { let status: String }
        let deadline = Date().addingTimeInterval(900)
        while Date() < deadline {
            try Task.checkCancellation()
            let data = try await call(job.status_url, key: key)
            switch try JSONDecoder().decode(Status.self, from: data).status {
            case "IN_QUEUE", "IN_PROGRESS": try await Task.sleep(for: .seconds(3))
            case "COMPLETED":
                let data = try await call(job.response_url, key: key)
                let remote = try RollRequest.mediaResult(data, kind: kind)
                let (download, response) = try await URLSession.shared.download(from: remote)
                defer { try? FileManager.default.removeItem(at: download) }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw StudioError("Generated media download failed.") }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(kind == .video ? "mp4" : "jpg")
                try FileManager.default.moveItem(at: download, to: temp)
                defer { try? FileManager.default.removeItem(at: temp) }
                return try StagedMedia(copying: temp)
            default: throw StudioError("Generation stopped before a result was available.")
            }
        }
        throw StudioError("The job is still pending. Check the same job again.")
    }
}

struct CutawayStudio: View {
    private let pendingKey: String
    let cue: Subtitle
    let shape: FrameShape
    let attach: (StagedMedia, RollKind, @escaping () -> Void) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var files = false
    @State private var kind = RollKind.image
    @State private var useOpenAI = false
    private var openAI: Bool { kind == .image && useOpenAI }
    @State private var prompt: String
    @State private var key = ""
    @State private var job: FalJob?
    @State private var cancelling = false
    @State private var busy = false
    @State private var status = ""
    @State private var candidate: StagedMedia?
    @State private var candidateKind = RollKind.image
    @State private var still: UIImage?
    @State private var player: AVPlayer?
    @State private var task: Task<Void, Never>?
    init(cutID: UUID, clipID: UUID, cue: Subtitle, shape: FrameShape, attach: @escaping (StagedMedia, RollKind, @escaping () -> Void) -> Void) {
        pendingKey = "fal.roll." + [cutID, clipID, cue.id].map(\.uuidString).joined(separator: ".")
        self.cue = cue; self.shape = shape; self.attach = attach; _prompt = State(initialValue: cue.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Spoken phrase") { Text(cue.text) }
                Section("Use your media") {
                    PhotosPicker("Choose from Photos", selection: $item, matching: .any(of: [.images, .videos]))
                    Button("Import from Files") { files = true }
                }.disabled(busy || job != nil)
                Section {
                    Picker("Generate", selection: $kind) { Text("Image").tag(RollKind.image); Text("5-second video").tag(RollKind.video) }
                    TextField("Describe the shot", text: $prompt, axis: .vertical).lineLimit(2...5)
                    if kind == .image { Picker("Provider", selection: $useOpenAI) { Text("fal").tag(false); Text("OpenAI").tag(true) } }
                    if job == nil {
                        Button(openAI ? "Generate with OpenAI" : "Generate with fal") { generate() }.disabled((!openAI && key.isEmpty) || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.count > 1500)
                    }
                } header: { Text("AI B-roll") } footer: { Text(openAI ? "Uses the OpenAI key in your AI settings. The shot description is sent to OpenAI and billed to your account." : "Generation sends the shot description to fal and uses your fal account credits. Your key is stored in the device Keychain.") }
                .disabled(busy || job != nil)
                if !openAI {
                    Section("fal account") {
                        SecureField("fal API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !key.isEmpty {
                            Button("Remove saved fal key") {
                                do { try DeviceSecret.remove("fal", service: "TakeOne.MediaAI"); key = "" }
                                catch { status = error.localizedDescription }
                            }
                        }
                    }.disabled(busy || cancelling)
                }
                if let job {
                    if candidate == nil {
                        if !busy { Button("Check existing job") { generate() }.disabled(key.isEmpty || cancelling) }
                        Button("Cancel generation", role: .destructive) { cancel(job) }.disabled(cancelling || key.isEmpty)
                    }
                    if !busy {
                        Button("Forget job on this phone") { discardPreview(); clearJob(job) }.disabled(cancelling)
                    }
                }
                if busy || cancelling { ProgressView() }
                if !status.isEmpty { Text(status) }
                if let candidate {
                    Section("Preview") {
                        if let player { VideoPlayer(player: player).frame(height: 180) }
                        else if let still { Image(uiImage: still).resizable().scaledToFit().frame(maxHeight: 180) }
                        Button("Use for this phrase") {
                            let receipt = job, storageKey = pendingKey
                            player?.pause()
                            attach(candidate, candidateKind) {
                                if let receipt { PendingRoll.clear(storageKey, matching: receipt) }
                            }
                            dismiss()
                        }.disabled(busy || cancelling)
                    }
                }
            }.navigationTitle("B-roll").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() }.disabled(cancelling || (busy && job == nil)) }
        }.interactiveDismissDisabled(cancelling || (busy && job == nil))
        .onAppear {
            do {
                key = try DeviceSecret.read("fal", service: "TakeOne.MediaAI") ?? ""
                useOpenAI = (try Credentials.read(.openAI)) != nil
                if let pending = try PendingRoll.read(pendingKey) {
                    useOpenAI = false; job = pending.job; kind = pending.kind; prompt = pending.prompt
                    status = "A generation job is saved for this phrase."
                }
            } catch { status = error.localizedDescription }
        }
        .onDisappear { task?.cancel(); player?.pause() }
        .fileImporter(isPresented: $files, allowedContentTypes: [.image, .movie]) { result in
            guard case .success(let url) = result else { return }
            run {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try await preview(StagedMedia(copying: url))
            }
        }
        .onChange(of: item) { _, selection in
            guard let selection else { return }
            run {
                defer { item = nil }
                if selection.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }),
                   let movie = try await selection.loadTransferable(type: ImportedMovie.self) { try await preview(movie.staged) }
                else if let still = try await selection.loadTransferable(type: ImportedStill.self) { try await preview(still.media) }
                else { throw StudioError("The selected media could not be opened.") }
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !cancelling else { return }
        busy = true; status = ""
        task = Task { @MainActor in
            defer { busy = false }
            do { try await action() } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func discardPreview() {
        player?.pause(); player = nil; still = nil; candidate = nil
    }
    private func clearJob(_ receipt: FalJob) {
        PendingRoll.clear(pendingKey, matching: receipt)
        job = nil
    }
    private func cancel(_ receipt: FalJob) {
        guard !cancelling else { return }
        cancelling = true
        let polling = task
        polling?.cancel()
        task = Task { @MainActor in
            defer { cancelling = false }
            await polling?.value
            do {
                try await RollGenerator.cancel(receipt, key: key)
                discardPreview(); clearJob(receipt); status = "Cancellation requested."
            } catch { status = error.localizedDescription }
        }
    }
    private func generate() {
        run {
            discardPreview()
            if openAI {
                status = "Creating your image…"
                let media = try await RollGenerator.openAIImage(prompt: prompt, shape: shape)
                try await preview(media); status = ""; return
            }
            try DeviceSecret.save(key, for: "fal", service: "TakeOne.MediaAI")
            let pending: FalJob
            if let job { pending = job } else {
                pending = try await RollGenerator.submit(kind: kind, prompt: prompt, shape: shape, key: key)
                let saved = PendingRoll(job: pending, kind: kind, prompt: prompt)
                try saved.store(pendingKey)
                job = pending
            }
            status = "Waiting for your shot…"
            let media = try await RollGenerator.result(pending, kind: kind, key: key)
            try await preview(media)
            status = ""
        }
    }
    private func preview(_ media: StagedMedia) async throws {
        try Task.checkCancellation()
        if let source = CGImageSourceCreateWithURL(media.url as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 800] as CFDictionary) {
            player?.pause(); player = nil; still = UIImage(cgImage: cg); candidateKind = .image
        } else {
            _ = try await inspectMovie(media.url)
            try Task.checkCancellation()
            let next = AVPlayer(url: media.url); next.isMuted = true
            player?.pause(); player = next; still = nil; candidateKind = .video
        }
        candidate = media
    }
}
