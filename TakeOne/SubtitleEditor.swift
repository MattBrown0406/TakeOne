import SwiftUI
import AVFoundation
import AVKit
import UniformTypeIdentifiers

struct SubtitleEditor: View {
    let original: Cut
    let index: Int
    @EnvironmentObject private var library: Library
    let apply: (Cut, Double?) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var clip: Segment
    @State private var time: Double
    @State private var cue: Subtitle?
    @State private var rollCue: Subtitle?
    @State private var rollMedia: [(media: StagedMedia, didSave: () -> Void)] = []
    @State private var retake: Subtitle?
    @State private var review: Cut?
    @State private var finishedRetake: (Subtitle, URL)?
    @State private var stagedFile: URL?
    @State private var reviewTime = 0.0
    @State private var guide = "Off"
    @State private var busy = false
    @State private var message = ""
    @State private var confirm = false
    @State private var job: Task<Void, Never>?
    init(cut: Cut, index: Int, playhead: Double, apply: @escaping (Cut, Double?) -> Bool) {
        original = cut; self.index = index; self.apply = apply
        let clip = cut.clips[index]
        _clip = State(initialValue: clip)
        _time = State(initialValue: max(clip.start, min(clip.end - 0.01, clip.start + (playhead - cut.offset(of: clip.id)) * clip.rate)))
    }
    private var appearance: SubtitleStyle { clip.subtitleAppearance(brand: original.brand, shape: original.shape) }
    private var styledClip: Segment {
        var result = clip; result.subtitleStyle = appearance; return result
    }
    private func style<T>(_ path: WritableKeyPath<SubtitleStyle, T>) -> Binding<T> {
        Binding(get: { appearance[keyPath: path] }, set: { value in
            var s = clip.subtitleStyle ?? SubtitleStyle(); s[keyPath: path] = value; clip.subtitleStyle = s
            if original.brand != nil {
                var custom = clip.brandOverrides ?? BrandSubtitleOverrides()
                if path == \SubtitleStyle.font { custom.font = s.font }
                if path == \SubtitleStyle.rgb { custom.rgb = s.rgb }
                if path == \SubtitleStyle.baseline { custom.heights[original.shape.rawValue] = s.baseline }
                clip.brandOverrides = custom
            }
        })
    }
    private var color: Binding<Color> {
        Binding(get: {
            let n = appearance.rgb
            return Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
        }, set: { c in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            if UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a) {
                style(\.rgb).wrappedValue = Int((r * 255).rounded()) << 16 | Int((g * 255).rounded()) << 8 | Int((b * 255).rounded())
            }
        })
    }
    var body: some View {
        let visible = clip.visibleSubtitles
        NavigationStack {
            Form {
                Section {
                    InspectorStill(clip: styledClip, shape: original.shape, time: time, guide: guide).listRowInsets(EdgeInsets())
                    Slider(value: $time, in: clip.start...clip.end).accessibilityLabel("Subtitle preview time")
                    Picker("Safe-area guide", selection: $guide) { ForEach(["Off", "Reels", "TikTok", "Facebook"], id: \.self) { Text($0) } }
                } footer: { if guide != "Off" { Text("Shading approximates app controls and appears only in this preview.") } }
                Section("Subtitle style") {
                    Toggle("Highlight spoken word", isOn: Binding(get: { appearance.highlightWords == true }, set: { style(\.highlightWords).wrappedValue = $0 }))
                    Picker("Font", selection: style(\.font)) { ForEach(SubtitleFont.allCases, id: \.self) { Text($0.rawValue) } }
                    ColorPicker("Text color", selection: color, supportsOpacity: false)
                    ValueSlider(title: "Size", value: style(\.scale), range: 0.7...1.8, display: String(format: "%.0f%%", appearance.scale * 100))
                    ValueSlider(title: "Height above bottom", value: style(\.baseline), range: 0.04...0.76, display: String(format: "%.0f%%", appearance.baseline * 100))
                }
                Section("Transcript") {
                    Button("Transcribe clip on device") {
                        if clip.visibleSubtitles.isEmpty { transcribe() } else { confirm = true }
                    }.disabled(busy)
                    Button("Add subtitle at playhead") { newCue() }.disabled(busy)
                    if busy { HStack { ProgressView(); Text("Transcribing…"); Spacer(); Button("Cancel") { job?.cancel() } } }
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(Color.muted) }
                    ForEach(Array(visible.enumerated()), id: \.element.id) { i, item in
                        if i > 0 {
                            let previous = visible[i - 1]
                            if item.start - previous.end > 0.75 {
                                Button("Shorten \(String(format: "%.1f", item.start - previous.end)) s pause") {
                                    propose(previous.end + 0.16, item.start - 0.12, replacement: nil)
                                }.font(.caption)
                            }
                        }
                        HStack {
                            Button { time = max(clip.start, item.start); cue = item } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(clockText(max(clip.start, item.start), precise: true)).font(.caption.monospacedDigit()).foregroundStyle(Color.lime)
                                    Text(item.text).foregroundStyle(.primary)
                                }
                            }
                            Spacer()
                            Menu {
                                Button("Edit subtitle") { time = max(clip.start, item.start); cue = item }
                                Button("Add or replace B-roll") { rollCue = item }
                                if (clip.cutaways ?? []).contains(where: { $0.start < item.end && $0.end > item.start }) {
                                    Button("Remove B-roll") { clip.cutaways?.removeAll { $0.start < item.end && $0.end > item.start } }
                                }
                                Button("Record this line again") {
                                    if UIImagePickerController.isSourceTypeAvailable(.camera) { retake = item }
                                    else { message = "Retakes need an iPhone camera." }
                                }
                                Button("Cut this phrase from video") { propose(item.start, item.end, replacement: nil) }
                                Button("Delete subtitle only", role: .destructive) { clip.subtitles?.removeAll { $0.id == item.id } }
                            } label: { Image(systemName: "ellipsis.circle").frame(width: 36, height: 36) }.accessibilityLabel("Phrase actions")
                        }.disabled(busy)
                    }
                }
            }.navigationTitle("Subtitles & transcript").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Apply") {
                        var draft = original; draft.clips[index] = clip
                        if apply(draft, nil) { keepRolls(in: draft); dismiss() } else { message = library.error ?? "Could not save subtitles." }
                    }.disabled(busy) }
                }
        }.onDisappear { job?.cancel() }
        .confirmationDialog("Replace this clip’s visible subtitles with a new transcript?", isPresented: $confirm) { Button("Transcribe again") { transcribe() } }
        .sheet(item: $rollCue) { line in
            CutawayStudio(cutID: original.id, clipID: clip.id, cue: line, shape: original.shape) { staged, kind, didSave in
                let start = max(clip.start, line.start), end = min(clip.end, line.end)
                var rolls = (clip.cutaways ?? []).filter { $0.end <= start || $0.start >= end }
                rolls.append(Cutaway(file: staged.url.lastPathComponent, kind: kind, start: start, end: end))
                clip.cutaways = rolls
                rollMedia.append((staged, didSave))
                message = "B-roll added. Tap Apply to save and preview."
            }
        }
        .sheet(item: $cue) { item in
            CueForm(cue: item, clip: clip) { edited in
                var list = (clip.subtitles ?? []).filter { $0.id != edited.id }; list.append(edited)
                clip.subtitles = list.sorted { $0.start < $1.start }; time = edited.start
            }
        }
        .fullScreenCover(item: $retake, onDismiss: finishRetake) { line in
            RetakeRecorder(line: line.text) { outcome in
                switch outcome {
                case .success(let url): if let url { finishedRetake = (line, url) }
                case .failure(let error): message = error.localizedDescription
                }
                retake = nil
            }
        }
        .sheet(item: $review, onDismiss: discardStagedFile) { proposed in
            EditReview(cut: proposed, time: reviewTime) {
                guard apply(proposed, reviewTime) else { return false }
                keepRolls(in: proposed); stagedFile = nil; review = nil; dismiss(); return true
            }
        }
    }
    private func keepRolls(in cut: Cut) {
        let retained = cut.mediaFiles
        for (media, didSave) in rollMedia where retained.contains(media.url.lastPathComponent) {
            media.keep()
            didSave()
        }
    }
    private func discardStagedFile() {
        if let stagedFile { try? FileManager.default.removeItem(at: stagedFile); self.stagedFile = nil }
    }
    private func finishRetake() {
        guard let (line, url) = finishedRetake else { return }
        finishedRetake = nil; stagedFile = url; busy = true
        job = Task {
            defer { busy = false }
            do {
                var (take, _, _) = try await inspectMovie(url, grade: clip.grade)
                try Task.checkCancellation()
                take.subtitleStyle = clip.subtitleStyle; take.brandOverrides = clip.brandOverrides
                take.subtitles = [Subtitle(start: 0, end: take.end, text: line.text)]
                propose(line.start, line.end, replacement: take)
                if review == nil { discardStagedFile() }
            } catch { message = error.localizedDescription; discardStagedFile() }
        }
    }
    private func propose(_ a: Double, _ b: Double, replacement: Segment?) {
        var draft = original; draft.clips[index] = clip
        guard draft.replaceRange(in: clip.id, from: a, to: b, with: replacement) else { message = "Keep at least one playable segment in the cut."; return }
        reviewTime = max(0, original.offset(of: clip.id) + (max(clip.start, a) - clip.start) / clip.rate - 1)
        review = draft
    }
    private func newCue() {
        var start = time
        for old in clip.visibleSubtitles where old.end > start {
            if old.start - start >= 0.1 { break }
            start = old.end
        }
        let end = min(clip.end, start + 2, clip.visibleSubtitles.first { $0.start > start }?.start ?? clip.end)
        guard end - start >= 0.09 else { message = "Move the playhead to an open interval or edit an existing subtitle."; return }
        cue = Subtitle(start: start, end: end, text: "")
    }
    private func transcribe() {
        busy = true; message = ""
        job = Task {
            defer { busy = false }
            do {
                let result = try await ContentAnalysis.transcribe(clip)
                try Task.checkCancellation()
                guard !result.isEmpty else { throw StudioError("No speech was recognized. Add a subtitle manually.") }
                clip.subtitles = (clip.subtitles ?? []).filter { $0.end <= clip.start || $0.start >= clip.end } + result
                time = result[0].start
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}

private struct CueForm: View {
    @Environment(\.dismiss) var dismiss
    @State var cue: Subtitle
    let clip: Segment
    let save: (Subtitle) -> Void
    init(cue: Subtitle, clip: Segment, save: @escaping (Subtitle) -> Void) {
        var visible = cue; visible.start = max(clip.start, cue.start); visible.end = min(clip.end, cue.end)
        _cue = State(initialValue: visible); self.clip = clip; self.save = save
    }
    private var range: (Double, Double) { (max(clip.start, cue.start), min(clip.end, cue.end)) }
    private var valid: Bool {
        !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && range.1 > range.0 &&
        !clip.visibleSubtitles.contains { $0.id != cue.id && $0.start < range.1 && $0.end > range.0 }
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Subtitle text", text: $cue.text, axis: .vertical).lineLimit(2...6)
                TextField("Second-language subtitle", text: Binding(get: { cue.translation ?? "" }, set: { cue.translation = $0 }), axis: .vertical)
                ValueSlider(title: "Start", value: $cue.start, range: clip.start...clip.end, step: 0.01, display: clockText(cue.start, precise: true))
                ValueSlider(title: "End", value: $cue.end, range: clip.start...clip.end, step: 0.01, display: clockText(cue.end, precise: true))
                if !valid { Text("Enter text and choose an interval that fits between neighboring subtitles.").font(.footnote) }
            }.navigationTitle("Edit subtitle").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { var value = cue; value.start = range.0; value.end = range.1; save(value); dismiss() }.disabled(!valid) }
            }
        }.presentationDetents([.medium, .large])
    }
}

