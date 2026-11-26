import Foundation

enum CreativeChecks {
    static func run() throws {
        try stagedFileOwnership()
        try providers()
        try subtitlesAndRetakes()
        try legacyAndFormats()
        voiceMatching()
        randomizedTimeline()
    }
    private static func stagedFileOwnership() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("Media")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("original.mov")
        try Data([1, 2, 3]).write(to: source)

        var temporary: StagedMedia? = try StagedMedia(copying: source, into: directory)
        let abandoned = temporary!.url
        precondition(manager.fileExists(atPath: abandoned.path))
        temporary = nil
        precondition(!manager.fileExists(atPath: abandoned.path) && manager.fileExists(atPath: source.path))

        let kept: URL
        do {
            let staged = try StagedMedia(copying: source, into: directory)
            kept = staged.url; staged.keep()
        }
        let contents = try Data(contentsOf: kept)
        precondition(contents == Data([1, 2, 3]))
        let clip = Segment(file: kept.lastPathComponent, sourceDuration: 1, end: 1)
        var other = Cut(name: "Shared", clips: [clip], shape: .vertical, definition: .hd)
        let soundtrack = "sound.m4a"
        try Data().write(to: directory.appendingPathComponent(soundtrack))
        other.music = soundtrack
        let folder = directory.appendingPathComponent("keep-folder")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        var removed = Set([clip.file, soundtrack, "../original.mov", ".", "keep-folder", "already-absent.mov"])
        Vault.release(&removed, usedBy: [other], in: directory)
        precondition(removed.isEmpty && manager.fileExists(atPath: kept.path))
        precondition(manager.fileExists(atPath: directory.appendingPathComponent(soundtrack).path))
        removed = other.mediaFiles
        Vault.release(&removed, usedBy: [], in: directory)
        precondition(removed.isEmpty && !manager.fileExists(atPath: kept.path))
        precondition(!manager.fileExists(atPath: directory.appendingPathComponent(soundtrack).path))
        precondition(manager.fileExists(atPath: folder.path) && manager.fileExists(atPath: source.path))
    }

    private static func providers() throws {
        for provider in AIProvider.allCases {
            let standIn = UUID().uuidString
            let request = try ProviderWire.request(provider, model: "test-model", key: standIn, system: "rules", content: "spoken words")
            precondition(request.httpMethod == "POST" && request.url?.scheme == "https")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains(standIn))
            precondition(body["model"] as? String == "test-model")
            let messages = body["messages"] as! [[String: String]]
            precondition(messages.last?["content"] == "spoken words")
            let good: String
            if provider == .anthropic {
                precondition(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
                precondition(request.value(forHTTPHeaderField: "x-api-key") == standIn && request.value(forHTTPHeaderField: "Authorization") == nil)
                precondition(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01" && body["system"] as? String == "rules")
                good = #"{"content":[{"type":"thinking","thinking":"private"},{"type":"text","text":"Hello"},{"type":"text","text":" world"}],"stop_reason":"end_turn"}"#
            } else {
                precondition(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + standIn && request.value(forHTTPHeaderField: "x-api-key") == nil)
                precondition(messages.first == ["role":"system","content":"rules"])
                good = #"{"choices":[{"message":{"content":"Hello world"},"finish_reason":"stop"}]}"#
            }
            let answer = try ProviderWire.text(provider, status: 200, data: Data(good.utf8))
            precondition(answer == "Hello world")
            for status in [302, 400, 401, 403, 404, 429, 500] {
                do { _ = try ProviderWire.text(provider, status: status, data: Data(standIn.utf8)); preconditionFailure("Unsuccessful HTTP response accepted") }
                catch { precondition(!error.localizedDescription.contains(standIn)) }
            }
            let truncated = good.replacingOccurrences(of: "end_turn", with: "max_tokens").replacingOccurrences(of: #""stop""#, with: #""length""#)
            for invalid in ["{}", "[]", "", truncated] {
                do { _ = try ProviderWire.text(provider, status: 200, data: Data(invalid.utf8)); preconditionFailure("Unusable provider text accepted") } catch {}
            }
        }
        let json = ##"{"caption":"A coffee lesson","hashtags":["#Coffee","coffee","Cold Brew","!"],"edits":[{"clip":1,"reason":"Skip lead-in","trimStart":2,"rate":1.25,"look":"Silver"}]}"##
        let proposal = try JSONDecoder().decode(CopyProposal.self, from: Data(json.utf8))
        precondition(proposal.post == "A coffee lesson\n\n#Coffee #ColdBrew")
        let clip = Segment(file: "take.mov", sourceDuration: 8, start: 1, end: 7)
        let edit = proposal.edits[0]
        precondition(edit.revised(clip)?.grade.look == .monochrome && edit.revised(clip)?.start == 2)
        for value in [-2.0, 0.0, 6.99, 8.0, .nan, .infinity] {
            var test = edit; test.trimStart = value; precondition(test.revised(clip) == nil)
        }
        var bad = edit; bad.rate = 0; precondition(bad.revised(clip) == nil)
        bad = edit; bad.look = "foreign"; precondition(bad.revised(clip) == nil)
    }
    private static func subtitlesAndRetakes() throws {
        var clip = Segment(file: "first.mov", sourceDuration: 8, end: 8)
        let a = Subtitle(start: 1, end: 2, text: "First phrase")
        let b = Subtitle(start: 3, end: 4, text: "Second phrase")
        clip.subtitles = [b, a]; clip.subtitleStyle = SubtitleStyle(font: .editorial, rgb: 0x00ccff, scale: 1.3, baseline: 0.35)
        for (t, expected) in [(0.999, nil), (1.0, a.id), (1.9999, a.id), (2.0, nil), (2.999, nil), (3.0, b.id), (4.0, nil)] as [(Double, UUID?)] {
            precondition(Subtitle.active(in: clip.visibleSubtitles, at: t)?.id == expected)
        }
        clip.rate = 2
        var cut = Cut(name: "Subtitles", clips: [clip], shape: .vertical, definition: .hd)
        let base = cut
        precondition(cut.replaceRange(in: clip.id, from: 1, to: 2, with: nil))
        precondition(cut.duration == 3.5 && cut.clips.count == 2 && Set(cut.clips.map(\.id)).count == 2)
        precondition(cut.clips[0].visibleSubtitles.isEmpty && cut.clips[1].visibleSubtitles == [b])
        precondition(cut.clips[1].subtitleStyle == clip.subtitleStyle)
        cut = base
        var retake = Segment(file: "retake.mov", sourceDuration: 2, end: 2)
        retake.subtitles = [Subtitle(start: 0, end: 2, text: a.text)]
        precondition(cut.replaceRange(in: clip.id, from: 1, to: 2, with: retake))
        precondition(cut.clips.map(\.file) == ["first.mov","retake.mov","first.mov"] && cut.duration == 5.5)
        precondition(base.duration == 4 && base.clips.count == 1)
        cut = base
        for bounds in [(1.0, 1.0), (4, 1), (9, 10), (-2, -1), (0, 8)] {
            precondition(!cut.replaceRange(in: clip.id, from: bounds.0, to: bounds.1, with: nil) && cut == base)
        }
    }
    private static func legacyAndFormats() throws {
        var clip = Segment(file: "clip.mov", sourceDuration: 8, end: 8)
        let legacy = Cut(name: "Existing cut", clips: [clip], shape: .vertical, definition: .uhd)
        let recovered = try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(legacy))
        precondition(recovered.postCopy == nil && recovered.clips[0].subtitles == nil)
        clip.framing = Framing(zoom: 1.5)
        clip.formats = ["9:16": Framing(zoom: 2.5)]
        precondition(clip.framing(for: .vertical).zoom == 2.5 && clip.framing(for: .horizontal).zoom == 1.5)
        let frames = [FaceSample(time: 0, x: 0.1, y: 0.5), FaceSample(time: 2, x: 0.9, y: 0.5)]
        for (time, expected) in [(-1.0, -1.0), (1.0, 0.0), (5.0, 1.0)] {
            let crop = Framing.tracked(Framing(), path: frames, time: time, image: CGSize(width: 1920, height: 1080), canvas: CGSize(width: 1080, height: 1920))
            precondition(abs(crop.horizontal - expected) < 0.001 && crop.vertical == 0)
        }
        var saved = legacy; saved.clips = [clip]; saved.postCopy = "A story #Film"
        let restored = try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(saved))
        precondition(saved == restored)
    }
    private static func voiceMatching() {
        var matcher = ScriptMatcher("🎬 Café on the coast. Today we film on the coast again.")
        let text = "🎬 Café on the coast. Today we film on the coast again." as NSString
        precondition(matcher.locate("cafe") == text.range(of: "Café").location)
        precondition(matcher.locate("today we film") == text.range(of: "film").location)
        precondition(matcher.locate("film on the coast") == text.range(of: "coast", options: .backwards).location)
        precondition(matcher.locate("Café on the coast") == text.range(of: "coast").location)
        precondition(matcher.locate("unrelated") == nil)
    }
    private static func randomizedTimeline() {
        var seed = UInt64(ProcessInfo.processInfo.environment["TAKEONE_AUDIT_SEED"] ?? "") ?? 684231
        func sample() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        for _ in 0..<1500 {
            var clips: [Segment] = []
            for _ in 0..<Int(2 + sample() * 7) {
                let duration = 0.11 + 9 * sample()
                var clip = Segment(file: "clip.mov", sourceDuration: duration, end: duration)
                clip.rate = sample() > 0.5 ? 2 : 0.5
                clip.join = Join(style: .dissolve, seconds: 0.1 + 1.9 * sample())
                clips.append(clip)
            }
            var cut = Cut(name: "Test", clips: clips, shape: .vertical, definition: .hd)
            for i in clips.indices {
                let enter = cut.overlap(after: i - 1), exit = cut.overlap(after: i)
                precondition(enter + exit <= clips[i].duration + 1e-9)
                let scale = Double(Cut.timescale)
                precondition((enter * scale).rounded() + (exit * scale).rounded() <= (clips[i].duration * scale).rounded())
            }
            let i = Int(sample() * Double(clips.count)), before = cut
            let t = cut.offset(of: clips[i].id) + sample() * clips[i].duration
            if cut.split(clips[i].id, at: t) != nil {
                precondition(abs(before.duration - cut.duration) < 1e-7)
                precondition(Set(cut.clips.map(\.id)).count == cut.clips.count)
            } else { precondition(cut == before) }
        }
    }
}
