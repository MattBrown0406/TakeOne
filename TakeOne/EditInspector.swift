import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import AVFoundation

struct EditInspector: View {
    @Environment(\.dismiss) var dismiss
    @State private var draft: Cut
    let index: Int
    let tool: EditTool
    @EnvironmentObject private var library: Library
    let apply: (Cut) -> Bool
    @State private var importing = false
    @State private var error: String?
    @State private var trimEndPreview = false
    @State private var tracking = false
    @State private var pendingMusic: StagedMedia?
    @State private var importTask: Task<Void, Never>?
    @State private var musicBusy = false
    init(initial: Cut, index: Int, tool: EditTool, apply: @escaping (Cut) -> Bool) {
        _draft = State(initialValue: initial); self.index = index; self.tool = tool; self.apply = apply
    }
    private var clip: Segment { draft.clips[index] }
    private var join: Join { clip.join ?? Join() }
    private func binding<T>(_ path: WritableKeyPath<Segment, T>) -> Binding<T> {
        Binding(get: { draft.clips[index][keyPath: path] }, set: { draft.clips[index][keyPath: path] = $0 })
    }
    private func joinBinding<T>(_ path: WritableKeyPath<Join, T>) -> Binding<T> {
        Binding(get: { join[keyPath: path] }, set: { var edit = join; edit[keyPath: path] = $0; draft.clips[index].join = edit })
    }
    private func framingBinding(_ path: WritableKeyPath<Framing, Double>) -> Binding<Double> {
        Binding(get: { clip.framing(for: draft.shape)[keyPath: path] }, set: { value in
            var framing = clip.framing(for: draft.shape); framing[keyPath: path] = value
            var formats = clip.formats ?? [:]; formats[draft.shape.rawValue] = framing; draft.clips[index].formats = formats
        })
    }
    private var minimumTrim: Double { min(0.1, clip.end - clip.start) }
    @ViewBuilder private var trimControls: some View {
        Section("Source range") {
            ValueSlider(title: "In point", value: binding(\.start), range: 0...max(0, clip.end - minimumTrim), step: 0.01, display: clockText(clip.start, precise: true))
                .onChange(of: clip.start) { _, _ in trimEndPreview = false }
            ValueSlider(title: "Out point", value: binding(\.end), range: min(clip.sourceDuration, clip.start + minimumTrim)...clip.sourceDuration, step: 0.01, display: clockText(clip.end, precise: true))
                .onChange(of: clip.end) { _, _ in trimEndPreview = true }
            Button("Restore full clip") { draft.clips[index].start = 0; draft.clips[index].end = clip.sourceDuration }
        }
        Section("Playback") {
            Picker("Speed", selection: binding(\.rate)) { ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Double], id: \.self) { Text("\($0.formatted())×").tag($0) } }
            LabeledContent("Edited duration", value: clockText(clip.duration, precise: true))
        }
    }
    @ViewBuilder private var transitionControls: some View {
        Section("Clip \(index + 1) → Clip \(index + 2)") {
            ForEach(TransitionStyle.allCases) { style in
                Button { var edit = join; edit.style = style; draft.clips[index].join = edit } label: {
                    HStack {
                        Image(systemName: symbol(style)).frame(width: 30)
                        Text(style.rawValue); Spacer()
                        if join.style == style { Image(systemName: "checkmark").foregroundStyle(Color.lime) }
                    }.foregroundStyle(.white)
                }
            }
        }
        if join.style != .cut {
            Section {
                ValueSlider(title: "Duration", value: joinBinding(\.seconds), range: 0.1...2, step: 0.05, display: String(format: "%.2f s", join.seconds))
            } footer: {
                let actual = draft.overlap(after: index)
                Text(actual + 0.001 < join.seconds ? String(format: "This cut allows %.2f s of overlap at the current clip lengths.", actual) : "Both clips’ audio fades across the transition.")
            }
        }
    }
    @ViewBuilder private var gradeControls: some View {
        Section("Color") {
            Picker("Look", selection: binding(\.grade.look)) { ForEach(Look.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
            ValueSlider(title: "Exposure", value: binding(\.grade.exposure), range: -2...2, step: 0.05, display: String(format: "%+.2f EV", clip.grade.exposure))
        }
        Section("Subject separation") {
            ValueSlider(title: "Portrait blur", value: binding(\.grade.blur), range: 0...1, display: "\(Int(clip.grade.blur * 100))%")
        }
    }
    @ViewBuilder private var titleControls: some View {
        Section("On-screen text") {
            TextField("Add a title or caption", text: binding(\.caption), axis: .vertical).lineLimit(2...6)
        }
        Section { Text("Text appears in the lower third for this clip. Split the clip to change when the caption appears.").font(.footnote).foregroundStyle(.secondary) }
    }
    @ViewBuilder private var soundControls: some View {
        Section("Selected clip") { ValueSlider(title: "Original audio", value: binding(\.volume), range: 0...1, display: "\(Int(clip.volume * 100))%") }
        Section {
            if let name = draft.musicName {
                LabeledContent("File", value: name)
                ValueSlider(title: "Music volume", value: $draft.musicVolume, range: 0...1, display: "\(Int(draft.musicVolume * 100))%")
                Button("Remove music", role: .destructive) { draft.music = nil; draft.musicName = nil; pendingMusic = nil }
            }
            Button { importing = true } label: { Label(draft.music == nil ? "Add audio from Files" : "Replace audio", systemImage: "music.note") }
                .disabled(musicBusy)
            if musicBusy { ProgressView("Loading audio") }
        } header: { Text("Soundtrack") } footer: { Text("The soundtrack starts with the first clip and loops to the end of the cut.") }
    }
    @ViewBuilder private var formatControls: some View {
        Section("Frame") {
            Picker("Canvas", selection: $draft.shape) { ForEach(FrameShape.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) } }.pickerStyle(.segmented)
            ValueSlider(title: "Zoom", value: framingBinding(\.zoom), range: 1...3, display: String(format: "%.2f×", clip.framing(for: draft.shape).zoom))
            ValueSlider(title: "Horizontal position", value: framingBinding(\.horizontal), range: -1...1, display: "\(Int((clip.framing(for: draft.shape).horizontal) * 100))%")
            ValueSlider(title: "Vertical position", value: framingBinding(\.vertical), range: -1...1, display: "\(Int((clip.framing(for: draft.shape).vertical) * 100))%")
            Button(tracking ? "Finding faces…" : "Track face for this format") {
                let target = draft.shape
                tracking = true
                Task {
                    defer { tracking = false }
                    do {
                        let path = try await ContentAnalysis.facePath(clip)
                        guard !path.isEmpty else { throw StudioError("No face was detected. Use the position controls to frame the clip.") }
                        var paths = clip.facePaths ?? [:]; paths[target.rawValue] = path; draft.clips[index].facePaths = paths
                    } catch { self.error = error.localizedDescription }
                }
            }.disabled(tracking)
            Button("Reset this format") {
                var formats = clip.formats ?? [:]; formats[draft.shape.rawValue] = Framing(); draft.clips[index].formats = formats
                draft.clips[index].facePaths?[draft.shape.rawValue] = nil
            }
        }
        Section("Export quality") {
            Picker("Resolution", selection: $draft.definition) { ForEach(Definition.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            LabeledContent("Frame rate", value: "30 fps")
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                if [.trim, .format, .grade, .title].contains(tool) {
                    InspectorStill(clip: clip, shape: draft.shape, time: trimEndPreview ? max(clip.start, clip.end - 1.0 / 30) : clip.start)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.black)
                }
                switch tool {
                case .trim: trimControls
                case .join: transitionControls
                case .grade: gradeControls
                case .title: titleControls
                case .sound: soundControls
                case .format: formatControls
                }
            }.navigationTitle(tool == .join ? "Transition" : tool.rawValue)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(tool == .join ? "Apply & play" : "Apply") {
                        if apply(draft) { pendingMusic?.keep(); dismiss() }
                        else { error = library.error }
                    }.disabled(musicBusy || tracking) }
                }
        }.presentationDetents([.medium, .large])
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
                do {
                    let url = try result.get()
                    importTask?.cancel()
                    importTask = Task { await loadAudio(url) }
                } catch { self.error = error.localizedDescription }
            }
            .onDisappear { importTask?.cancel() }
            .alert("Editor", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }
    private func symbol(_ style: TransitionStyle) -> String {
        switch style { case .cut: return "line.diagonal"; case .dissolve: return "circle.lefthalf.filled"; case .dip: return "circle.fill"; case .wipe: return "arrow.right.to.line" }
    }
    @MainActor private func loadAudio(_ url: URL) async {
        musicBusy = true; defer { musicBusy = false }
        do {
            let dest = try await Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let asset = AVURLAsset(url: url)
                guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
                      try await audio.load(.timeRange).duration.seconds > 0 else { throw StudioError("Choose a file with an audio track.") }
                return try StagedMedia(copying: url)
            }.value
            try Task.checkCancellation()
            pendingMusic = dest; draft.music = dest.url.lastPathComponent; draft.musicName = url.lastPathComponent
        } catch { self.error = error.localizedDescription }
    }
}

