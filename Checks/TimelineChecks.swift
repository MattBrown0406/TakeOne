import Foundation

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
        try CreativeChecks.run()
        print("Passed provider, subtitle, retake, voice, format and 1,500 generated timeline checks.")
        print("Passed timeline timing, transitions, splits, persistence, and canvas checks.")
    }
}
