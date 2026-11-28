import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

struct ImportedMovie: Transferable {
    let staged: StagedMedia
    var url: URL { staged.url }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { incoming in
            return try Self(staged: StagedMedia(copying: incoming.file))
        }
    }
}

func inspectMovie(_ url: URL, grade: Grade = Grade()) async throws -> (Segment, FrameShape, Definition) {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw StudioError("This file has no video track.")
    }
    let range = try await track.load(.timeRange)
    let duration = range.duration.seconds
    guard duration.isFinite, duration >= 0.1 else { throw StudioError("The clip is too short to edit.") }
    let size = try await track.load(.naturalSize)
    let transform = try await track.load(.preferredTransform)
    let display = CGRect(origin: .zero, size: size).applying(transform)
    let shape: FrameShape = abs(display.width - display.height) < 1 ? .square : (display.width > display.height ? .horizontal : .vertical)
    return (Segment(file: url.lastPathComponent, sourceDuration: duration, end: duration, grade: grade),
            shape, max(size.width, size.height) >= 3840 ? .uhd : .hd)
}

@MainActor
final class Library: ObservableObject {
    struct Catalog: Codable {
        var scripts: [Script]
        var selected: UUID?
        var cuts: [Cut]
        var brands: [BrandKit]?
    }
    @Published private(set) var catalog: Catalog
    @Published var error: String?
    @Published private(set) var pendingRecordings: [RecordingReceipt] = []
    @Published private(set) var importingRecordings = Set<UUID>()
    private let recordingDirectory: URL
    private let file: URL
    private var writable = true
    private var retiredFiles = Set<String>()
    init(file: URL = Vault.root.appendingPathComponent("Library.json")) {
        self.file = file
        recordingDirectory = file.deletingLastPathComponent().appendingPathComponent("PendingRecordings", isDirectory: true)
        let intro = Script(title: "My first take", body: "Every good story starts with a first take.\n\nLook into the lens, take a breath, and speak like you’re talking to a friend.\n\nThis is your space to make something worth sharing.")
        catalog = Catalog(scripts: [intro], selected: intro.id, cuts: [])
        do {
            try FileManager.default.createDirectory(at: Vault.media, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
            } else { try persist() }
        } catch {
            writable = false
            self.error = "The library could not be opened. Your saved files have been preserved. " + error.localizedDescription
        }
        do { pendingRecordings = try RecordingReceipt.pending(in: recordingDirectory) }
        catch { self.error = self.error ?? error.localizedDescription }
    }

    func importRecording(_ take: RecordingReceipt) async -> Cut? {
        guard importingRecordings.insert(take.id).inserted else { return nil }
        defer { importingRecordings.remove(take.id) }
        if !pendingRecordings.contains(where: { $0.id == take.id }) { pendingRecordings.insert(take, at: 0) }
        do {
            let cut: Cut
            if let saved = catalog.cuts.first(where: { $0.id == take.id }) {
                cut = saved
            } else {
                var (clip, shape, definition) = try await inspectMovie(take.movie, grade: take.grade)
                clip.moments = take.moments
                cut = Cut(id: take.id, name: take.name, created: take.created, clips: [clip], shape: shape, definition: definition,
                          recordedScript: take.script, takeSource: take.script == nil ? nil : clip)
                guard save(cut) else { throw StudioError(error ?? "Could not save the recorded cut.") }
            }
            try removeReceipt(take)
            return cut
        } catch {
            self.error = "Could not finish saving this take. Open Cuts to retry or share the original movie. " + error.localizedDescription
            return nil
        }
    }

    func discardRecording(_ take: RecordingReceipt) {
        guard writable, !importingRecordings.contains(take.id) else { return }
        do {
            if !catalog.cuts.contains(where: { $0.mediaFiles.contains(take.movie.lastPathComponent) }) {
                do { try FileManager.default.removeItem(at: take.movie) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { }
            }
            try removeReceipt(take)
        } catch { self.error = error.localizedDescription }
    }
    private func removeReceipt(_ take: RecordingReceipt) throws {
        do { try FileManager.default.removeItem(at: take.file(in: recordingDirectory)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        pendingRecordings.removeAll { $0.id == take.id }
    }
    var script: Script? { catalog.scripts.first { $0.id == catalog.selected } }
    private func persist() throws {
        guard writable else { throw StudioError("The library is unavailable for saving.") }
        try JSONEncoder().encode(catalog).write(to: file, options: .atomic)
    }
    @discardableResult private func change(_ update: (inout Catalog) -> Void) -> Bool {
        let previous = catalog
        update(&catalog)
        do { try persist(); return true }
        catch { catalog = previous; self.error = error.localizedDescription; return false }
    }
    func saveBrand(_ brand: BrandKit) -> Bool {
        change { catalog in
            var kits = catalog.brands ?? []
            kits.removeAll { $0.id == brand.id }
            kits.insert(brand, at: 0)
            catalog.brands = kits
        }
    }
    func select(_ id: UUID?) { change { $0.selected = id } }
    @discardableResult func saveScript(_ script: Script, select: Bool = true) -> Bool {
        change { c in
            if let i = c.scripts.firstIndex(where: { $0.id == script.id }) { c.scripts[i] = script }
            else { c.scripts.insert(script, at: 0) }
            if select { c.selected = script.id }
        }
    }
    func deleteScript(_ id: UUID) { change { c in c.scripts.removeAll { $0.id == id }; if c.selected == id { c.selected = nil } } }
    @discardableResult func save(_ cut: Cut, restoringScript: Bool = false) -> Bool {
        let previous = catalog.cuts.first { $0.id == cut.id }
        let saved = change { c in
            if restoringScript, let script = cut.recordedScript, !c.scripts.contains(where: { $0.id == script.id }) {
                c.scripts.insert(script, at: 0)
            }
            if let i = c.cuts.firstIndex(where: { $0.id == cut.id }) { c.cuts[i] = cut }
            else { c.cuts.insert(cut, at: 0) }
        }
        if saved, let previous { retiredFiles.formUnion(previous.mediaFiles.subtracting(cut.mediaFiles)) }
        return saved
    }
    // Undo can restore old media until the editor closes. Other cuts can share it indefinitely.
    func finishEditing() {
        Vault.release(&retiredFiles, usedBy: catalog.cuts)
    }
    func deleteCut(_ id: UUID) {
        guard let cut = catalog.cuts.first(where: { $0.id == id }) else { return }
        if change({ $0.cuts.removeAll { $0.id == id } }) {
            retiredFiles.formUnion(cut.mediaFiles)
            finishEditing()
        }
    }
}