struct AddClipSheet: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    let add: (Segment) -> Bool
    @State private var item: PhotosPickerItem?
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $item, matching: .videos) { Label("Import from Photos", systemImage: "photo.on.rectangle") }.disabled(loading)
                    if loading { ProgressView("Importing…") }
                }
                ForEach(library.catalog.cuts) { cut in
                    Section(cut.name) {
                        ForEach(Array(cut.clips.enumerated()), id: \.element.id) { index, clip in
                            Button { if add(clip) { dismiss() } else { error = library.error } } label: {
                                HStack {
                                    Thumbnail(file: clip.file, time: clip.start).frame(width: 58, height: 45).clipShape(RoundedRectangle(cornerRadius: 7))
                                    Text("Clip \(index + 1)"); Spacer(); Text(clockText(clip.duration, precise: true)).foregroundStyle(.secondary)
                                }
                            }.disabled(loading)
                        }
                    }
                }
            }.navigationTitle("Add clip").toolbar { Button("Close") { dismiss() } }
        }.task(id: item) {
            guard let item else { return }; loading = true
            defer { loading = false; self.item = nil }
            do {
                guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else { throw StudioError("Could not load the selected video.") }
                let (clip, _, _) = try await inspectMovie(movie.url)
                try Task.checkCancellation()
                if add(clip) { movie.staged.keep(); dismiss() } else { error = library.error }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }.alert("Import", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }
}

