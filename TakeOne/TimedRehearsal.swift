import SwiftUI

struct TimedRehearsal: View {
    let script: Script
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @AppStorage("takeone.rehearsal.target") private var target = 60
    @StateObject private var voice = VoiceFollower()
    @State private var start: TimeInterval?
    @State private var elapsed = 0.0
    @State private var readTarget = 60
    @State private var checkpoints: [Int: Double] = [:]
    @State private var current = 0
    @State private var finished = false
    @State private var preparing = false
    @State private var attempt = 0
    @State private var worker: Task<Void, Never>?
    private var lines: [String] { TakeLines.sentences(script.body) }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var runtime: Double { start.map { max(0, now - $0) } ?? elapsed }
    private var targetPace: Double { Double(script.words * 60) / Double(max(1, readTarget)) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    Stepper("Target \(target) seconds", value: $target, in: 5...1800, step: 5)
                        .disabled(start != nil || preparing)
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        LabeledContent("Reading time", value: clockText(runtime, precise: true)).monospacedDigit()
                    }
                    if preparing { ProgressView("Preparing microphone…") }
                    if start == nil && !preparing {
                        Button(finished ? "Rehearse again" : "Start timed read") { begin(useVoice: true) }
                        Button("Time manually") { begin(useVoice: false) }
                    } else if start != nil {
                        Button("Mark end of line") { advance(to: current + 1) }
                        Button("Finish read") { finish() }
                    }
                    if !voice.message.isEmpty { Text("Automatic line tracking is unavailable. Use the line marker to keep timing manually.").font(.caption) }
                }
                if finished {
                    Section("Read report") {
                        let delta = elapsed - Double(readTarget)
                        Text(abs(delta) < 0.5 ? "On target" : String(format: "%.1f seconds %@", abs(delta), delta > 0 ? "over target" : "under target"))
                        if current < lines.count { Text("Stopped on line \(min(current + 1, lines.count)) of \(lines.count).") }
                        if delta > 0, current == lines.count, let longest = lines.indices.max(by: { (duration($0) ?? 0) < (duration($1) ?? 0) }), duration(longest) != nil {
                            let trim = Int(ceil(Double(script.words) * delta / max(0.1, elapsed)))
                            Text("Try cutting about \(trim) words across the script. Start with line \(longest + 1), your longest measured delivery.")
                        }
                    }
                }
                Section(script.displayTitle) {
                    ForEach(lines.indices, id: \.self) { i in
                        VStack(alignment: .leading) {
                            Text(lines[i]).foregroundStyle(start != nil && i == current ? Color.lime : .primary)
                            if finished, let seconds = duration(i), seconds > 0 {
                                let pace = Double(lines[i].split(whereSeparator: { $0.isWhitespace }).count) * 60 / seconds
                                Text(String(format: "%.1f s · %.0f wpm", seconds, pace) + (pace > targetPace * 1.25 ? " · Faster than target pace" : "")).font(.caption)
                            }
                        }.id(i)
                    }
                }
            }.onChange(of: current) { _, line in if start != nil { withAnimation { proxy.scrollTo(line, anchor: .center) } } }
            }.navigationTitle("Timed rehearsal").toolbar { Button("Close") { dismiss() } }
        }
        .onChange(of: voice.offset) { _, position in
            guard start != nil, let position else { return }
            let source = script.body as NSString
            var offset = 0
            for (i, line) in lines.enumerated() {
                let range = source.range(of: line, options: [], range: NSRange(location: offset, length: source.length - offset))
                guard range.location != NSNotFound else { break }
                if range.location > position { break }
                if i > current { advance(to: i) }
                offset = NSMaxRange(range)
            }
        }
        .onChange(of: scene) { _, value in if value == .background { if start != nil { finish() }; cancelVoice() } }
        .onDisappear { cancelVoice() }
    }

    private func duration(_ line: Int) -> Double? {
        guard let a = checkpoints[line], let b = checkpoints[line + 1] else { return nil }
        return b - a
    }
    private func begin(useVoice: Bool) {
        guard !lines.isEmpty else { return }
        cancelVoice(); readTarget = target; elapsed = 0; finished = false; current = 0; checkpoints = [0: 0]
        voice.message = ""; attempt += 1
        guard useVoice else { start = now; return }
        preparing = true
        worker = Task {
            await voice.start(script: script.body, reset: attempt, cameraInput: nil)
            guard !Task.isCancelled else { return }
            preparing = false; start = now
        }
    }
    private func advance(to next: Int) {
        guard start != nil, next > current else { return }
        checkpoints[next] = runtime; current = next
        if next >= lines.count { finish() }
    }
    private func finish() {
        elapsed = runtime
        if current == lines.count - 1 { checkpoints[lines.count] = elapsed; current = lines.count }
        start = nil; finished = true; cancelVoice()
    }
    private func cancelVoice() { worker?.cancel(); preparing = false; voice.stop() }
}
