import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

enum Vault {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TakeOne", isDirectory: true)
    static let media = root.appendingPathComponent("Media", isDirectory: true)
    static func url(_ file: String) -> URL { media.appendingPathComponent(file) }
    static func newURL(ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        return url(UUID().uuidString).appendingPathExtension(ext.isEmpty ? "mov" : ext)
    }
}

struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { incoming in
            let dest = try Vault.newURL(ext: incoming.file.pathExtension)
            try FileManager.default.copyItem(at: incoming.file, to: dest)
            return Self(url: dest)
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
    }
    @Published private(set) var catalog: Catalog
    @Published var error: String?
    private let file = Vault.root.appendingPathComponent("Library.json")
    private var writable = true
    init() {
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
    func select(_ id: UUID?) { change { $0.selected = id } }
    @discardableResult func saveScript(_ script: Script, select: Bool = true) -> Bool {
        change { c in
            if let i = c.scripts.firstIndex(where: { $0.id == script.id }) { c.scripts[i] = script }
            else { c.scripts.insert(script, at: 0) }
            if select { c.selected = script.id }
        }
    }
    func deleteScript(_ id: UUID) { change { c in c.scripts.removeAll { $0.id == id }; if c.selected == id { c.selected = nil } } }
    @discardableResult func save(_ cut: Cut) -> Bool {
        change { c in
            if let i = c.cuts.firstIndex(where: { $0.id == cut.id }) { c.cuts[i] = cut }
            else { c.cuts.insert(cut, at: 0) }
        }
    }
    func deleteCut(_ id: UUID) {
        guard let cut = catalog.cuts.first(where: { $0.id == id }) else { return }
        if change({ $0.cuts.removeAll { $0.id == id } }) {
            let inUse = Set(catalog.cuts.flatMap { $0.clips.map(\.file) + [$0.music].compactMap { $0 } })
            for file in Set(cut.clips.map(\.file) + [cut.music].compactMap { $0 }).subtracting(inUse) {
                try? FileManager.default.removeItem(at: Vault.url(file))
            }
        }
    }
}
