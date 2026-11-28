import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

enum EditTool: String, CaseIterable, Identifiable {
    case trim = "Trim", join = "Transition", grade = "Look", title = "Text", sound = "Audio", format = "Canvas"
    var id: Self { self }
    var icon: String {
        switch self { case .trim: return "scissors"; case .join: return "rectangle.on.rectangle"; case .grade: return "camera.filters"; case .title: return "textformat"; case .sound: return "waveform"; case .format: return "aspectratio" }
    }
}

final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
struct PlayerMonitor: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerSurface {
        let surface = PlayerSurface()
        surface.videoLayer.videoGravity = .resizeAspect; surface.videoLayer.player = player
        return surface
    }
    func updateUIView(_ surface: PlayerSurface, context: Context) { surface.videoLayer.player = player }
}

@MainActor
final class Playback: ObservableObject {
    let player = AVPlayer()
    @Published var time = 0.0
    @Published var playing = false
    private var observer: Any?
    private var ended: NSObjectProtocol?
    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            guard time.seconds.isFinite else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = time.seconds; self.playing = self.player.rate != 0
            }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.pause()
            }
        }
    }
    deinit {
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
    }
    func pause() { player.pause(); playing = false }
    func seek(_ seconds: Double) {
        time = max(0, seconds)
        player.seek(to: mediaTime(time), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func play() { player.play(); playing = true }
}

struct EditorView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    @State private var cut: Cut
    @State private var selected: UUID
    @State private var undo: [Cut] = []
    @State private var redo: [Cut] = []
    @State private var tool: EditTool?
    @State private var add = false
    @State private var transcriptDesk = false
    @State private var audioDesk = false
    @State private var brands = false
    @State private var exporting = false
    @State private var subtitles = false
    @State private var creative = false
    @State private var rename = false
    @State private var name = ""
    @State private var error: String?
    @State private var loading = false
    @State private var previewFailed = false
    @State private var desiredTime = 0.0
    @State private var autoplay = false
    @State private var deleteClip = false
    @StateObject private var playback = Playback()
    init(initial: Cut) { _cut = State(initialValue: initial); _selected = State(initialValue: initial.clips.first?.id ?? UUID()) }
    private var index: Int { cut.clips.firstIndex { $0.id == selected } ?? 0 }
    private var clip: Segment { cut.clips[index] }
    private var hasNext: Bool { cut.clips.indices.contains(index + 1) }
    var body: some View {
        VStack(spacing: 6) {
            header
            monitor
            transport
            timeline
            toolsBar
        }.padding(.horizontal, 12).padding(.vertical, 4).background(Color.ink.ignoresSafeArea()).preferredColorScheme(.dark).tint(.lime)
            .task(id: cut) { await refresh() }
            .onDisappear { playback.pause() }
            .sheet(item: $tool) { chosen in
                EditInspector(initial: cut, index: index, tool: chosen) { edited in
                    var seek: Double? = nil
                    if chosen == .join {
                        seek = max(0, edited.offset(of: edited.clips[index + 1].id) - 0.55)
                    }
                    return commit(edited, seek: seek, play: chosen == .join)
                }
            }
            .sheet(isPresented: $add) { AddClipSheet { segment in
                var draft = cut
                var appended = segment
                appended.id = UUID(); appended.join = nil
                draft.clips.append(appended)
                return commit(draft, seek: draft.offset(of: appended.id), select: appended.id)
            } }
            .sheet(isPresented: $subtitles) {
                SubtitleEditor(cut: cut, index: index, playhead: playback.time) { revised, seek in
                    commit(revised, seek: seek)
                }
            }
            .sheet(isPresented: $creative) { CreativeDesk(cut: cut) { commit($0) } }
            .sheet(isPresented: $transcriptDesk) { TranscriptDesk(cut: cut) { commit($0) } }
            .sheet(isPresented: $audioDesk) { AudioPolishDesk(cut: cut) { commit($0) } }
            .sheet(isPresented: $brands) {
                BrandStudio(cut: cut) { kit in var next = cut; next.applyBrand(kit); return commit(next) }
            }
            .sheet(isPresented: $exporting) { ExportSheet(cut: cut) }
            .alert("Rename cut", isPresented: $rename) {
                TextField("Cut name", text: $name)
                Button("Save") { var updated = cut; updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines); if !updated.name.isEmpty { commit(updated) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Remove this clip?", isPresented: $deleteClip) {
                Button("Remove", role: .destructive) {
                    var draft = cut; draft.clips.remove(at: index)
                    commit(draft)
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Editor", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
    private var header: some View {
        HStack(spacing: 6) {
            Button { dismiss() } label: { Image(systemName: "chevron.left").frame(width: 34, height: 40) }.accessibilityLabel("Back to cuts")
            Menu {
                Button("Rename cut") { name = cut.name; rename = true }
                Button("Edit by transcript") { playback.pause(); transcriptDesk = true }
                Button("Audio polish") { playback.pause(); audioDesk = true }
                Button("Brand kits") { playback.pause(); brands = true }
            } label: {
                HStack(spacing: 4) { Text(cut.name).font(.headline).lineLimit(1); Image(systemName: "chevron.down").font(.caption2) }
            }.accessibilityLabel("Project actions for " + cut.name)

            Spacer()
            Button { restore(back: true) } label: { Image(systemName: "arrow.uturn.backward").frame(width: 29, height: 36) }.disabled(undo.isEmpty).accessibilityLabel("Undo")
            Button { restore(back: false) } label: { Image(systemName: "arrow.uturn.forward").frame(width: 29, height: 36) }.disabled(redo.isEmpty).accessibilityLabel("Redo")
            Button { playback.pause(); exporting = true } label: {
                Label("Export", systemImage: "square.and.arrow.up").font(.subheadline.bold()).foregroundStyle(Color.ink)
                    .padding(.horizontal, 11).padding(.vertical, 8).background(Color.lime, in: Capsule())
            }
        }.foregroundStyle(.white)
    }
    private var monitor: some View {
        ZStack {
            Color.black
            PlayerMonitor(player: playback.player)
            if loading { ProgressView().tint(.lime) }
            if previewFailed && !loading { Button("Retry preview") { Task { await refresh() } }.buttonStyle(.bordered) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("Edited video preview")
    }
    private var transport: some View {
        HStack(spacing: 10) {
            Button {
                if playback.playing { playback.pause() }
                else { if playback.time >= cut.duration - 0.05 { playback.seek(0) }; playback.play() }
            } label: { Image(systemName: playback.playing ? "pause.fill" : "play.fill").frame(width: 32, height: 38) }
            .accessibilityLabel(playback.playing ? "Pause" : "Play").disabled(loading || previewFailed)
            Slider(value: Binding(get: { min(playback.time, cut.duration) }, set: { playback.pause(); playback.seek($0) }), in: 0...cut.duration)
                .accessibilityLabel("Playhead")
            VStack(alignment: .trailing, spacing: 1) {
                Text(clockText(playback.time, precise: true)).foregroundStyle(Color.lime)
                Text(clockText(cut.duration, precise: true)).foregroundStyle(Color.muted)
            }.font(.caption.monospacedDigit())
        }
    }
    private var timeline: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SectionLabel("Timeline")
                Spacer()
                Button { playback.pause(); subtitles = true } label: { Label("Subtitles", systemImage: "captions.bubble") }.font(.caption.bold())
                Button { playback.pause(); creative = true } label: { Label("AI", systemImage: "sparkles") }.font(.caption.bold()).accessibilityLabel("Creative assistant")
                Button { split() } label: { Label("Split", systemImage: "scissors") }.font(.caption.bold())
                Menu {
                    ForEach(Array((clip.moments ?? []).filter { $0 >= clip.start && $0 < clip.end }.enumerated()), id: \.offset) { i, time in
                        Button("Marked moment " + String(i + 1) + " · " + clockText(time, precise: true)) {
                            playback.pause(); playback.seek(cut.offset(of: clip.id) + (time - clip.start) / clip.rate)
                        }
                    }
                    Button("Move earlier") { move(-1) }.disabled(index == 0)
                    Button("Move later") { move(1) }.disabled(!hasNext)
                    Button("Duplicate clip") {
                        var draft = cut; var copy = clip; copy.id = UUID()
                        draft.clips.insert(copy, at: index + 1); commit(draft, seek: draft.offset(of: copy.id), select: copy.id)
                    }
                    Button("Remove clip", role: .destructive) { deleteClip = true }.disabled(cut.clips.count < 2)
                } label: { Image(systemName: "ellipsis").frame(width: 38, height: 25) }.accessibilityLabel("Clip actions")
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(Array(cut.clips.enumerated()), id: \.element.id) { i, segment in
                            Button {
                                playback.pause(); selected = segment.id
                                playback.seek(cut.offset(of: segment.id) + (i > 0 ? cut.overlap(after: i - 1) : 0))
                            } label: {
                                ZStack(alignment: .bottomLeading) {
                                    Thumbnail(file: segment.file, time: segment.start)
                                    Text("\(i + 1)  ·  \(clockText(segment.duration, precise: true))").font(.caption2.monospacedDigit().bold())
                                        .padding(4).background(.black.opacity(0.65), in: Capsule()).padding(4)
                                }.frame(width: min(145, max(82, segment.duration * 8)), height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(segment.id == selected ? Color.lime : Color.raised, lineWidth: 2) }
                            }.foregroundStyle(.white).id(segment.id).accessibilityLabel("Clip \(i + 1), \(clockText(segment.duration))")
                            if i < cut.clips.count - 1 {
                                Button { playback.pause(); selected = segment.id; tool = .join } label: {
                                    Image(systemName: segment.join?.style == nil || segment.join?.style == .cut ? "line.diagonal" : "rectangle.on.rectangle")
                                        .font(.caption.bold()).foregroundStyle(Color.lime).frame(width: 30, height: 40)
                                }.accessibilityLabel("Transition after clip \(i + 1)")
                            }
                        }
                        Button { playback.pause(); add = true } label: { Image(systemName: "plus").frame(width: 45, height: 68).background(Color.raised, in: RoundedRectangle(cornerRadius: 8)) }.accessibilityLabel("Add clip")
                    }
                }.scrollIndicators(.hidden).onChange(of: selected) { _, id in withAnimation { scroll.scrollTo(id, anchor: .center) } }
            }
        }
    }
    private var toolsBar: some View {
        HStack(spacing: 1) {
            ForEach(EditTool.allCases) { t in
                Button {
                    playback.pause()
                    if t == .join && !hasNext {
                        if cut.clips.count > 1 { selected = cut.clips[index - 1].id; tool = t }
                        else { error = "Add a second clip or split this one to create a transition." }
                    } else { tool = t }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: t.icon).font(.system(size: 17, weight: .medium))
                        Text(t.rawValue).font(.system(size: 10, weight: .medium)).lineLimit(1)
                    }.frame(maxWidth: .infinity).padding(.vertical, 8)
                }
            }
        }.foregroundStyle(.white).background(Color.panel, in: RoundedRectangle(cornerRadius: 13))
    }
    private func split() {
        var draft = cut
        guard let right = draft.split(selected, at: playback.time) else { error = "Move the playhead farther inside the selected clip. Each side needs at least 0.1 seconds of source footage and enough room for its existing transition."; return }
        commit(draft, select: right)
    }
    private func move(_ offset: Int) {
        var draft = cut; draft.clips.swapAt(index, index + offset); commit(draft, seek: draft.offset(of: selected))
    }
    @discardableResult private func commit(_ value: Cut, seek: Double? = nil, play: Bool = false, select: UUID? = nil) -> Bool {
        if value == cut { if let seek { playback.seek(seek) }; if play { playback.play() }; return true }
        guard library.save(value) else { error = library.error; return false }
        if let select { selected = select }
        else if !value.clips.contains(where: { $0.id == selected }) { selected = value.clips[min(index, value.clips.count - 1)].id }
        desiredTime = seek ?? playback.time; autoplay = play
        playback.pause()
        undo.append(cut); if undo.count > 50 { undo.removeFirst() }; redo.removeAll()
        cut = value
        return true
    }
    private func restore(back: Bool) {
        guard let target = back ? undo.last : redo.last, library.save(target) else { return }
        if back { undo.removeLast(); redo.append(cut) } else { redo.removeLast(); undo.append(cut) }
        desiredTime = playback.time; autoplay = false; playback.pause()
        if !target.clips.contains(where: { $0.id == selected }) { selected = target.clips[0].id }
        cut = target
    }
    @MainActor private func refresh() async {
        let snapshot = cut
        loading = true; previewFailed = false; playback.pause()
        do {
            let timeline = try await Timeline.build(snapshot, preview: true)
            try Task.checkCancellation()
            guard cut == snapshot else { return }
            playback.player.replaceCurrentItem(with: timeline.playerItem())
            playback.seek(min(desiredTime, max(0, cut.duration - 0.034)))
            if autoplay { playback.play(); autoplay = false }
            loading = false
        } catch {
            if !Task.isCancelled { loading = false; previewFailed = true; self.error = error.localizedDescription }
        }
    }
}
