import SwiftUI
import AVKit
import UniformTypeIdentifiers

private struct SubtitleDocument: FileDocument {
    static let readableContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct TranscriptDesk: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("aiProvider") private var provider: AIProvider = .openAI
    @State private var draft: Cut
    let apply: (Cut) -> Bool
    @State private var player = AVPlayer()
    @State private var ready = false
    @State private var selection: TranscriptLine.ID?
    @State private var through: TranscriptLine.ID?
    @State private var search = ""
    @State private var original = ""
    @State private var replacement = ""
    @State private var language = ""
    @State private var exporting = false
    @State private var audition: Cut?
    @State private var message = ""
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var indexed: [Cut] = []
    @State private var searchScript: UUID?
    @State private var highlight = false
    init(cut: Cut, apply: @escaping (Cut) -> Bool) {
        _draft = State(initialValue: cut); self.apply = apply
        _searchScript = State(initialValue: cut.recordedScript?.id)
        _highlight = State(initialValue: cut.clips.allSatisfy { $0.subtitleStyle?.highlightWords == true })
    }
    private var rows: [TranscriptLine] { draft.transcript }
    private var selected: TranscriptLine? { rows.first { $0.id == selection } }
    private var last: TranscriptLine? { rows.first { $0.id == through } ?? selected }
    private func dragID(_ row: TranscriptLine) -> String { row.id.clip.uuidString + "/" + row.id.cue.uuidString }
    var body: some View {
        NavigationStack {
            List {
                previewSection
                editingSection
                searchSection
                captionSection
            }.disabled(busy)
            .navigationTitle("Edit by transcript")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(busy ? "Stop" : "Close") { if busy { work?.cancel() } else { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { if apply(draft) { dismiss() } }.disabled(busy) }
            }
        }
        .fileExporter(isPresented: $exporting, document: SubtitleDocument(draft.srt()), contentType: SubtitleDocument.readableContentTypes[0], defaultFilename: "TakeOne subtitles") { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .sheet(item: $audition) { take in
            EditReview(cut: take, time: 0, actionTitle: selected == nil ? "Done" : "Replace selected line") {
                if let selected, !draft.replaceRange(in: selected.clip.id, from: selected.start, to: selected.end, with: take.clips[0]) { return false }
                selection = nil; through = nil; audition = nil; return true
            }
        }
        .task(id: draft) {
            ready = false; let time = max(0, player.currentTime().seconds); player.pause()
            do {
                let timeline = try await Timeline.build(draft, preview: true)
                try Task.checkCancellation()
                player.replaceCurrentItem(with: timeline.playerItem())
                await player.seek(to: mediaTime(min(time, draft.duration)), toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation(); ready = true
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .onDisappear { work?.cancel(); player.pause() }
    }
    private var previewSection: some View {
        Section {
            VideoPlayer(player: player).frame(height: 154)
            Button("Transcribe missing lines on this device") { transcribe() }
            if !message.isEmpty { Text(message).font(.footnote) }
            if busy { ProgressView() }
        }
    }

    private var editingSection: some View {
        Section("Transcript") {
            let lines = rows
            let selectionIndex = lines.firstIndex { $0.id == selection }
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading) {
                    Button {
                        selection = row.id; through = nil; jump(row.timelineTime(row.start))
                    } label: {
                        HStack {
                            Text(clockText(row.timelineTime(row.start), precise: true)).font(.caption.monospacedDigit())
                            Text(row.cue.text)
                            if selection == row.id || through == row.id { Image(systemName: "checkmark.circle.fill") }
                        }
                    }
                    if let text = row.cue.translation, !text.isEmpty { Text(text).font(.caption) }
                    if row.id == selection {
                        if !row.cue.hasRecordedWordTiming { Text("Word positions are estimated for this caption. Re-transcribe the clip for speech timing.").font(.caption) }
                        ScrollView(.horizontal) {
                            HStack { ForEach(Array(row.cue.timedWords.enumerated()), id: \.offset) { _, word in
                                if word.end > row.start && word.start < row.end {
                                    Button(word.text) { jump(row.timelineTime(word.start)) }.buttonStyle(.bordered)
                                }
                            } }
                        }
                    }
                }
                .draggable(dragID(row))
                .dropDestination(for: String.self) { items, _ in
                    guard let item = items.first, let source = rows.first(where: { dragID($0) == item }) else { return false }
                    return move(source, through: source.id == selection ? last ?? source : source, before: row)
                }
                .contextMenu {
                    Button("Select through this line") { through = row.id }
                        .disabled(selectionIndex == nil || (selectionIndex ?? 0) > index)
                    if let selected, let last { Button("Move selection before this line") { _ = move(selected, through: last, before: row) } }
                }
            }
            if rows.isEmpty { Text("Transcribe the clips or add subtitles to start editing by text.") }
            if let selected, let last {
                Button(selected.id == last.id ? "Cut selected line" : "Cut selected passage", role: .destructive) {
                    if draft.cutTranscript(selected, through: last) {
                        selection = nil; through = nil
                    } else { message = "Keep at least one playable clip in the cut." }
                }
            }
        }
    }

    private var searchSection: some View {
        Section("Find a delivery") {
            TextField("Search words across takes", text: $search)
            let scripts = library.catalog.cuts.compactMap(\.recordedScript).reduce(into: [Script]()) { result, script in
                if !result.contains(where: { $0.id == script.id }) { result.append(script) }
            }
            if !scripts.isEmpty {
                Picker("Take script", selection: $searchScript) {
                    Text("Choose a script").tag(Optional<UUID>.none)
                    ForEach(scripts) { Text($0.displayTitle).tag(Optional($0.id)) }
                }.onChange(of: searchScript) { _, _ in indexed = [] }
                Button("Transcribe linked takes for search") { indexTakes() }.disabled(searchScript == nil)
            }
            if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let others = library.catalog.cuts.filter { $0.id != draft.id }
                ForEach([draft] + others + indexed) { cut in
                    ForEach(cut.transcript.filter { $0.cue.text.localizedCaseInsensitiveContains(search) }) { line in
                        Button {
                            var clip = line.clip
                            clip.id = UUID(); clip.start = line.start; clip.end = line.end; clip.join = nil
                            player.pause()
                            audition = Cut(name: cut.name, clips: [clip], shape: cut.shape, definition: cut.definition)
                        } label: { VStack(alignment: .leading) { Text(line.cue.text); Text(cut.name).font(.caption) } }
                    }
                }
            }
        }
    }

    private var captionSection: some View {
        Section("Caption tools") {
            Toggle("Highlight each spoken word", isOn: $highlight)
                .onChange(of: highlight) { _, enabled in
                    for i in draft.clips.indices {
                        var style = draft.clips[i].subtitleStyle ?? SubtitleStyle()
                        style.highlightWords = enabled; draft.clips[i].subtitleStyle = style
                    }
                }
            TextField("Name or phrase to correct", text: $original)
            TextField("Replacement", text: $replacement)
            Button("Replace throughout this cut") { draft.correctTranscript(original, to: replacement) }
                .disabled(original.isEmpty || replacement.isEmpty)
            TextField("Second language (e.g. Spanish)", text: $language)
            Button("Translate captions with " + provider.rawValue) { translate() }.disabled(language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rows.isEmpty)
            Text("Translation sends caption text to your selected AI provider. You can also enter a translation in each subtitle’s editor.").font(.caption)
            Button("Export subtitles (.srt)") { exporting = true }.disabled(rows.isEmpty)
        }
    }

    private func jump(_ time: Double) { if ready { player.pause(); player.seek(to: mediaTime(time), toleranceBefore: .zero, toleranceAfter: .zero) } }
    private func move(_ first: TranscriptLine, through last: TranscriptLine, before target: TranscriptLine) -> Bool {
        guard draft.moveTranscript(first, through: last, before: target) else {
            message = "Choose a destination outside the selected passage that leaves playable clips."
            return false
        }
        selection = nil; through = nil; return true
    }
    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; message = ""; player.pause()
        work = Task { @MainActor in
            defer { busy = false }
            do { try await operation() } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    private func transcribe() {
        run {
            var next = draft, skipped = 0
            for i in next.clips.indices where next.clips[i].visibleSubtitles.isEmpty {
                try Task.checkCancellation()
                message = "Transcribing clip \(i + 1)…"
                do {
                    let cues = try await ContentAnalysis.transcribe(next.clips[i])
                    next.clips[i].subtitles = (next.clips[i].subtitles ?? []) + cues
                } catch { if Task.isCancelled { throw error }; skipped += 1 }
            }
            try Task.checkCancellation(); draft = next
            message = skipped == 0 ? "Transcript ready." : "\(skipped) clip(s) could not be transcribed."
        }
    }
    private func indexTakes() {
        guard let script = library.catalog.cuts.compactMap(\.recordedScript).first(where: { $0.id == searchScript }) else { return }
        run {
            var found: [Cut] = [], skipped = 0
            for take in TakeRange.recordings(for: script, in: library.catalog.cuts) {
                message = "Listening to " + take.name
                var clip = take.source
                do { clip.subtitles = try await ContentAnalysis.transcribe(clip) }
                catch { if Task.isCancelled { throw error }; skipped += 1; continue }
                found.append(take.assemble([clip], named: take.name))
            }
            try Task.checkCancellation(); indexed = found
            message = "\(found.count) take(s) indexed. \(skipped) unavailable."
        }
    }
    private func translate() {
        run {
            var next = draft
            let texts = Array(Set(rows.map { $0.cue.text })).sorted()
            var translations = [String: String]()
            for start in stride(from: 0, to: texts.count, by: 16) {
                try Task.checkCancellation()
                let batch = Array(texts[start..<min(start + 16, texts.count)])
                let input = try JSONEncoder().encode(["language": [language], "captions": batch])
                let answer = try await AIClient.ask(provider, system: "Translate the supplied caption strings into the specified language. Return only a JSON array of translated strings, one per input, in order.", content: String(decoding: input, as: UTF8.self))
                let values = try JSONDecoder().decode([String].self, from: Data(answer.utf8))
                guard values.count == batch.count, values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw StudioError("Translation was incomplete. Try again.") }
                for (text, translated) in zip(batch, values) { translations[text] = translated }
            }
            for i in next.clips.indices {
                next.clips[i].subtitles = next.clips[i].subtitles?.map { cue in
                    var value = cue
                    if let translated = translations[cue.text] { value.translation = translated }
                    return value
                }
            }
            try Task.checkCancellation(); draft = next; message = "Translations ready to preview."
        }
    }
}
