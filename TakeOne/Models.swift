import Foundation

enum Definition: String, Codable, CaseIterable, Identifiable {
    case hd = "1080p", uhd = "4K"
    var id: Self { self }
    var width: Int { self == .uhd ? 3840 : 1920 }
    var height: Int { self == .uhd ? 2160 : 1080 }
}

enum FrameShape: String, Codable, CaseIterable, Identifiable {
    case vertical = "9:16", horizontal = "16:9", square = "1:1"
    var id: Self { self }
    var symbol: String {
        switch self { case .vertical: return "rectangle.portrait"; case .horizontal: return "rectangle"; case .square: return "square" }
    }
    func size(_ definition: Definition) -> CGSize {
        let long = CGFloat(definition.width), short = CGFloat(definition.height)
        switch self {
        case .vertical: return CGSize(width: short, height: long)
        case .horizontal: return CGSize(width: long, height: short)
        case .square: return CGSize(width: short, height: short)
        }
    }
}

enum Look: String, Codable, CaseIterable, Identifiable {
    case natural = "Original", cinema = "Cinema", monochrome = "Silver", warm = "Amber", cool = "Coast", faded = "Matte"
    var id: Self { self }
}

struct Grade: Codable, Equatable {
    var look: Look = .natural
    var blur: Double = 0
    var exposure: Double = 0
}

struct Script: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var body = ""
    var updated = Date()
    var words: Int { body.split(whereSeparator: { $0.isWhitespace }).count }
    var displayTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled script" : title }
}

enum TransitionStyle: String, Codable, CaseIterable, Identifiable {
    case cut = "Cut", dissolve = "Dissolve", dip = "Dip to black", wipe = "Wipe"
    var id: Self { self }
}

struct Join: Codable, Equatable {
    var style: TransitionStyle = .cut
    var seconds: Double = 0.5
}

struct Framing: Codable, Equatable {
    var zoom: Double = 1
    var horizontal: Double = 0
    var vertical: Double = 0
}

enum SubtitleFont: String, Codable, CaseIterable {
    case modern = "Modern", rounded = "Rounded", editorial = "Editorial", mono = "Mono"
}

struct SubtitleStyle: Codable, Equatable {
    var font: SubtitleFont = .modern
    var rgb: Int = 0xffffff
    var scale: Double = 1
    var highlightWords: Bool?
    var baseline: Double = 0.23
}

struct Subtitle: Identifiable, Codable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
    var words: [TimedWord]?
    var translation: String?

    var displayText: String {
        guard let translation, !translation.isEmpty else { return text }
        return text + "\n" + translation
    }
    var hasRecordedWordTiming: Bool {
        guard let words, !words.isEmpty else { return false }
        return words.map(\.text).joined(separator: " ").split(whereSeparator: { $0.isWhitespace })
            == text.split(whereSeparator: { $0.isWhitespace })
    }
    var timedWords: [TimedWord] {
        if hasRecordedWordTiming, let words { return words }
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return parts.enumerated().map { i, word in
            let step = (end - start) / Double(parts.count)
            return TimedWord(text: word, start: start + Double(i) * step, end: start + Double(i + 1) * step)
        }
    }
    mutating func correctText(using regex: NSRegularExpression, replacement: String) {
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return }
        var timing = hasRecordedWordTiming ? words : nil
        // Work backwards so edits to later occurrences preserve the remaining UTF-16 offsets.
        for match in matches.reversed() {
            let source = text as NSString
            if var aligned = timing {
                var offset = 0, affected: [Int] = []
                var start = 0, end = 0
                for (i, word) in aligned.enumerated() {
                    let span = source.range(of: word.text, options: .literal, range: NSRange(location: offset, length: source.length - offset))
                    guard span.location != NSNotFound else { break }
                    offset = NSMaxRange(span)
                    if NSIntersectionRange(span, match.range).length > 0 {
                        if affected.isEmpty { start = span.location }
                        end = offset; affected.append(i)
                    }
                }
                if let a = affected.first, let b = affected.last, start <= match.range.location, end >= NSMaxRange(match.range) {
                    let group = source.substring(with: NSRange(location: start, length: end - start)) as NSString
                    let local = NSRange(location: match.range.location - start, length: match.range.length)
                    let parts = group.replacingCharacters(in: local, with: replacement).split(whereSeparator: { $0.isWhitespace })
                    if parts.count == affected.count {
                        for (index, part) in zip(affected, parts) { aligned[index].text = String(part) }
                    } else {
                        let lo = aligned[a].start, hi = aligned[b].end
                        let step = (hi - lo) / Double(max(1, parts.count))
                        aligned.replaceSubrange(a...b, with: parts.enumerated().map { i, part in
                            TimedWord(text: String(part), start: lo + Double(i) * step, end: lo + Double(i + 1) * step)
                        })
                    }
                    timing = aligned
                } else { timing = nil }
            }
            text = source.replacingCharacters(in: match.range, with: replacement)
        }
        words = timing
    }

    func highlightedRange(at time: Double) -> NSRange? {
        var offset = 0
        let string = text as NSString
        for word in timedWords {
            let range = string.range(of: word.text, options: [], range: NSRange(location: offset, length: string.length - offset))
            guard range.location != NSNotFound else { return nil }
            if time >= word.start && time < word.end { return range }
            offset = NSMaxRange(range)
        }
        return nil
    }
}

