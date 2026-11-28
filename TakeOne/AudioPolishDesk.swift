import SwiftUI
import AVKit

struct AudioPolishDesk: View {
    let cut: Cut
    let apply: (Cut) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var proposed: Cut?
    @State private var media: [StagedMedia] = []
    @State private var progress = ""
    @State private var busy = false
    @State private var comparingOriginal = false
    @State private var operation: Task<Void, Never>?
    @State private var player = AVPlayer()
    init(cut: Cut, apply: @escaping (Cut) -> Bool) {
        self.cut = cut; self.apply = apply
        _proposed = State(initialValue: cut.clips.contains { $0.polishedAudio != nil } ? cut : nil)
    }
    private var raw: Cut {
        var value = cut
        for i in value.clips.indices { value.clips[i].polishedAudio = nil }
        return value
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Match voice levels between takes, reduce steady background noise, and lower soundtrack music during speech.")
                    Button("Polish dialogue") { generate() }.disabled(busy)
                    if busy { ProgressView(); Button("Cancel analysis") { operation?.cancel() } }
                    if !progress.isEmpty { Text(progress).font(.caption) }
                }
                if let proposed {
                    Section("Level-matched comparison") {
                        Picker("Hear", selection: $comparingOriginal) {
                            Text("Original").tag(true); Text("Polished").tag(false)
                        }.pickerStyle(.segmented)
                        VideoPlayer(player: player).frame(height: 170)
                        Button("Apply polished audio") {
                            if apply(proposed) { media.forEach { $0.keep() }; dismiss() }
                        }.disabled(busy)
                    }
                }
                if cut.clips.contains(where: { $0.polishedAudio != nil }) {
                    Button("Restore original audio") { if apply(raw) { dismiss() } }
                }
            }.navigationTitle("Audio polish").toolbar { Button("Close") { dismiss() } }
        }
        .task(id: PreviewKey(cut: proposed, original: comparingOriginal)) {
            guard let proposed else { return }
            let time = max(0, player.currentTime().seconds), playing = player.rate > 0
            player.pause()
            do {
                let timeline = try await Timeline.build(comparingOriginal ? raw : proposed, preview: true)
                try Task.checkCancellation()
                let levels = proposed.clips.compactMap { clip -> (Double, Double)? in
                    guard let track = clip.polishedAudio else { return nil }
                    let weight = clip.duration * clip.volume * clip.volume
                    return (weight * track.originalLevel * track.originalLevel, weight * track.processedLevel * track.processedLevel)
                }
                let original = sqrt(levels.reduce(0) { $0 + $1.0 }), polished = sqrt(levels.reduce(0) { $0 + $1.1 })
                let level = comparingOriginal ? original : polished
                player.volume = Float(level > 0 ? min(original, polished) / level : 1)
                player.replaceCurrentItem(with: timeline.playerItem())
                await player.seek(to: mediaTime(time), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                if playing { player.play() }
            } catch { if !Task.isCancelled { progress = error.localizedDescription } }
        }
        .onDisappear { operation?.cancel(); player.pause() }
    }
    private struct PreviewKey: Equatable { let cut: Cut?; let original: Bool }
    private func generate() {
        guard !busy else { return }
        player.pause(); busy = true
        operation = Task {
            defer { busy = false }
            do {
                var next = raw, files: [StagedMedia] = [], tracks: [String: PolishedAudio] = [:], seen = Set<String>()
                for i in next.clips.indices {
                    let clip = next.clips[i]
                    if seen.insert(clip.file).inserted {
                        progress = "Analyzing recording \(i + 1) of \(next.clips.count)…"
                        if let (track, file) = try await DialogueProcessor.process(clip) { tracks[clip.file] = track; files.append(file) }
                    }
                    next.clips[i].polishedAudio = tracks[clip.file]
                }
                try Task.checkCancellation()
                guard !files.isEmpty else { throw StudioError("This cut has no recorded audio.") }
                media = files; proposed = next; comparingOriginal = false; progress = "Ready to compare."
            } catch { progress = Task.isCancelled ? "Analysis stopped." : error.localizedDescription }
        }
    }
}
