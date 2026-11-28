import Foundation

enum CreativeChecks {
    static func run() throws {
        try production()
        try transcriptEditing()
        transcriptEdgeCases()
        rehearsalTracking()
        try comparisonAndGenerationRecovery()
        try stagedFileOwnership()
        try providers()
        try subtitlesAndRetakes()
        try legacyAndFormats()
        voiceMatching()
        randomizedTimeline()
    }
    private static func transcriptEditing() throws {
        let report = RehearsalReport(wordCount: 100, targetSeconds: 60, elapsed: 80, starts: [0: 0, 1: 12, 3: 80])
        precondition(report.wordsToTrim == 25 && report.targetPace == 100 && report.lineDuration(0) == 12 && report.lineDuration(1) == nil)
        let intro = Subtitle(start: 0, end: 1, text: "Say Finn Finn", words: [
            TimedWord(text: "Say", start: 0, end: 0.2),
            TimedWord(text: "Finn", start: 0.3, end: 0.5),
            TimedWord(text: "Finn", start: 0.6, end: 0.9)], translation: "Hola Finn")
        let middle = Subtitle(start: 2, end: 3, text: "The second line.")
        let end = Subtitle(start: 4, end: 5, text: "Finnish ending")
        precondition(intro.highlightedRange(at: 0.7) == NSRange(location: 9, length: 4))
        precondition(intro.highlightedRange(at: 0.55) == nil && middle.timedWords.count == 3)
        var clip = Segment(file: "movie.mov", sourceDuration: 6, end: 6)
        clip.subtitles = [intro, middle, end]
        clip.rate = 2
        clip.polishedAudio = PolishedAudio(file: "voice.m4a", origin: -0.1,
            speech: [SpeechSpan(start: 1, end: 2), SpeechSpan(start: 2.1, end: 3)], originalLevel: 0.03, processedLevel: 0.12)
        var cut = Cut(name: "Test", clips: [clip], shape: .vertical, definition: .hd)
        precondition(cut.srt().contains("00:00:00,000 --> 00:00:00,500\nSay Finn Finn\nHola Finn"))
        precondition(cut.duckingSpans.count == 1 && abs(cut.duckingSpans[0].start - 0.38) < 0.00001 && cut.duckingSpans[0].end == 1.7)
        let lines = cut.transcript
        precondition(cut.moveTranscript(lines[1], through: lines[2], before: lines[0]))
        precondition(cut.duration == 3 && cut.clips.map(\.start) == [2, 0, 5] && Set(cut.clips.map(\.id)).count == 3)
        precondition(cut.transcript.map { $0.cue.text } == [middle.text, end.text, intro.text])
        cut.correctTranscript("Finn", to: "Fynn")
        precondition(cut.transcript.map { $0.cue.text } == [middle.text, end.text, "Say Fynn Fynn"])
        precondition(cut.transcript.last?.cue.translation == "Hola Fynn")
        precondition(cut.transcript.last?.cue.timedWords.last?.start == 0.6)
        var shortened = cut
        precondition(shortened.cutTranscript(shortened.transcript[0], through: shortened.transcript[1]))
        precondition(shortened.transcript.count == 1 && shortened.duration == 1.5)
        let before = cut
        precondition(!cut.moveTranscript(cut.transcript[0], through: cut.transcript[1], before: cut.transcript[0]) && cut == before)
        try cut.restoreMediaNames(["movie.mov": "restored.mov", "voice.m4a": "restored.m4a"])
        precondition(cut.mediaFiles == ["restored.mov", "restored.m4a"])
        let saved = try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut))
        precondition(saved == cut)
    }
    private static func transcriptEdgeCases() {
        let text = "🎬 Say Bay Reed today"
        let words = [("🎬", 0.0, 0.1), ("Say", 0.2, 0.4), ("Bay", 1.0, 1.2), ("Reed", 2.0, 2.2), ("today", 5.0, 6.0)].map {
            TimedWord(text: $0.0, start: $0.1, end: $0.2)
        }
        var clip = Segment(file: "take.mov", sourceDuration: 8, end: 8)
        clip.subtitles = [Subtitle(start: 0, end: 6, text: text, words: words)]
        var cut = Cut(name: "Correction", clips: [clip], shape: .vertical, definition: .hd)
        cut.correctTranscript("Bay Reed", to: "Baye Reid")
        var cue = cut.transcript[0].cue
        precondition(cue.hasRecordedWordTiming && cue.timedWords.map(\.start) == words.map(\.start))
        precondition(cue.highlightedRange(at: 2.1) == (cue.text as NSString).range(of: "Reid"))
        cut.correctTranscript("Baye Reid", to: "Baird")
        cue = cut.transcript[0].cue
        precondition(cue.timedWords[2] == TimedWord(text: "Baird", start: 1, end: 2.2))
        precondition(cue.timedWords.last == words.last)

        clip.subtitles = [Subtitle(start: 0.000001, end: 0.5, text: "First"), Subtitle(start: 2, end: 3, text: "Second")]
        cut.clips = [clip]
        let rows = cut.transcript, before = cut
        precondition(!cut.moveTranscript(rows[1], through: rows[1], before: rows[0]) && cut == before)
        clip.subtitles = [Subtitle(start: 0, end: 0.2, text: " "), Subtitle(start: 2, end: 2.0002, text: "One\r\n  \r\nTwo", translation: "Deux")]
        cut.clips = [clip]
        precondition(cut.srt() == "1\n00:00:02,000 --> 00:00:02,001\nOne\nTwo\nDeux\n")
    }

    private static func rehearsalTracking() {
        let script = "🎬 Start.\nRepeat! Repeat! Finish."
        let lines = TakeLines.sentences(script)
        let offsets = RehearsalProgress.lineOffsets(lines, in: script)
        precondition(offsets.count == 4 && offsets[1] < offsets[2])
        var read = RehearsalProgress()
        read.heard(offset: offsets[2], lineOffsets: offsets, at: 6)
        read.heard(offset: offsets[1], lineOffsets: offsets, at: 7)
        precondition(read.line == 2 && read.starts == [0: 0, 2: 6])
        read.heard(offset: offsets[3], lineOffsets: offsets, at: 9)
        read.finish(at: 10, lineCount: 4, interrupted: true)
        precondition(read.line == 3 && read.starts[4] == nil)
        read.finish(at: 12, lineCount: 4, interrupted: false)
        precondition(read.line == 4 && read.starts[4] == 12)
    }

    private static func comparisonAndGenerationRecovery() throws {
        let script = Script(title: "Intro", body: "First. Last.")
        var head = Segment(file: "speech.mov", sourceDuration: 12, start: 1, end: 4)
        head.rate = 2
        var tail = head
        tail.id = UUID(); tail.start = 8; tail.end = 11
        let linked = Cut(name: "Linked", clips: [head, tail], shape: .horizontal, definition: .uhd, recordedScript: script)
        let unrelated = Cut(name: "Other", clips: [head], shape: .square, definition: .hd)
        let takes = TakeRange.recordings(for: script, in: [unrelated, linked])
        precondition(takes.count == 1 && takes[0].from == 0 && takes[0].to == 12 && takes[0].source.rate == 1)
        let select = takes[0].assemble([takes[0].excerpt], named: "Select")
        precondition(select.shape == .horizontal && select.definition == .uhd)
        var recorded = linked
        recorded.takeSource = tail; recorded.shape = .vertical
        let original = TakeRange.recordings(for: script, in: [recorded, linked])
        precondition(original.count == 1 && original[0].source == tail && original[0].shape == .vertical)

        let suite = UUID().uuidString, key = "phrase"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func receipt(_ id: String) -> PendingRoll {
            let url = URL(string: "https://queue.fal.run/jobs/" + id)!
            return PendingRoll(job: FalJob(status_url: url, response_url: url, cancel_url: url), kind: .video, prompt: "Ocean")
        }
        let first = receipt("first"), replacement = receipt("replacement")
        try first.store(key, in: defaults)
        let resumed = try PendingRoll.read(key, from: defaults)
        precondition(resumed?.job == first.job && resumed?.kind == .video && resumed?.prompt == "Ocean")
        try replacement.store(key, in: defaults)
        PendingRoll.clear(key, matching: first.job, in: defaults)
        let retained = try PendingRoll.read(key, from: defaults)
        precondition(retained?.job == replacement.job)
        PendingRoll.clear(key, matching: replacement.job, in: defaults)
        let committed = try PendingRoll.read(key, from: defaults)
        precondition(committed == nil)
    }
    private static func production() throws {
        let lines = TakeLines.sentences("First take!\nAgain now.\nAgain now.")
        let tokens = ["first", "take", "again", "now", "again", "now"].enumerated().map {
            Subtitle(start: Double($0.offset), end: Double($0.offset) + 0.5, text: $0.element)
        }
        precondition(TakeLines.match(lines, words: tokens) == [0..<1.5, 2..<3.5, 4..<5.5])
        precondition(TakeLines.match(["No match here", "Again now"], words: tokens) == [nil, 2..<3.5])
        precondition(SoundAdvice.result(room: -58, speech: -15, peak: -0.2).contains("clipping"))
        precondition(SoundAdvice.result(room: -58, speech: -42, peak: -35).contains("quiet"))
        precondition(SoundAdvice.result(room: -29, speech: -21, peak: -10).contains("noise"))
        precondition(SoundAdvice.result(room: -58, speech: -19, peak: -7).contains("suitable"))
        let photo = try RollRequest.mediaResult(Data(#"{"images":[{"url":"https://media.example/trees.jpg"}]}"#.utf8), kind: .image)
        let movie = try RollRequest.mediaResult(Data(#"{"video":{"url":"https://media.example/trees.mp4"}}"#.utf8), kind: .video)
        let bytes = try RollRequest.openAIResult(Data(#"{"data":[{"b64_json":"AQID"}]}"#.utf8))
        precondition(photo.lastPathComponent == "trees.jpg" && movie.lastPathComponent == "trees.mp4" && bytes == Data([1,2,3]))
        precondition((try? RollRequest.mediaResult(Data(#"{"images":[]}"#.utf8), kind: .image)) == nil)
        let openAI = try RollRequest.openAIImage(prompt: "Sunlit trees", shape: .vertical, key: "fixture")
        let imageBody = try JSONDecoder().decode([String: String].self, from: openAI.httpBody!)
        precondition(openAI.url?.host == "api.openai.com" && imageBody["size"] == "1024x1536" && imageBody["model"] == "gpt-image-1.5")
        for kind in [RollKind.image, .video] {
            for shape in FrameShape.allCases {
                let req = try RollRequest.submit(kind: kind, prompt: "Sunlit trees", shape: shape, key: "fixture")
                let json = try JSONDecoder().decode([String: String].self, from: req.httpBody!)
                precondition(req.url?.host == "queue.fal.run" && req.httpMethod == "POST")
                precondition(req.value(forHTTPHeaderField: "Authorization") == "Key fixture")
                precondition(json["prompt"] == "Sunlit trees")
                if kind == .video { precondition(json["duration"] == "5" && json["aspect_ratio"] == shape.rawValue && req.url?.path == "/wan/v2.6/text-to-video") }
                else { precondition(json["image_size"] != nil && req.url?.path == "/fal-ai/flux/schnell") }
            }
        }
        precondition((try? RollRequest.queueRequest(URL(string: "https://elsewhere.example")!, method: "GET", key: "fixture", body: nil)) == nil)
        var clip = Segment(file: "voice.mov", sourceDuration: 8, end: 8)
        clip.cutaways = [Cutaway(file: "trees.jpg", kind: .image, start: 1, end: 3), Cutaway(file: "air.mov", kind: .video, start: 4, end: 7)]
        clip.moments = [2.1]
        var kit = BrandKit(); kit.endCard = "Thank you"; kit.placements["9:16"] = BrandPlacement(corner: .bottomLeft, baseline: 0.35)
        var cut = Cut(name: "Select", clips: [clip], shape: .vertical, definition: .hd, takeSource: Segment(file: "original.mov", sourceDuration: 8, end: 8), brand: kit)
        precondition(cut.duration == 10 && kit.placement(.vertical).corner == .bottomLeft && kit.placement(.horizontal).corner == .topRight)
        precondition(cut.split(clip.id, at: 5.5) != nil && cut.duration == 10)
        precondition(cut.mediaFiles == ["voice.mov", "original.mov", "trees.jpg", "air.mov"])
        let names = Dictionary(uniqueKeysWithValues: cut.mediaFiles.map { ($0, "restored-" + $0) })
        try cut.restoreMediaNames(names)
        precondition(cut.mediaFiles == Set(names.values) && cut.clips[1].cutaways?.last?.start == 4)
        cut.clips[0].brandOverrides = BrandSubtitleOverrides(font: .mono, rgb: 0x888888, heights: ["9:16":0.48])
        precondition(cut.clips[0].subtitleAppearance(brand: kit, shape: .vertical).baseline == 0.48)
        precondition(cut.clips[0].subtitleAppearance(brand: kit, shape: .horizontal).baseline == 0.23)
        cut.applyBrand(kit)
        precondition(cut.clips[0].brandOverrides == nil && cut.clips[0].subtitleAppearance(brand: kit, shape: .vertical).baseline == 0.35)
        let saved = try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut))
        precondition(saved == cut)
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
        let captions = #"["¡Hola!","静かな朝"]"#
        for reply in [captions, "```json\n" + captions + "\n```", " ```JSON\r\n" + captions + "\r\n``` "] {
            let values = try ProviderWire.translations(from: reply, count: 2)
            precondition(values == ["¡Hola!", "静かな朝"])
        }
        for reply in ["[]", #"["one"," "]"#, "```json\n" + captions, captions + " extra"] {
            do { _ = try ProviderWire.translations(from: reply, count: 2); preconditionFailure("Invalid caption batch accepted") } catch {}
        }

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