struct TimedWord: Codable, Equatable {
    var text: String
    var start: Double
    var end: Double
}

struct SpeechSpan: Codable, Equatable {
    var start: Double
    var end: Double
}

struct PolishedAudio: Codable, Equatable {
    var file: String
    var origin: Double
    var speech: [SpeechSpan]
    var originalLevel: Double
    var processedLevel: Double
}

struct FaceSample: Codable, Equatable {
    var time: Double
    var x: Double
    var y: Double
}

enum RollKind: String, Codable { case image, video }

struct Cutaway: Codable, Equatable, Identifiable {
    var id = UUID()
    var file: String
    var kind: RollKind
    var start: Double
    var end: Double
}

enum LogoCorner: String, Codable, CaseIterable {
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"
}
struct BrandPlacement: Codable, Equatable {
    var corner: LogoCorner = .topRight
    var baseline = 0.23
}
struct BrandKit: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = "My brand"
    var font: SubtitleFont = .modern
    var rgb = 0xffffff
    var logo: Data?
    var endCard = ""
    var placements = [String: BrandPlacement]()
    func placement(_ shape: FrameShape) -> BrandPlacement { placements[shape.rawValue] ?? BrandPlacement() }
}
struct BrandSubtitleOverrides: Codable, Equatable {
    var font: SubtitleFont?
    var rgb: Int?
    var heights = [String: Double]()
}

struct Segment: Identifiable, Codable, Equatable {
    var id = UUID()
    var file: String
    var sourceDuration: Double
    var start: Double = 0
    var end: Double
    var rate: Double = 1
    var grade = Grade()
    var framing: Framing?
    var formats: [String: Framing]?
    var cutaways: [Cutaway]?
    var polishedAudio: PolishedAudio?
    var moments: [Double]?
    var facePaths: [String: [FaceSample]]?
    var subtitles: [Subtitle]?
    var subtitleStyle: SubtitleStyle?
    var brandOverrides: BrandSubtitleOverrides?
    func subtitleAppearance(brand: BrandKit?, shape: FrameShape) -> SubtitleStyle {
        var style = subtitleStyle ?? SubtitleStyle()
        if let brand {
            style.font = brandOverrides?.font ?? brand.font
            style.rgb = brandOverrides?.rgb ?? brand.rgb
            style.baseline = brandOverrides?.heights[shape.rawValue] ?? brand.placement(shape).baseline
        }
        return style
    }
    func framing(for shape: FrameShape) -> Framing { formats?[shape.rawValue] ?? framing ?? Framing() }
    var visibleSubtitles: [Subtitle] {
        (subtitles ?? []).filter { $0.start < end && $0.end > start }.sorted { $0.start < $1.start }
    }
    var join: Join?
    var caption = ""
    var volume: Double = 1
    var duration: Double { (end - start) / rate }
    func isPlayable(from start: Double, to end: Double) -> Bool {
        let scale = Double(Cut.timescale)
        return (end * scale).rounded() > (start * scale).rounded() && ((end - start) / rate * scale).rounded() >= 1
    }
}

