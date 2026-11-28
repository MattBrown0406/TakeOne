import AVFoundation
import CoreImage
import Speech
import Vision
import NaturalLanguage

enum ContentAnalysis {
    static func speechPermission() async throws {
        let auth = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard auth == .authorized else { throw StudioError("Enable Speech Recognition for Take One in Settings to use automatic transcription.") }
    }

    /// Export short audio windows. Recognition timestamps then have a known origin even on edited or offset movie tracks.
    static func transcribe(_ clip: Segment, wordTiming: Bool = false) async throws -> [Subtitle] {
        try await speechPermission()
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw StudioError("On-device speech recognition is unavailable for the current language. You can add subtitles manually.")
        }
        let asset = AVURLAsset(url: Vault.url(clip.file))
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw StudioError("This clip has no recorded speech track.") }
        let origin = try await video.load(.timeRange).start.seconds
        let range = try await audio.load(.timeRange)
        var at = max(clip.start, range.start.seconds - origin)
        let end = min(clip.end, range.end.seconds - origin)
        var cues: [Subtitle] = []
        while end - at > 0.03 {
            try Task.checkCancellation()
            let stop = min(end, at + 45)
            let composition = AVMutableComposition()
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw StudioError("Could not read clip audio.") }
            try track.insertTimeRange(CMTimeRange(start: mediaTime(origin + at), duration: mediaTime(stop - at)), of: audio, at: .zero)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else { throw StudioError("Could not prepare audio.") }
            exporter.outputURL = url; exporter.outputFileType = .m4a
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? StudioError("Audio preparation failed.") }
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            let segments = try await RecognitionPass().run(recognizer, request)
            var phrase: Subtitle?
            for word in segments {
                let start = max(at, min(stop, at + word.timestamp))
                let finish = min(stop, start + max(0.07, word.duration))
                guard finish > start else { continue }
                if wordTiming { cues.append(Subtitle(start: start, end: finish, text: word.substring)); continue }
                if let current = phrase, start - current.end > 0.55 || finish - current.start > 3.6 || current.text.count + word.substring.count > 48 {
                    cues.append(current); phrase = nil
                }
                let timing = TimedWord(text: word.substring, start: start, end: finish)
                if phrase == nil { phrase = Subtitle(start: start, end: finish, text: word.substring, words: [timing]) }
                else { phrase?.end = finish; phrase?.text += " " + word.substring; phrase?.words?.append(timing) }
            }
            if let phrase { cues.append(phrase) }
            at = stop
        }
        return cues
    }

    static func images(_ clip: Segment, count: Int) async throws -> [(Double, CGImage)] {
        let asset = AVURLAsset(url: Vault.url(clip.file))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let start = try await track.load(.timeRange).start
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = mediaTime(0.08)
        generator.requestedTimeToleranceAfter = mediaTime(0.08)
        var result: [(Double, CGImage)] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let t = clip.start + (clip.end - clip.start) * (Double(index) + 0.5) / Double(count)
            if let frame = try? await generator.image(at: CMTimeAdd(start, mediaTime(t))) { result.append((t, frame.image)) }
        }
        return result
    }
    static func facePath(_ clip: Segment) async throws -> [FaceSample] {
        var samples: [FaceSample] = []
        for (time, frame) in try await images(clip, count: min(30, max(2, Int(ceil(clip.duration))))) {
            let request = VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(cgImage: frame).perform([request])
            if let box = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width })?.boundingBox {
                samples.append(FaceSample(time: time, x: box.midX, y: 1 - box.midY))
            }
        }
        return samples
    }

    static func labels(_ clip: Segment, shape: FrameShape) async throws -> [String] {
        var scores: [String: Float] = [:]
        for (time, frame) in try await images(clip, count: 3) {
            let size = shape.size(.hd)
            let bounds = CGRect(origin: .zero, size: CGSize(width: size.width / 4, height: size.height / 4))
            let source = CIImage(cgImage: frame)
            let framing = Framing.tracked(clip.framing(for: shape), path: clip.facePaths?[shape.rawValue], time: time, image: source.extent.size, canvas: bounds.size)
            let crop = FrameLayer.crop(source, to: bounds, framing: framing)
            let request = VNClassifyImageRequest()
            try VNImageRequestHandler(ciImage: crop).perform([request])
            for item in (request.results ?? []).prefix(4) where item.confidence > 0.2 {
                scores[item.identifier.replacingOccurrences(of: "_", with: " "), default: 0] += item.confidence
            }
        }
        return scores.sorted { $0.value > $1.value }.prefix(5).map(\.key)
    }

    static func localTags(text: String, labels: [String]) -> String {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        var candidates: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .noun || tag == .personalName || tag == .placeName { candidates.append(String(text[range])) }
            return true
        }
        var seen = Set<String>()
        return (candidates + labels).compactMap { word -> String? in
            let token = word.capitalized.filter { $0.isLetter || $0.isNumber }
            guard token.count > 2, seen.insert(token.lowercased()).inserted else { return nil }
            return "#" + token
        }.prefix(6).joined(separator: " ")
    }
}

private final class RecognitionPass: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?
    private var waiter: CheckedContinuation<[SFTranscriptionSegment], Error>?
    private var stopped = false
    func run(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechRecognitionRequest) async throws -> [SFTranscriptionSegment] {
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(100)) } catch { return }
            self.finish(.failure(StudioError("Speech recognition timed out. Try a shorter clip.")))
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if stopped { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                waiter = continuation
                lock.unlock()
                let next = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal { self.finish(.success(result.bestTranscription.segments)) }
                    else if let error {
                        if (error as NSError).domain == "kAFAssistantErrorDomain" && (error as NSError).code == 1110 { self.finish(.success([])) }
                        else { self.finish(.failure(error)) }
                    }
                }
                lock.lock()
                let finished = stopped
                if !finished { task = next }
                lock.unlock()
                if finished { next.cancel() }
            }
        } onCancel: { self.finish(.failure(CancellationError())) }
    }
    private func finish(_ result: Result<[SFTranscriptionSegment], Error>) {
        lock.lock()
        stopped = true
        let continuation = waiter, active = task
        waiter = nil; task = nil
        lock.unlock()
        if case .failure = result { active?.cancel() }
        continuation?.resume(with: result)
    }
}
