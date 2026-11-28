import Foundation

enum Vault {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TakeOne", isDirectory: true)
    static let media = root.appendingPathComponent("Media", isDirectory: true)
    static func url(_ file: String) -> URL { media.appendingPathComponent(file) }
    static func newURL(ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        return url(UUID().uuidString).appendingPathExtension(ext.isEmpty ? "mov" : ext)
    }
    // Only reclaim known removed references. Ignore folders and retry filesystem failures later.
    static func release(_ candidates: inout Set<String>, usedBy cuts: [Cut], in folder: URL = media) {
        let used = cuts.reduce(into: Set<String>()) { $0.formUnion($1.mediaFiles) }
        var retry = Set<String>()
        for file in candidates.subtracting(used) {
            guard !file.isEmpty, file != ".", file != "..", !file.contains("/") else { continue }
            let url = folder.appendingPathComponent(file)
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                if values.isRegularFile == true { try FileManager.default.removeItem(at: url) }
            } catch let error as CocoaError {
                if error.code != .fileNoSuchFile && error.code != .fileReadNoSuchFile { retry.insert(file) }
            } catch { retry.insert(file) }
        }
        candidates = retry
    }
}

/// An imported copy is temporary until its catalog write succeeds.
final class StagedMedia: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var committed = false

    init(copying source: URL, into directory: URL = Vault.media) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension.isEmpty ? "mov" : source.pathExtension)
        do { try FileManager.default.copyItem(at: source, to: destination) }
        catch {
            if (error as NSError).code != NSFileWriteFileExistsError { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        url = destination
    }
    func keep() { lock.withLock { committed = true } }
    deinit { if !committed { try? FileManager.default.removeItem(at: url) } }
}

extension Cut {
    var mediaFiles: Set<String> {
        let segments = clips + (takeSource.map { [$0] } ?? [])
        var files = Set(segments.map(\.file))
        files.formUnion(segments.compactMap { $0.polishedAudio?.file })
        for clip in segments { files.formUnion((clip.cutaways ?? []).map(\.file)) }
        if let music { files.insert(music) }
        return files
    }
}

extension Cut {
    mutating func restoreMediaNames(_ names: [String: String]) throws {
        func restored(_ file: String) throws -> String {
            guard let result = names[file] else { throw StudioError("A project media file is missing.") }
            return result
        }
        func restoredSegment(_ original: Segment) throws -> Segment {
            var result = original
            result.file = try restored(original.file)
            if let audio = original.polishedAudio { result.polishedAudio?.file = try restored(audio.file) }
            if var overlays = result.cutaways {
                for j in overlays.indices { overlays[j].file = try restored(overlays[j].file) }
                result.cutaways = overlays
            }
            return result
        }
        clips = try clips.map(restoredSegment)
        takeSource = try takeSource.map(restoredSegment)
        music = try music.map(restored)
    }
}