struct InspectorStill: View {
    let clip: Segment
    let shape: FrameShape
    let time: Double
    var guide = "Off"
    @State private var frame: CGImage?
    private struct Request: Equatable {
        var file: String
        var time: Double
        var shape: FrameShape
        var grade: Grade
        var framing: Framing
        var caption: String
        var cue: Subtitle?
        var styling: SubtitleStyle
        var path: [FaceSample]?
    }
    var body: some View {
        let request = Request(file: clip.file, time: time, shape: shape, grade: clip.grade, framing: clip.framing(for: shape), caption: clip.caption, cue: clip.visibleSubtitles.first { $0.start <= time && time < $0.end }, styling: clip.subtitleStyle ?? SubtitleStyle(), path: clip.facePaths?[shape.rawValue])
        ZStack {
            Color.black
            if let frame { Image(decorative: frame, scale: 1).resizable().scaledToFit().overlay {
                if guide != "Off" {
                    GeometryReader { geo in
                        VStack(spacing: 0) {
                            Rectangle().fill(.black.opacity(0.35)).frame(height: geo.size.height * 0.09)
                            HStack { Spacer(); Rectangle().fill(.black.opacity(0.35)).frame(width: geo.size.width * (guide == "Facebook" ? 0.10 : 0.17)) }
                            Rectangle().fill(.black.opacity(0.35)).frame(height: geo.size.height * (guide == "TikTok" ? 0.23 : 0.19))
                        }
                    }.allowsHitTesting(false)
                }
            } }
            else { Image(systemName: "film").foregroundStyle(Color.muted) }
        }.frame(height: 155).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 9))
        .task(id: request) {
            do {
                try await Task.sleep(for: .milliseconds(100))
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: Vault.url(request.file)))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 640, height: 640)
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
                let track = try await generator.asset.loadTracks(withMediaType: .video).first
                let start = try await track?.load(.timeRange).start ?? .zero
                let source = try await generator.image(at: CMTimeAdd(start, mediaTime(request.time))).image
                try Task.checkCancellation()
                let rendered = await Task.detached(priority: .userInitiated) {
                    let size = request.shape.size(.hd)
                    let bounds = CGRect(origin: .zero, size: CGSize(width: size.width / 3, height: size.height / 3))
                    let input = CIImage(cgImage: source)
                    let tracked = Framing.tracked(request.framing, path: request.path, time: request.time, image: input.extent.size, canvas: bounds.size)
                    let cropped = FrameLayer.crop(input, to: bounds, framing: tracked)
                    let graded = FrameRenderer().apply(request.grade, to: cropped)
                    let titled = FrameLayer.caption(request.caption, size: bounds.size)?.composited(over: graded) ?? graded
                    let result = FrameLayer.caption(request.cue?.displayText ?? "", size: bounds.size, styling: request.styling, highlight: request.styling.highlightWords == true ? request.cue?.highlightedRange(at: request.time) : nil)?.composited(over: titled) ?? titled
                    return FrameRenderer.context.createCGImage(result, from: bounds)
                }.value
                try Task.checkCancellation()
                frame = rendered
            } catch { if !Task.isCancelled { frame = nil } }
        }
    }
}