private struct RetakeRecorder: UIViewControllerRepresentable {
    let line: String
    let complete: (Result<URL?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(complete) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera; camera.mediaTypes = [UTType.movie.identifier]; camera.cameraCaptureMode = .video
        if UIImagePickerController.isCameraDeviceAvailable(.front) { camera.cameraDevice = .front }
        camera.videoQuality = .typeHigh; camera.delegate = context.coordinator
        let label = UILabel(frame: CGRect(x: 16, y: 64, width: UIScreen.main.bounds.width - 32, height: 94))
        label.numberOfLines = 3; label.adjustsFontSizeToFitWidth = true; label.font = .boldSystemFont(ofSize: 24)
        label.textColor = .white; label.backgroundColor = .black.withAlphaComponent(0.6); label.textAlignment = .center; label.text = line
        label.isUserInteractionEnabled = false; camera.cameraOverlayView = label
        return camera
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let complete: (Result<URL?, Error>) -> Void
        init(_ complete: @escaping (Result<URL?, Error>) -> Void) { self.complete = complete }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { complete(.success(nil)) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let src = info[.mediaURL] as? URL else { complete(.failure(StudioError("The camera returned no movie."))); return }
            do {
                let target = try Vault.newURL(ext: src.pathExtension)
                try FileManager.default.copyItem(at: src, to: target); complete(.success(target))
            } catch { complete(.failure(error)) }
        }
    }
}

struct EditReview: View {
    let cut: Cut
    let time: Double
    var actionTitle = "Keep edit"
    let keep: () -> Bool
    @EnvironmentObject private var library: Library
    @State private var saveError: String?
    @Environment(\.dismiss) var dismiss
    @State private var player: AVPlayer?
    @State private var message = ""
    var body: some View {
        NavigationStack {
            VStack {
                if let player { VideoPlayer(player: player) }
                else if !message.isEmpty { Text(message) } else { ProgressView() }
            }.navigationTitle("Preview edit").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Discard") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(actionTitle) { if !keep() { saveError = library.error ?? "Could not save edit." } }.disabled(player == nil) }
            }
        }.task {
            do {
                let timeline = try await Timeline.build(cut, preview: true)
                try Task.checkCancellation()
                let p = AVPlayer(playerItem: timeline.playerItem()); player = p
                await p.seek(to: mediaTime(min(time, max(0, cut.duration - 0.2))), toleranceBefore: .zero, toleranceAfter: .zero)
                if !Task.isCancelled { p.play() }
            } catch { message = error.localizedDescription }
        }.onDisappear { player?.pause() }
            .alert("Save edit", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) { Button("OK") {} } message: { Text(saveError ?? "") }
    }
}
