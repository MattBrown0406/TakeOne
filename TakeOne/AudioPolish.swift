import AVFoundation

/// A two-pass, bounded-memory dialogue processor. Measure the recording first so that
/// room tone and speech level are estimated independently for each microphone/take.
enum DialogueProcessor {
    static let sampleRate = 44100
    private static let window = 882

    private struct Histogram {
        var counts = [Int](repeating: 0, count: 101)
        var total = 0
        mutating func add(_ rms: Double) {
            let db = Int((20 * log10(max(0.00001, rms))).rounded())
            counts[min(100, max(0, 100 + db))] += 1; total += 1
        }
        func level(_ percentile: Double, above minimum: Double = 0) -> Double {
            let first = max(0, min(100, Int(ceil(20 * log10(max(0.00001, minimum)))) + 100))
            let eligible = counts[first...].reduce(0, +)
            let target = max(1, Int(ceil(Double(eligible) * percentile)))
            var sum = 0
            for i in first..<counts.count {
                let count = counts[i]
                sum += count
                if sum >= target { return pow(10, Double(i - 100) / 20) }
            }
            return 0.00001
        }
    }
    private struct Bands {
        var low = 0.0, mid = 0.0
        mutating func split(_ input: Float) -> SIMD3<Double> {
            // First-order crossover outputs sum to the input at unity gain.
            let sample = Double(input)
            low += 0.03499 * (sample - low)
            mid += 0.34782 * (sample - mid)
            return SIMD3(low, mid - low, sample - mid)
        }
    }

    static func process(_ segment: Segment) async throws -> (PolishedAudio, StagedMedia)? {
        let asset = AVURLAsset(url: Vault.url(segment.file))
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
              let video = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let videoStart = try await video.load(.timeRange).start.seconds
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pcm = folder.appendingPathComponent("source.pcm")
        let encoded = folder.appendingPathComponent("dialogue.m4a")
        let origin = try decode(asset: asset, track: audio, to: pcm) - videoStart
        var histogram = Histogram(), bands = [Histogram(), Histogram(), Histogram()]
        var crossover = Bands()
        try blocks(pcm) { samples in
            var energy = 0.0, spectrum = SIMD3<Double>(repeating: 0)
            for x in samples {
                energy += Double(x) * Double(x)
                let split = crossover.split(x); spectrum += split * split
            }
            histogram.add(sqrt(energy / Double(samples.count)))
            for i in 0..<3 { bands[i].add(sqrt(spectrum[i] / Double(samples.count))) }
        }
        guard histogram.total > 0 else { return nil }
        let floor = histogram.level(0.15)
        let speechThreshold = max(0.002, min(floor * 2.5, histogram.level(0.99) * 0.38))
        let voice = histogram.level(0.7, above: speechThreshold)
        let gain = min(4, max(0.25, 0.126 / max(0.01, voice)))
        let noise = bands.map { min($0.level(0.15), 0.40 * $0.level(0.85), 0.025) }
        var spans = [SpeechSpan](), position = 0, voicedSamples = 0
        var inputPower = 0.0, outputPower = 0.0
        crossover = Bands()
        var smoothed = SIMD3<Double>(repeating: 1)
        do {
            let output = try AVAudioFile(forWriting: encoded, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
            ])
            try blocks(pcm) { samples in
                var split = [SIMD3<Double>](), energy = 0.0, spectrum = SIMD3<Double>(repeating: 0)
                split.reserveCapacity(samples.count)
                for x in samples {
                    let parts = crossover.split(x); split.append(parts)
                    spectrum += parts * parts; energy += Double(x) * Double(x)
                }
                let rms = sqrt(energy / Double(samples.count))
                var suppression = SIMD3<Double>(repeating: 1)
                for i in 0..<3 {
                    let power = spectrum[i] / Double(samples.count)
                    suppression[i] = sqrt(max(0.04, 1 - noise[i] * noise[i] / max(1e-12, power)))
                }
                let voiced = rms > speechThreshold
                if !voiced { suppression *= 0.5 }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
                      let destination = buffer.floatChannelData?[0] else { throw StudioError("Cannot allocate dialogue buffer.") }
                var processedPower = 0.0
                for i in samples.indices {
                    smoothed += (suppression - smoothed) * 0.004
                    let filtered = split[i] * smoothed
                    let sample = (filtered[0] + filtered[1] + filtered[2]) * gain
                    let magnitude = abs(sample)
                    let limited = magnitude <= 0.8 ? magnitude : 0.8 + 0.18 * tanh((magnitude - 0.8) / 0.18)
                    destination[i] = Float(sample < 0 ? -limited : limited)
                    processedPower += limited * limited
                }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                try output.write(from: buffer)
                if voiced {
                    inputPower += energy; outputPower += processedPower; voicedSamples += samples.count
                    let a = origin + Double(position) / Double(sampleRate)
                    let b = a + Double(samples.count) / Double(sampleRate)
                    if let last = spans.last, a - last.end < 0.22 { spans[spans.count - 1].end = b }
                    else { spans.append(SpeechSpan(start: a, end: b)) }
                }
                position += samples.count
            }
        }
        let staged = try StagedMedia(copying: encoded)
        let count = Double(max(1, voicedSamples))
        return (PolishedAudio(file: staged.url.lastPathComponent, origin: origin, speech: spans,
                              originalLevel: sqrt(inputPower / count), processedLevel: sqrt(outputPower / count)), staged)
    }

    private static func blocks(_ url: URL, process: ([Float]) throws -> Void) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while let data = try file.read(upToCount: window * 4), !data.isEmpty {
            try Task.checkCancellation()
            var samples = [Float](repeating: 0, count: data.count / 4)
            _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            guard samples.allSatisfy({ $0.isFinite }) else { throw StudioError("The recording contains invalid audio samples.") }
            try process(samples)
        }
    }

    private static func decode(asset: AVAsset, track: AVAssetTrack, to url: URL) throws -> Double {
        let reader = try AVAssetReader(asset: asset)
        defer { reader.cancelReading() }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { throw StudioError("Cannot decode this recording.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? StudioError("Cannot read dialogue.") }
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        var first: Double?, frames = 0
        let silence = Data(repeating: 0, count: 16384)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard timestamp.isFinite else { throw StudioError("Invalid audio timestamp.") }
            let base = first ?? timestamp; first = base
            let at = Int(((timestamp - base) * Double(sampleRate)).rounded())
            while frames < at {
                try Task.checkCancellation()
                let n = min(at - frames, silence.count / 4); try file.write(contentsOf: silence.prefix(n * 4)); frames += n
            }
            let length = CMBlockBufferGetDataLength(block)
            let skip = min(length, max(0, frames - at) * 4)
            var bytes = Data(count: length - skip)
            if !bytes.isEmpty {
                let size = bytes.count
                let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: skip, dataLength: size, destination: $0.baseAddress!) }
                guard status == noErr else { throw StudioError("Cannot copy dialogue samples.") }
                try file.write(contentsOf: bytes); frames += size / 4
            }
        }
        guard reader.status == .completed, let first else { throw reader.error ?? StudioError("No readable dialogue.") }
        return first
    }
}
