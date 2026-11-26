import SwiftUI

private struct TakeRange: Identifiable {
    let id: Int
    let source: Segment
    let name: String
    var from: Double
    var to: Double
    var excerpt: Segment {
        var clip = source
        clip.id = UUID(); clip.start = from; clip.end = to; clip.join = nil
        return clip
    }
}

struct TakeComparison: View {
    let script: Script
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var line = 0
    @State private var choices: [Int: TakeRange] = [:]
    @State private var ranges: [String: [Range<Double>?]] = [:]
    @State private var edit: TakeRange?
    @State private var preview: Cut?
    @State private var indexing = false
    @State private var progress = ""
    @State private var job: Task<Void, Never>?
    private var lines: [String] { TakeLines.sentences(script.body) }
    private var takes: [TakeRange] {
        var seen = Set<String>(), result = [TakeRange]()
        for cut in library.catalog.cuts.reversed() where cut.recordedScript?.id == script.id {
            let originals = cut.takeSource.map { [$0] } ?? cut.clips
            for clip in originals where seen.insert(clip.file).inserted {
                result.append(TakeRange(id: result.count, source: clip, name: "Take \(result.count + 1) · \(cut.name)", from: clip.start, to: clip.end))
            }
        }
        return result
    }
    var body: some View {
        NavigationStack {
            Form {
                if takes.isEmpty {
                    Text("Record takes with this script in Studio, or link an existing cut to the selected script from Cuts.")
                } else {
                    Section("Script lines") {
                        ForEach(lines.indices, id: \.self) { i in
                            Button { line = i } label: {
                                HStack { Text(lines[i]); Spacer(); if choices[i] != nil { Image(systemName: "checkmark.circle.fill") }; if i == line { Image(systemName: "chevron.right") } }
                            }
                        }
                    }
                    if lines.indices.contains(line) {
                        Section("Compare line \(line + 1)") {
                            Button("Find lines using on-device speech") { index() }.disabled(indexing)
                            if indexing { Button("Stop matching") { job?.cancel() } }
                            if !progress.isEmpty { Text(progress).font(.footnote) }
                            ForEach(takes) { take in
                                Button {
                                    var candidate = take
                                    if let chosen = choices[line], chosen.source.file == take.source.file { candidate = chosen }
                                    else if let matches = ranges[take.source.file], let match = matches[line] {
                                        candidate.from = match.lowerBound; candidate.to = match.upperBound
                                    }
                                    edit = candidate
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(take.name)
                                        Text(choices[line]?.source.file == take.source.file ? "Selected" :
                                                (ranges[take.source.file]?[line] != nil ? "Matched phrase" : "Set in and out points")).font(.caption)
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Button("Preview assembled cut (\(choices.count)/\(lines.count) lines)") {
                            let clips = lines.indices.compactMap { choices[$0]?.excerpt }
                            if let first = clips.first { preview = assembled(clips, source: first.file) }
                        }.disabled(lines.isEmpty || choices.count != lines.count)
                    }
                }
            }.navigationTitle("Compare takes").toolbar { Button("Close") { dismiss() } }
        }.onDisappear { job?.cancel() }
        .sheet(item: $edit) { item in
            TakeRangeEditor(item: item, phrase: lines[line], makeCut: { assembled([$0], source: $0.file) }) { choice in
                choices[line] = choice; edit = nil
            }
        }
        .sheet(item: $preview) { draft in
            EditReview(cut: draft, time: 0, actionTitle: "Save to Cuts") {
                guard library.save(draft) else { return false }
                preview = nil; dismiss(); return true
            }
        }
    }

    private func assembled(_ clips: [Segment], source: String) -> Cut {
        let cut = library.catalog.cuts.first { $0.takeSource?.file == source || $0.clips.contains { $0.file == source } }
        return Cut(name: script.displayTitle + " · selects", clips: clips, shape: cut?.shape ?? .vertical, definition: cut?.definition ?? .hd)
    }
    private func index() {
        let all = takes, sentences = lines
        indexing = true
        job = Task { @MainActor in
            defer { indexing = false }
            var failed = 0
            for take in all {
                if Task.isCancelled { return }
                progress = "Matching \(take.name)…"
                do {
                    let words = try await ContentAnalysis.transcribe(take.source, wordTiming: true)
                    try Task.checkCancellation()
                    ranges[take.source.file] = TakeLines.match(sentences, words: words)
                } catch { if Task.isCancelled { return }; failed += 1 }
            }
            progress = failed == 0 ? "Choose a take to audition its matched line. You can adjust either boundary." : "Speech matching was unavailable for \(failed) take(s). Choose a take to set its range manually."
        }
    }
}

private struct TakeRangeEditor: View {
    @State var item: TakeRange
    let phrase: String
    let makeCut: (Segment) -> Cut
    let select: (TakeRange) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var listen: Cut?
    var body: some View {
        NavigationStack {
            Form {
                Text(phrase)
                ValueSlider(title: "In point", value: $item.from, range: item.source.start...max(item.source.start, item.to - 0.02), step: 0.01, display: clockText(item.from, precise: true))
                ValueSlider(title: "Out point", value: $item.to, range: min(item.source.end, item.from + 0.02)...item.source.end, step: 0.01, display: clockText(item.to, precise: true))
                Button("Audition this delivery") { listen = makeCut(item.excerpt) }
                Button("Choose this delivery") { select(item) }
            }.navigationTitle(item.name).toolbar { Button("Close") { dismiss() } }
        }.sheet(item: $listen) { draft in
            EditReview(cut: draft, time: 0, actionTitle: "Choose delivery") { listen = nil; select(item); return true }
        }
    }
}
