import AVFoundation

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
            if let sound = try await asset.loadTracks(withMediaType: .audio).first {
                let soundRange = try await sound.load(.timeRange)
                let available = CMTimeRangeGetIntersection(range, otherRange: soundRange)
                if available.isValid, available.duration > .zero {
                    let offset = mediaTime(CMTimeSubtract(available.start, range.start).seconds / clip.rate)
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
            let layer = FrameLayer(track: pictures[lane].trackID, transform: transform, grade: clip.grade, framing: clip.framing(for: cut.shape), title: FrameLayer.caption(clip.caption, size: video.renderSize), clip: clip, timelineStart: cursor.seconds, shape: cut.shape, subtitleTrack: SubtitleTrack(clip))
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
            params.append(musicParams)
        }
        video.instructions = instructions
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return Timeline(asset: composition, video: video, mix: mix)
    }
}