struct Cut: Identifiable, Codable, Equatable {
    static let timescale: Int32 = 60_000
    var id = UUID()
    var name: String
    var created = Date()
    var clips: [Segment]
    var shape: FrameShape
    var definition: Definition
    var recordedScript: Script?
    var takeSource: Segment?
    var brand: BrandKit?
    mutating func applyBrand(_ kit: BrandKit?) {
        brand = kit
        for i in clips.indices { clips[i].brandOverrides = nil }
    }
    var endCardDuration: Double { (brand?.endCard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? 0 : 2 }
    var postCopy: String?
    var music: String?
    var musicName: String?
    var musicVolume: Double = 0.25
    func exportFileName(for shape: FrameShape) -> String {
        let suffix = "-" + shape.rawValue.replacingOccurrences(of: ":", with: "x") + ".mp4"
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        var stem = ""
        let budget = 255 - suffix.utf8.count
        for character in clean.prefix(75) {
            guard stem.utf8.count + character.utf8.count <= budget else { break }
            stem.append(character)
        }
        return (stem.isEmpty ? "Take" : stem) + suffix
    }
    func overlap(after i: Int) -> Double {
        guard clips.indices.contains(i), clips.indices.contains(i + 1),
              let join = clips[i].join, join.style != .cut else { return 0 }
        let seconds = max(0, min(join.seconds, clips[i].duration / 2, clips[i + 1].duration / 2))
        // Two rounded-up half durations can extend an instruction beyond its clip.
        let scale = Double(Self.timescale)
        return floor(seconds * scale + 1e-9) / scale
    }
    var duration: Double {
        clips.indices.reduce(endCardDuration) { $0 + clips[$1].duration - overlap(after: $1) }
    }
    func offset(of id: UUID) -> Double {
        var time: Double = 0
        for i in clips.indices {
            if clips[i].id == id { break }
            time += clips[i].duration - overlap(after: i)
        }
        return time
    }
    /// All edit ranges are in source seconds relative to the video track start.
    mutating func replaceRange(in id: UUID, from lower: Double, to upper: Double, with replacement: Segment?) -> Bool {
        guard let i = clips.firstIndex(where: { $0.id == id }), lower.isFinite, upper.isFinite else { return false }
        let old = clips[i]
        let a = max(old.start, lower), b = min(old.end, upper)
        guard b > a else { return false }
        var pieces: [Segment] = []
        // Keep every playable remainder. Reject edits that leave less than half a timeline tick.
        guard old.isPlayable(from: a, to: b) else { return false }
        let leftLength = a - old.start, rightLength = old.end - b
        guard leftLength == 0 || old.isPlayable(from: old.start, to: a),
              rightLength == 0 || old.isPlayable(from: b, to: old.end) else { return false }
        if leftLength > 0 { var left = old; left.end = a; left.join = nil; pieces.append(left) }
        if var insert = replacement { insert.id = UUID(); insert.join = nil; pieces.append(insert) }
        if rightLength > 0 { var right = old; right.start = b; right.id = UUID(); pieces.append(right) }
        guard !pieces.isEmpty || clips.count > 1 else { return false }
        if !pieces.isEmpty { pieces[0].id = id; pieces[pieces.count - 1].join = old.join }
        clips.replaceSubrange(i...i, with: pieces)
        return true
    }
    mutating func split(_ id: UUID, at time: Double) -> UUID? {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return nil }
        let source = clips[i].start + (time - offset(of: id)) * clips[i].rate
        guard source - clips[i].start >= 0.1, clips[i].end - source >= 0.1 else { return nil }
        // Preserve both neighboring transitions when the split creates shorter clips.
        let leftDuration = (source - clips[i].start) / clips[i].rate
        let rightDuration = (clips[i].end - source) / clips[i].rate
        guard leftDuration + 1e-8 >= 2 * overlap(after: i - 1),
              rightDuration + 1e-8 >= 2 * overlap(after: i) else { return nil }
        var right = clips[i]
        right.id = UUID()
        right.start = source
        clips[i].end = source
        clips[i].join = nil
        clips.insert(right, at: i + 1)
        return right.id
    }
}

