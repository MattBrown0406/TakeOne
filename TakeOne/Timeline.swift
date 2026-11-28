import AVFoundation
import CoreImage
import ImageIO

func mediaTime(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: Cut.timescale) }

struct Timeline {
    let asset: AVMutableComposition
    let video: AVMutableVideoComposition
    let mix: AVMutableAudioMix

    func playerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = video
        item.audioMix = mix
        return item
    }

    static func build(_ cut: Cut, preview: Bool = false) async throws -> Timeline {
        guard !cut.clips.isEmpty else { throw StudioError("Add a clip to start editing.") }
        let composition = AVMutableComposition()
        let video = AVMutableVideoComposition()
        let fullSize = cut.shape.size(cut.definition)
        video.renderSize = preview ? CGSize(width: fullSize.width * 720 / min(fullSize.width, fullSize.height),
                                            height: fullSize.height * 720 / min(fullSize.width, fullSize.height)) : fullSize
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.customVideoCompositorClass = MontageCompositor.self
        func track(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw StudioError("Could not create the timeline.")
            }
            return track
        }
        let pictures = try [track(.video), track(.video)]
        let sounds = try [track(.audio), track(.audio)]
        let audio = sounds.map { AVMutableAudioMixInputParameters(track: $0) }
        var params: [AVAudioMixInputParameters] = audio
        var instructions: [MontageInstruction] = []
        var cursor = CMTime.zero
        let logo = FrameLayer.logo(cut.brand, shape: cut.shape, size: video.renderSize)
        var verifiedStills = Set<String>()
        var previous: FrameLayer?
        for (i, clip) in cut.clips.enumerated() {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: Vault.url(clip.file))
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw StudioError("A source video is unavailable.") }
            let sourceRange = try await source.load(.timeRange)
            let transform = try await source.load(.preferredTransform)
            let sourceStart = CMTimeAdd(sourceRange.start, mediaTime(clip.start))
            let end = CMTimeMinimum(sourceRange.end, CMTimeAdd(sourceRange.start, mediaTime(clip.end)))
            let range = CMTimeRange(start: sourceStart, end: end)
            let length = mediaTime(clip.duration)
            guard range.duration > .zero, length > .zero else { throw StudioError("A clip has an empty trim range.") }
            let lane = i % 2
            try pictures[lane].insertTimeRange(range, of: source, at: cursor)
            pictures[lane].scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: length)
            let enter = mediaTime(cut.overlap(after: i - 1))
            let exit = mediaTime(cut.overlap(after: i))
            let tail = CMTimeAdd(cursor, length)
            let audioAsset = clip.polishedAudio.map { AVURLAsset(url: Vault.url($0.file)) } ?? asset
            let sound = try await audioAsset.loadTracks(withMediaType: .audio).first
            if clip.polishedAudio != nil && sound == nil { throw StudioError("The polished audio file is unavailable.") }
            if let sound {
                let soundRange = try await sound.load(.timeRange)
                let requested: CMTimeRange
                if let polished = clip.polishedAudio {
                    let start = CMTimeAdd(soundRange.start, mediaTime(clip.start - polished.origin))
                    requested = CMTimeRange(start: start, duration: range.duration)
                } else { requested = range }
                let available = CMTimeRangeGetIntersection(requested, otherRange: soundRange)
                if available.isValid, available.duration > .zero {
                    let offset = mediaTime(CMTimeSubtract(available.start, requested.start).seconds / clip.rate)
                    let at = CMTimeAdd(cursor, offset)
                    try sounds[lane].insertTimeRange(available, of: sound, at: at)
                    sounds[lane].scaleTimeRange(CMTimeRange(start: at, duration: available.duration), toDuration: mediaTime(available.duration.seconds / clip.rate))
                    let volume = Float(clip.volume)
                    if enter > .zero {
                        audio[lane].setVolumeRamp(fromStartVolume: 0, toEndVolume: volume, timeRange: CMTimeRange(start: cursor, duration: enter))
                    } else { audio[lane].setVolume(volume, at: cursor) }
                    if exit > .zero {
                        audio[lane].setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: CMTimeSubtract(tail, exit), duration: exit))
                    }
                }
            }
            var layer = FrameLayer(track: pictures[lane].trackID, transform: transform, grade: clip.grade, framing: clip.framing(for: cut.shape), title: FrameLayer.caption(clip.caption, size: video.renderSize), clip: clip, timelineStart: cursor.seconds, shape: cut.shape, subtitleTrack: SubtitleTrack(clip, brand: cut.brand, shape: cut.shape))
            layer.logo = logo
            for roll in clip.cutaways ?? [] {
                let start = max(clip.start, roll.start), stop = min(clip.end, roll.end)
                guard stop > start else { continue }
                let at = CMTimeAdd(cursor, mediaTime((start - clip.start) / clip.rate))
                let until = CMTimeAdd(cursor, mediaTime((stop - clip.start) / clip.rate))
                let slice = CMTimeRange(start: at, end: until)
                guard slice.duration > .zero else { continue }
                switch roll.kind {
                case .image:
                    let file = Vault.url(roll.file)
                    if verifiedStills.insert(roll.file).inserted {
                        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0
                        else { throw StudioError("A B-roll image is unavailable.") }
                    }
                    layer.rolls.append(RollFrame(range: slice, still: file, transform: .identity))
                case .video:
                    let asset = AVURLAsset(url: Vault.url(roll.file))
                    guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw StudioError("A B-roll video is unavailable.") }
                    let available = try await source.load(.timeRange)
                    let factor = min(1, available.duration.seconds / (roll.end - roll.start))
                    let sourceAt = CMTimeAdd(available.start, mediaTime((start - roll.start) * factor))
                    let sourceEnd = CMTimeMinimum(available.end, CMTimeAdd(available.start, mediaTime((stop - roll.start) * factor)))
                    let sourceSlice = CMTimeRange(start: sourceAt, end: sourceEnd)
                    guard sourceSlice.duration > .zero else { continue }
                    pictures[lane].removeTimeRange(slice)
                    try pictures[lane].insertTimeRange(sourceSlice, of: source, at: at)
                    pictures[lane].scaleTimeRange(CMTimeRange(start: at, duration: sourceSlice.duration), toDuration: slice.duration)
                    layer.rolls.append(RollFrame(range: slice, still: nil, transform: try await source.load(.preferredTransform)))
                }
            }
            if enter > .zero, let previous {
                instructions.append(MontageInstruction(CMTimeRange(start: cursor, duration: enter), [previous, layer], cut.clips[i - 1].join?.style ?? .cut))
            }
            let soloStart = CMTimeAdd(cursor, enter)
            let soloEnd = CMTimeSubtract(tail, exit)
            if soloEnd > soloStart {
                instructions.append(MontageInstruction(CMTimeRange(start: soloStart, end: soloEnd), [layer]))
            }
            cursor = soloEnd
            previous = layer
        }
        if cut.endCardDuration > 0, let brand = cut.brand, var layer = previous, let clip = cut.clips.last {
            // Export needs source samples through the end of the silent card.
            let asset = AVURLAsset(url: Vault.url(clip.file))
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw StudioError("End card source is unavailable.") }
            let range = try await source.load(.timeRange)
            guard range.duration > .zero else { throw StudioError("End card source is empty.") }
            let lane = pictures[(cut.clips.count - 1) % 2]
            let duration = mediaTime(cut.endCardDuration)
            let end = CMTimeAdd(cursor, duration)
            var at = cursor
            while at < end {
                let length = CMTimeMinimum(range.duration, CMTimeSubtract(end, at))
                try lane.insertTimeRange(CMTimeRange(start: range.start, duration: length), of: source, at: at)
                at = CMTimeAdd(at, length)
            }
            var card = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: video.renderSize))
            let style = SubtitleStyle(font: brand.font, rgb: brand.rgb, scale: 1.4, baseline: 0.46)
            if let text = FrameLayer.caption(brand.endCard, size: video.renderSize, styling: style) { card = text.composited(over: card) }
            layer.card = logo?.composited(over: card) ?? card
            instructions.append(MontageInstruction(CMTimeRange(start: cursor, duration: duration), [layer]))
            cursor = CMTimeAdd(cursor, duration)
        }
        if let music = cut.music {
            let asset = AVURLAsset(url: Vault.url(music))
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { throw StudioError("The soundtrack has no audio track.") }
            let range = try await source.load(.timeRange)
            guard range.duration > .zero else { throw StudioError("The soundtrack is empty.") }
            let musicTrack = try track(.audio)
            var at = CMTime.zero
            while at < cursor {
                try Task.checkCancellation()
                let length = CMTimeMinimum(CMTimeSubtract(cursor, at), range.duration)
                try musicTrack.insertTimeRange(CMTimeRange(start: range.start, duration: length), of: source, at: at)
                at = CMTimeAdd(at, length)
            }
            let musicParams = AVMutableAudioMixInputParameters(track: musicTrack)
            musicParams.setVolume(Float(cut.musicVolume), at: .zero)
            for span in cut.duckingSpans {
                let normal = Float(cut.musicVolume), lowered = normal * 0.25
                let attack = min(0.10, (span.end - span.start) / 3)
                let release = min(0.16, (span.end - span.start) / 3)
                musicParams.setVolumeRamp(fromStartVolume: normal, toEndVolume: lowered, timeRange: CMTimeRange(start: mediaTime(span.start), duration: mediaTime(attack)))
                musicParams.setVolumeRamp(fromStartVolume: lowered, toEndVolume: normal, timeRange: CMTimeRange(start: mediaTime(span.end - release), duration: mediaTime(release)))
            }
            params.append(musicParams)
        }
        video.instructions = instructions
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return Timeline(asset: composition, video: video, mix: mix)
    }
}
