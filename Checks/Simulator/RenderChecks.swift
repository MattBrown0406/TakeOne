import AVFoundation
import UIKit

/// Run on a booted iOS Simulator using Checks/render-on-simulator.sh.
@main
enum RenderChecks {
    static func main() async throws {
        try await MainActor.run { try restoredScripts() }
        let first = try Vault.newURL(ext: "mov")
        let second = try Vault.newURL(ext: "mov")
        defer { for file in [first, second] { try? FileManager.default.removeItem(at: file) } }
        try await makeMovie(first, red: true)
        try await makeMovie(second, red: false)
        try await addTone(to: first)
        let env = ProcessInfo.processInfo.environment
        let selected = env["TAKEONE_RENDER_CASE"] ?? (env["TAKEONE_CREATOR_CHECK"] == "1" ? "Creator" : nil)
        if selected == nil || selected == "Capture" { try await captureRecovery(first) }
        if selected == "Capture" {
            if let path = env["TAKEONE_RELAUNCH_ROOT"] {
                let root = URL(fileURLWithPath: path, isDirectory: true)
                let media = root.appendingPathComponent("Media", isDirectory: true)
                try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
                let take = RecordingReceipt(grade: Grade(), name: "Simulator relaunch fixture")
                try take.persist(in: root.appendingPathComponent("PendingRecordings"))
                try FileManager.default.copyItem(at: first, to: media.appendingPathComponent(take.movie.lastPathComponent))
            }
            return
        }
        if selected == nil || selected == "Creator" { try await creatorTools(first) }
        if selected == nil || selected == "4K" { try await horizontalExport(first) }
        if selected == "Creator" || selected == "4K" { return }
        if let selected { precondition(TransitionStyle(rawValue: selected) != nil, "Unknown transition") }
        let still = try Vault.newURL(ext: "png")
        defer { try? FileManager.default.removeItem(at: still) }
        try swatch(.yellow).write(to: still)
        var a = try await inspectMovie(first).0
        let b = try await inspectMovie(second).0
        a.subtitles = [Subtitle(start: 0.2, end: 0.55, text: "Colored subtitle")]
        a.subtitleStyle = SubtitleStyle(font: .editorial, rgb: 0x00ff00, scale: 1.5, baseline: 0.25)
        for style in TransitionStyle.allCases where selected == nil || selected == style.rawValue {
            a.join = Join(style: style, seconds: 0.4)
            var cut = Cut(name: "Rendering test", clips: [a, b], shape: .vertical, definition: .hd)
            if style == .cut {
                cut.clips[0].cutaways = [
                    Cutaway(file: still.lastPathComponent, kind: .image, start: 0.100001, end: 0.166668),
                    Cutaway(file: b.file, kind: .video, start: 0.65, end: 0.85)
                ]
                var brand = BrandKit()
                brand.endCard = "Finish"; brand.rgb = 0x00ff00; brand.logo = try swatch(.magenta)
                cut.brand = brand
            }
            let timeline = try await Timeline.build(cut)
            let composed: AVAsset = timeline.asset
            var audioSegments = [AVAssetTrackSegment]()
            for audio in try await composed.loadTracks(withMediaType: .audio) { audioSegments += try await audio.load(.segments) }
            let narration = audioSegments
                .first { !$0.isEmpty && CMTimeRangeContainsTime($0.timeMapping.target, time: mediaTime(0.7)) }
            precondition((narration as? AVCompositionTrackSegment)?.sourceURL?.lastPathComponent == first.lastPathComponent, "B-roll removed narration")
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            guard let export = AVAssetExportSession(asset: timeline.asset, presetName: AVAssetExportPresetHighestQuality) else { throw StudioError("Missing export preset") }
            export.videoComposition = timeline.video; export.audioMix = timeline.mix
            export.outputFileType = .mp4; export.outputURL = output
            await export.export()
            guard export.status == .completed else { throw export.error ?? StudioError("Export failed") }
            let asset = AVURLAsset(url: output)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw StudioError("Export has no picture") }
            let dimensions = try await track.load(.naturalSize)
            let rate = try await track.load(.nominalFrameRate)
            let duration = try await asset.load(.duration).seconds
            precondition(dimensions == CGSize(width: 1080, height: 1920), "Unexpected export dimensions: \(dimensions)")
            precondition(abs(rate - 30) < 0.1, "Unexpected export frame rate: \(rate)")
            precondition(abs(duration - cut.duration) < 0.05, "Export duration \(duration), expected \(cut.duration)")
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 360, height: 640)
            generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
            let visible = try await pixels(generator, time: 0.3)
            let hidden = try await pixels(generator, time: 0.6)
            precondition(visible.greenPixels > 20, "Missing active subtitle: \(visible.greenPixels) green pixels")
            precondition(hidden.greenPixels == 0, "Subtitle continued past the cue: \(hidden.greenPixels) green pixels")
            if style == .cut {
                let still = try await pixels(generator, time: 0.1), movie = try await pixels(generator, time: 0.7)
                precondition(still.left.0 > 180 && still.left.1 > 180 && still.left.2 < 65)
                precondition(movie.left.0 < 65 && movie.left.2 > 180 && movie.logoOnRight > 20)
                let afterStill = try await pixels(generator, time: 1.0 / 6)
                precondition(afterStill.left.0 > 180 && afterStill.left.1 < 65, "Still continued past the composition edit")
                let card = try await pixels(generator, time: cut.duration - 1)
                precondition(card.left.0 < 65 && card.left.2 < 65 && card.greenPixels > 20 && card.logoOnRight > 20)
            }
            let middle = try await pixels(generator, time: 1.0)
            switch style {
            case .cut: precondition(middle.left.0 > 180 && middle.left.2 < 65)
            case .dissolve: precondition(middle.left.0 > 65 && middle.left.2 > 65)
            case .dip: precondition(max(middle.left.0, middle.left.2) < 40)
            case .wipe: precondition(middle.left.2 > 180 && middle.right.0 > 180)
            }
            print("Passed real MP4 export, subtitle pixels and " + style.rawValue)
        }
    }

    private static func horizontalExport(_ source: URL) async throws {
        var clip = try await inspectMovie(source).0
        clip.start = 0.2; clip.end = 0.4
        let cut = Cut(name: "Landscape export", clips: [clip], shape: .horizontal, definition: .uhd)
        let timeline = try await Timeline.build(cut)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let export = AVAssetExportSession(asset: timeline.asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw StudioError("Missing 4K export preset")
        }
        export.videoComposition = timeline.video; export.audioMix = timeline.mix
        export.outputURL = file; export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw export.error ?? StudioError("Landscape export failed") }
        let movie = AVURLAsset(url: file)
        guard let video = try await movie.loadTracks(withMediaType: .video).first else { throw StudioError("Missing landscape video") }
        let size = try await video.load(.naturalSize), fps = try await video.load(.nominalFrameRate)
        let duration = try await movie.load(.duration).seconds
        precondition(size == CGSize(width: 3840, height: 2160) && abs(fps - 30) < 0.1 && abs(duration - cut.duration) < 0.04,
                     "Unexpected landscape export: \(size), \(fps) fps, \(duration) seconds")
        print("Verified landscape 4K/30 MP4 export with trimmed footage.")
    }

    private static func creatorTools(_ source: URL) async throws {
        var clip = try await inspectMovie(source).0
        guard let (track, staged) = try await DialogueProcessor.process(clip) else { throw StudioError("Missing processed narration") }
        defer { withExtendedLifetime(staged) {} }
        precondition(track.originalLevel > 0 && track.processedLevel > 0 && !track.speech.isEmpty)
        clip.polishedAudio = track
        clip.end = 0.6
        clip.subtitleStyle = SubtitleStyle(rgb: 0x00ff00, highlightWords: true)
        clip.subtitles = [Subtitle(start: 0, end: 0.4, text: "Hello there", words: [
            TimedWord(text: "Hello", start: 0, end: 0.2), TimedWord(text: "there", start: 0.2, end: 0.4)
        ], translation: "Bonjour")]
        let cut = Cut(name: "Dialogue and titles", clips: [clip], shape: .vertical, definition: .hd, music: clip.file)
        let timeline = try await Timeline.build(cut, preview: true)
        var hasProcessedTrack = false
        for lane in try await timeline.asset.loadTracks(withMediaType: .audio) {
            for segment in try await lane.load(.segments) {
                if (segment as? AVCompositionTrackSegment)?.sourceURL?.lastPathComponent == track.file { hasProcessedTrack = true }
            }
        }
        precondition(hasProcessedTrack && !cut.duckingSpans.isEmpty)
        guard let music = timeline.mix.inputParameters.last else { throw StudioError("Missing music mix") }
        var start: Float = 0, end: Float = 0, range = CMTimeRange.zero
        precondition(music.getVolumeRamp(for: mediaTime(0.05), startVolume: &start, endVolume: &end, timeRange: &range))
        precondition(start > end && end > 0)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        let writer = AVAssetExportSession(asset: timeline.asset, presetName: AVAssetExportPresetHighestQuality)!
        writer.outputURL = output; writer.outputFileType = .mp4; writer.videoComposition = timeline.video; writer.audioMix = timeline.mix
        await writer.export()
        guard writer.status == .completed else { throw writer.error ?? StudioError("Polished export failed") }
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        reader.maximumSize = CGSize(width: 360, height: 640)
        reader.requestedTimeToleranceBefore = .zero; reader.requestedTimeToleranceAfter = .zero
        let active = try await pixels(reader, time: 0.1)
        let silent = try await pixels(reader, time: 0.5)
        precondition(active.yellowPixels > 10 && active.greenPixels > 20 && silent.yellowPixels < 5)
        precondition(cut.srt().contains("Hello there\nBonjour"))
        print("Verified processed speech, music ducking, bilingual subtitles and word highlights in an encoded MP4.")
    }

    @MainActor private static func captureRecovery(_ source: URL) async throws {
        let countdown = RecordingCountdown()
        var ticks = [Int?](), starts = 0
        countdown.start(seconds: 1, tick: { ticks.append($0) }, record: { starts += 1 })
        countdown.updateReadiness(false)
        countdown.updateReadiness(true)
        try await Task.sleep(for: .milliseconds(1100))
        precondition(ticks == [1, nil] && starts == 0)
        countdown.start(seconds: 1, tick: { ticks.append($0) }, record: { starts += 1 })
        try await Task.sleep(for: .milliseconds(1200))
        precondition(ticks == [1, nil, 1, nil] && starts == 1)
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = folder.appendingPathComponent("Library.json")
        let journal = folder.appendingPathComponent("PendingRecordings")
        let backup = folder.appendingPathComponent("Library.backup")
        let library = Library(file: catalog)
        let script = Script(title: "Recovered script", body: "Original wording.")
        let take = RecordingReceipt(grade: Grade(blur: 0.4), name: "Interrupted save", script: script, moments: [0.2])
        let broken = RecordingReceipt(grade: Grade(), name: "Interrupted capture")
        defer { for url in [folder, take.movie, broken.movie] { try? files.removeItem(at: url) } }
        precondition(library.error == nil)
        try take.persist(in: journal)
        try files.copyItem(at: source, to: take.movie)
        try files.moveItem(at: catalog, to: backup)
        try files.createDirectory(at: catalog, withIntermediateDirectories: false)
        let failed = await library.importRecording(take)
        precondition(failed == nil && library.catalog.cuts.isEmpty && files.fileExists(atPath: take.movie.path))
        precondition(files.fileExists(atPath: take.file(in: journal).path))
        try files.removeItem(at: catalog)
        try files.moveItem(at: backup, to: catalog)

        let relaunched = Library(file: catalog)
        precondition(relaunched.pendingRecordings == [take])
        guard var cut = await relaunched.importRecording(relaunched.pendingRecordings[0]) else {
            throw StudioError(relaunched.error ?? "Could not recover movie after relaunch")
        }
        precondition(cut.id == take.id && cut.clips.first?.file == take.movie.lastPathComponent)
        precondition(cut.recordedScript == script && cut.clips.first?.moments == [0.2] && cut.clips.first?.grade == take.grade)
        precondition(relaunched.pendingRecordings.isEmpty && !files.fileExists(atPath: take.file(in: journal).path))
        cut.name = "Edited after recovery"
        precondition(relaunched.save(cut))
        try take.persist(in: journal)
        let replay = Library(file: catalog)
        let recovered = await replay.importRecording(take)
        precondition(recovered == cut && replay.catalog.cuts == [cut])

        try broken.persist(in: journal)
        try Data("damaged".utf8).write(to: broken.movie)
        try Data("bad metadata".utf8).write(to: broken.file(in: journal))
        let damaged = Library(file: catalog)
        guard let fallback = damaged.pendingRecordings.first, fallback.id == broken.id else { throw StudioError("Missing original movie reference") }
        let rejected = await damaged.importRecording(fallback)
        precondition(rejected == nil && files.fileExists(atPath: broken.movie.path))
        damaged.discardRecording(fallback)
        precondition(damaged.pendingRecordings.isEmpty && !files.fileExists(atPath: broken.movie.path))
        try take.persist(in: journal)
        damaged.discardRecording(take)
        precondition(files.fileExists(atPath: take.movie.path) && Library(file: catalog).catalog.cuts == [cut])
        print("Verified interrupted catalog writes, relaunch recovery, edits, damaged recordings and shared originals.")
    }

    @MainActor private static func restoredScripts() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let library = Library(file: file)
        let active = library.catalog.selected
        var script = Script(title: "Recording script", body: "Original line.")
        let cut = Cut(name: "Backup", clips: [], shape: .vertical, definition: .hd, recordedScript: script)
        precondition(library.save(cut, restoringScript: true))
        precondition(Library(file: file).catalog.scripts.contains(script))
        script.body = "Local revision."
        precondition(library.saveScript(script, select: false))
        precondition(library.save(cut, restoringScript: true))
        let restored = Library(file: file).catalog
        precondition(restored.scripts.filter { $0.id == script.id } == [script] && restored.selected == active)
    }

    private static func swatch(_ color: UIColor) throws -> Data {
        let rect = CGRect(x: 0, y: 0, width: 60, height: 40)
        return UIGraphicsImageRenderer(bounds: rect).pngData { context in color.setFill(); context.fill(rect) }
    }
    private static func addTone(to movie: URL) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sound = directory.appendingPathComponent("tone.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: sound, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 57_600)!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<Int(buffer.frameLength) {
                let amplitude: Float = i < 28_800 ? 0.15 : 0.008
                let sample = amplitude * Float(sin(Double(i) * 0.06))
                buffer.floatChannelData![0][i] = sample
                buffer.floatChannelData![1][i] = sample
            }
            try file.write(from: buffer)
        }
        let combined = AVMutableComposition()
        for (type, url) in [(AVMediaType.audio, sound), (.video, movie)] {
            let sourceAsset = AVURLAsset(url: url)
            guard let src = try await sourceAsset.loadTracks(withMediaType: type).first else {
                throw StudioError("Missing fixture track in " + url.lastPathComponent)
            }
            let range = try await src.load(.timeRange)
            let dest = combined.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try withExtendedLifetime(sourceAsset) {
                try dest.insertTimeRange(range, of: src, at: .zero)
            }
        }
        let result = directory.appendingPathComponent("combined.mov")
        let exporter = AVAssetExportSession(asset: combined, presetName: AVAssetExportPresetPassthrough)!
        exporter.outputFileType = .mov; exporter.outputURL = result
        await exporter.export()
        guard exporter.status == .completed else { throw exporter.error ?? StudioError("Could not mux narration fixture") }
        _ = try FileManager.default.replaceItemAt(movie, withItemAt: result)
    }

    private static func makeMovie(_ url: URL, red: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? StudioError("Could not open writer") }
        writer.startSession(atSourceTime: .zero)
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess, let pixel else { throw StudioError("No pixel buffer") }
        CVPixelBufferLockBaseAddress(pixel, [])
        let bytes = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<90 {
            for x in 0..<160 {
                let i = y * CVPixelBufferGetBytesPerRow(pixel) + x * 4
                bytes[i] = red ? 0 : 255; bytes[i + 1] = 0; bytes[i + 2] = red ? 255 : 0; bytes[i + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        for n in 0..<36 {
            let deadline = Date().addingTimeInterval(15)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else { throw writer.error ?? StudioError("Video writer timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(n), timescale: 30)) else { throw writer.error ?? StudioError("Frame append failed") }
        }
        writer.endSession(atSourceTime: CMTime(value: 36, timescale: 30))
        input.markAsFinished(); await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StudioError("Writer failed") }
    }

    private typealias Pixel = (UInt8, UInt8, UInt8)
    private static func pixels(_ generator: AVAssetImageGenerator, time: Double) async throws -> (left: Pixel, right: Pixel, greenPixels: Int, logoOnRight: Int, yellowPixels: Int) {
        let image = try await generator.image(at: mediaTime(time)).image
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        return try bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw StudioError("Cannot sample pixels") }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            func color(_ x: Int) -> Pixel { let i = (h / 2 * w + x) * 4; return (raw[i], raw[i+1], raw[i+2]) }
            var green = 0
            for i in stride(from: 0, to: raw.count, by: 4) where raw[i+1] > 140 && raw[i] < 110 && raw[i+2] < 110 { green += 1 }
            var logo = 0
            for i in stride(from: 0, to: raw.count, by: 4) where (i / 4) % w > w / 2 && raw[i] > 160 && raw[i+1] < 100 && raw[i+2] > 160 { logo += 1 }
            var yellow = 0
            for i in stride(from: 0, to: raw.count, by: 4) where raw[i] > 170 && raw[i+1] > 150 && raw[i+2] < 100 { yellow += 1 }
            return (color(w / 4), color(3 * w / 4), green, logo, yellow)
        }
    }
}