func clockText(_ seconds: Double, precise: Bool = false) -> String {
    let t = seconds.isFinite ? max(0, seconds) : 0
    let whole = Int(t)
    if precise { return String(format: "%02d:%02d.%d", whole / 60, whole % 60, Int(t * 10) % 10) }
    return String(format: "%02d:%02d", whole / 60, whole % 60)
}

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}


extension Framing {
    static func tracked(_ framing: Framing, path: [FaceSample]?, time: Double, image: CGSize, canvas: CGSize) -> Framing {
        guard let path, let first = path.first else { return framing }
        let next = path.firstIndex { $0.time >= time } ?? path.count - 1
        let b = path[next], a = next > 0 ? path[next - 1] : first
        let t = max(0, min(1, (time - a.time) / max(0.001, b.time - a.time)))
        let scale = max(canvas.width / image.width, canvas.height / image.height) * framing.zoom
        let w = image.width * scale, h = image.height * scale
        var result = framing
        if w - canvas.width > 1 { result.horizontal = max(-1, min(1, (2 * (a.x + (b.x - a.x) * t) - 1) * w / (w - canvas.width) + framing.horizontal)) }
        if h - canvas.height > 1 { result.vertical = max(-1, min(1, (2 * (a.y + (b.y - a.y) * t) - 1) * h / (h - canvas.height) + framing.vertical)) }
        return result
    }
}

extension Subtitle {
    static func active(in cues: [Subtitle], at time: Double) -> Subtitle? {
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time < cues[low - 1].end else { return nil }
        return cues[low - 1]
    }
}

enum SoundAdvice {
    static func result(room: Float, speech: Float, peak: Float) -> String {
        if peak >= -1 { return "Peaks are near clipping. Lower the input gain or move the microphone farther away." }
        if speech < -40 { return "Speech is too quiet. Move the microphone closer and repeat the check." }
        if room > -37 || speech - room < 12 { return "Background noise competes with your voice. Move to a quieter spot and check again." }
        return "Voice level and room noise are suitable for recording."
    }
}

enum TakeLines {
    static func sentences(_ text: String) -> [String] {
        var lines = [String](), current = ""
        for c in text {
            current.append(c)
            if c.isNewline || ".!?。！？".contains(c) {
                let line = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tokens(line).isEmpty { lines.append(line) }
                current = ""
            }
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tokens(last).isEmpty { lines.append(last) }
        return lines
    }
    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    // Only advance past a confidently matched line; later lines can still match a partial take.
    static func match(_ lines: [String], words: [Subtitle]) -> [Range<Double>?] {
        let spoken = words.flatMap { word in tokens(word.text).map { ($0, word.start, word.end) } }
        var cursor = 0
        return lines.map { line in
            let wanted = tokens(line)
            guard let first = wanted.first else { return nil }
            var best: (start: Int, last: Int, hits: Int)?
            for i in cursor..<spoken.count where spoken[i].0 == first {
                var last = i, hits = 1
                for token in wanted.dropFirst() {
                    let next = last + 1
                    if let j = (next..<min(spoken.count, next + 3)).first(where: { spoken[$0].0 == token }) { last = j; hits += 1 }
                }
                if hits > (best?.hits ?? 0) { best = (i, last, hits) }
                if hits == wanted.count { break }
            }
            guard let best, best.hits * 4 >= wanted.count * 3,
                  spoken[best.last].2 > spoken[best.start].1 else { return nil }
            cursor = best.last + 1
            return spoken[best.start].1..<spoken[best.last].2
        }
    }
}

struct TakeRange: Identifiable {
    var id: String { source.file }
    let shape: FrameShape
    let definition: Definition
    let source: Segment
    let name: String
    var from: Double
    var to: Double
    var excerpt: Segment {
        var clip = source
        clip.id = UUID(); clip.start = from; clip.end = to; clip.join = nil
        return clip
    }
    func assemble(_ clips: [Segment], named name: String) -> Cut {
        Cut(name: name, clips: clips, shape: shape, definition: definition)
    }

