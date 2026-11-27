import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum TimelineChecks {
    static func main() throws {
        func near(_ left: Double, _ right: Double) {
            precondition(abs(left - right) < 0.000001, "\(left) differs from \(right)")
        }
        let a = Segment(file: "a.mov", sourceDuration: 10, end: 10)
        let b = Segment(file: "b.mov", sourceDuration: 3, end: 3)
        var cut = Cut(name: "Test", clips: [a, b], shape: .vertical, definition: .uhd)
        near(cut.duration, 13)
        for style in [TransitionStyle.dissolve, .dip, .wipe] {
            cut.clips[0].join = Join(style: style, seconds: 0.75)
            near(cut.duration, 12.25)
            near(cut.offset(of: b.id), 9.25)
            near(cut.overlap(after: -1), 0); near(cut.overlap(after: 1), 0)
        }
        cut.clips[1].rate = 2
        cut.clips[0].join = Join(style: .wipe, seconds: 2)
        near(cut.overlap(after: 0), 0.75)
        near(cut.duration, 10.75)
        let untouched = cut
        precondition(cut.split(a.id, at: 9.8) == nil && cut == untouched)
        let before = cut.duration
        let right = cut.split(a.id, at: 4)
        precondition(right != nil && cut.clips[0].join == nil && cut.clips[1].join?.style == .wipe)
        near(cut.duration, before)
        precondition(cut.split(a.id, at: 0.02) == nil)
        // A short middle clip may participate in both transitions without triple overlap.
        cut.clips[1].start = 9.6
        cut.clips[0].join = Join(style: .dip, seconds: 2)
        near(cut.overlap(after: 0) + cut.overlap(after: 1), 0.4)
        for i in cut.clips.indices {
            let end = cut.offset(of: cut.clips[i].id) + cut.clips[i].duration
            near(end - cut.overlap(after: i), i + 1 < cut.clips.count ? cut.offset(of: cut.clips[i+1].id) : cut.duration)
        }
        let restored = try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut))
        precondition(restored == cut)
        precondition(FrameShape.vertical.size(.uhd) == CGSize(width: 2160, height: 3840))
        precondition(FrameShape.horizontal.size(.hd) == CGSize(width: 1920, height: 1080))
        precondition(clockText(65.5, precise: true) == "01:05.5")
        var exact = Cut(name: "Short fragments", clips: [a], shape: .vertical, definition: .hd)
        precondition(exact.replaceRange(in: a.id, from: 0.08, to: 9.97, with: nil))
        near(exact.duration, 0.11)
        near(exact.clips[0].end, 0.08); near(exact.clips[1].start, 9.97)
        var odd = b; odd.end = 10001.0 / Double(Cut.timescale); odd.join = Join(style: .dip, seconds: 1)
        var left = a; left.join = Join(style: .wipe, seconds: 1)
        var rightClip = b; rightClip.id = UUID()
        exact.clips = [left, odd, rightClip]
        let ticks = { (time: Double) in Int((time * Double(Cut.timescale)).rounded()) }
        precondition(ticks(exact.overlap(after: 0)) + ticks(exact.overlap(after: 1)) <= ticks(odd.duration))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in [String(repeating: "🎬", count: 75), String(repeating: "👩🏽‍🎨", count: 80), "文/Film:02", ""] {
            exact.name = name
            let file = exact.exportFileName(for: .vertical)
            precondition(file.utf8.count <= 255 && !file.contains("/") && file.hasSuffix("-9x16.mp4"))
            try Data().write(to: folder.appendingPathComponent(file))
        }
        try CreativeChecks.run()
        print("Passed provider, subtitle, retake, voice, format and 1,500 generated timeline checks.")
        print("Passed timeline timing, transitions, splits, persistence, and canvas checks.")
    }
}