    static func recordings(for script: Script, in cuts: [Cut]) -> [TakeRange] {
        let linked = cuts.reversed().filter { $0.recordedScript?.id == script.id }
        let recordedFiles = Set(linked.compactMap { $0.takeSource?.file })
        var seen = Set<String>()
        var result = [TakeRange]()
        for cut in linked {
            let originals: [Segment]
            if let recorded = cut.takeSource {
                originals = [recorded]
            } else {
                // A manually linked edit can contain several trimmed pieces of one recording.
                originals = cut.clips.filter { !recordedFiles.contains($0.file) }.map {
                    Segment(file: $0.file, sourceDuration: $0.sourceDuration, end: $0.sourceDuration, grade: $0.grade)
                }
            }
            for clip in originals where seen.insert(clip.file).inserted {
                result.append(TakeRange(shape: cut.shape, definition: cut.definition, source: clip,
                                        name: "Take \(result.count + 1) · \(cut.name)", from: clip.start, to: clip.end))
            }
        }
        return result
    }
}

struct TranscriptLine: Identifiable {
    struct ID: Hashable { let clip: UUID; let cue: UUID }
    let clip: Segment
    let cue: Subtitle
    let offset: Double
    var id: ID { ID(clip: clip.id, cue: cue.id) }
    var start: Double { max(clip.start, cue.start) }
    var end: Double { min(clip.end, cue.end) }
    func timelineTime(_ source: Double) -> Double {
        offset + (min(end, max(start, source)) - clip.start) / clip.rate
    }
}

extension Cut {
    var transcript: [TranscriptLine] {
        var offset = 0.0, result: [TranscriptLine] = []
        for (i, clip) in clips.enumerated() {
            for cue in clip.visibleSubtitles where min(clip.end, cue.end) > max(clip.start, cue.start) {
                result.append(TranscriptLine(clip: clip, cue: cue, offset: offset))
            }
            offset += clip.duration - overlap(after: i)
        }
        return result
    }

    mutating func cutTranscript(_ first: TranscriptLine, through last: TranscriptLine) -> Bool {
        guard let a = clips.firstIndex(where: { $0.id == first.clip.id }),
              let b = clips.firstIndex(where: { $0.id == last.clip.id }), a <= b else { return false }
        var draft = self
        for i in (a...b).reversed() {
            let clip = clips[i]
            let start = i == a ? first.start : clip.start, end = i == b ? last.end : clip.end
            guard draft.replaceRange(in: clip.id, from: start, to: end, with: nil) else { return false }
        }
        self = draft
        return true
    }

    /// Split only the affected boundaries, leaving uncaptioned footage and the original media intact.
    mutating func moveTranscript(_ first: TranscriptLine, through last: TranscriptLine, before target: TranscriptLine) -> Bool {
        guard let a = clips.firstIndex(where: { $0.id == first.clip.id }),
              let b = clips.firstIndex(where: { $0.id == last.clip.id }),
              let d = clips.firstIndex(where: { $0.id == target.clip.id }), a <= b,
              a < b || first.start < last.end,
              d < a || d > b || (d == a && target.start < first.start) || (d == b && target.start >= last.end) else { return false }
        var moved: [Segment] = [], remainder: [Segment] = [], destination: Int?
        for (i, clip) in clips.enumerated() {
            var bounds = Set([clip.start, clip.end])
            if i == a { bounds.insert(first.start) }
            if i == b { bounds.insert(last.end) }
            if i == d { bounds.insert(target.start) }
            let sorted = bounds.sorted()
            for (start, end) in zip(sorted, sorted.dropFirst()) {
                guard clip.isPlayable(from: start, to: end) else { return false }
                var piece = clip
                if start != clip.start { piece.id = UUID() }
                piece.start = start; piece.end = end
                if end != clip.end { piece.join = nil }
                if i == d && start == target.start { destination = remainder.count }
                if (i > a || (i == a && start >= first.start)) && (i < b || (i == b && end <= last.end)) {
                    moved.append(piece)
                } else { remainder.append(piece) }
            }
        }
        guard let destination, !moved.isEmpty else { return false }
        remainder.insert(contentsOf: moved, at: destination)
        clips = remainder
        return true
    }

    func srt() -> String {
        func stamp(_ ms: Int) -> String {
            String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let ordered = transcript.sorted { $0.timelineTime($0.start) < $1.timelineTime($1.start) }
        var entries = [String]()
        for line in ordered {
            let body = line.cue.displayText.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
            guard !body.isEmpty else { continue }
            let start = Int((line.timelineTime(line.start) * 1000).rounded())
            let end = max(start + 1, Int((line.timelineTime(line.end) * 1000).rounded()))
            entries.append("\(entries.count + 1)\n\(stamp(start)) --> \(stamp(end))\n\(body)\n")
        }
        return entries.joined(separator: "\n")
    }

    mutating func correctTranscript(_ original: String, to replacement: String) {
        guard !original.isEmpty, !replacement.isEmpty else { return }
        let pattern = "(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: original) + "(?![\\p{L}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return }
        func corrected(_ text: String) -> String {
            regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
        }
        for i in clips.indices {
            guard var cues = clips[i].subtitles else { continue }
            for j in cues.indices {
                cues[j].correctText(using: regex, replacement: replacement)
                if let second = cues[j].translation { cues[j].translation = corrected(second) }
            }
            clips[i].subtitles = cues
        }
    }

    var duckingSpans: [SpeechSpan] {
        let total = duration
        var ranges: [SpeechSpan] = [], offset = 0.0
        for (i, clip) in clips.enumerated() {
            if clip.volume > 0 {
                for speech in clip.polishedAudio?.speech ?? [] {
                    let a = max(clip.start, speech.start), b = min(clip.end, speech.end)
                    if b > a { ranges.append(SpeechSpan(start: max(0, offset + (a - clip.start) / clip.rate - 0.12), end: min(total, offset + (b - clip.start) / clip.rate + 0.2))) }
                }
            }
            offset += clip.duration - overlap(after: i)
        }
        var merged: [SpeechSpan] = []
        for span in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, span.start <= last.end + 0.2 {
                merged[merged.count - 1].end = max(last.end, span.end)
            } else { merged.append(span) }
        }
        return merged
    }
}

struct RehearsalProgress {
    private(set) var line = 0
    private(set) var starts: [Int: Double] = [0: 0]

    static func lineOffsets(_ lines: [String], in script: String) -> [Int] {
        let source = script as NSString
        var end = 0, result: [Int] = []
        for line in lines {
            let range = source.range(of: line, options: .literal, range: NSRange(location: end, length: source.length - end))
            guard range.location != NSNotFound else { break }
            result.append(range.location)
            end = NSMaxRange(range)
        }
        return result
    }
    mutating func advance(to next: Int, at seconds: Double) {
        guard next > line else { return }
        line = next; starts[next] = seconds
    }
    mutating func heard(offset: Int, lineOffsets: [Int], at seconds: Double) {
        if let next = lineOffsets.lastIndex(where: { $0 <= offset }) { advance(to: next, at: seconds) }
    }
    mutating func finish(at seconds: Double, lineCount: Int, interrupted: Bool) {
        if !interrupted && line == lineCount - 1 { advance(to: lineCount, at: seconds) }
    }
}

struct RehearsalReport {
    let wordCount: Int
    let targetSeconds: Int
    let elapsed: Double
    let starts: [Int: Double]
    var targetPace: Double { Double(wordCount) * 60 / Double(max(1, targetSeconds)) }
    var wordsToTrim: Int {
        guard elapsed.isFinite, elapsed > Double(targetSeconds) else { return 0 }
        return min(wordCount, Int(ceil(Double(wordCount) * (elapsed - Double(targetSeconds)) / elapsed)))
    }
    func lineDuration(_ index: Int) -> Double? {
        guard let a = starts[index], let b = starts[index + 1], b > a else { return nil }
        return b - a
    }
}

@MainActor
final class RecordingCountdown {
    private var task: Task<Void, Never>?
    private var tick: ((Int?) -> Void)?

    func updateReadiness(_ ready: Bool) {
        if !ready { cancel() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        tick?(nil)
        tick = nil
    }

    func start(seconds: Int, tick: @escaping (Int?) -> Void, record: @escaping () -> Void) {
        cancel()
        guard seconds > 0 else { record(); return }
        self.tick = tick
        tick(seconds)
        task = Task {
            for remaining in (0..<seconds).reversed() {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if remaining > 0 { tick(remaining) }
            }
            self.tick = nil
            self.task = nil
            tick(nil)
            record()
        }
    }
}
