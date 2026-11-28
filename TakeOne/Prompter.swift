import SwiftUI
import UIKit

/// A display link advances by elapsed time. Dragging the text adjusts the cue point.
struct Prompter: UIViewRepresentable {
    let text: String
    let size: Double
    let speed: Double
    let running: Bool
    let reset: Int
    let mirrored: Bool
    var speechOffset: Int? = nil
    func makeUIView(context: Context) -> CueText { CueText() }
    func updateUIView(_ view: CueText, context: Context) {
        view.apply(self)
    }
    static func dismantleUIView(_ uiView: CueText, coordinator: ()) { uiView.stop() }
}

final class CueText: UITextView {
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var wordsPerMinute: CGFloat = 125
    private var pointsPerWord: CGFloat = 4
    private var wordCount = 1
    private var measuredWidth: CGFloat = 0
    private var resetID = -1
    private var lastSpeechOffset: Int?
    private var pointSize = 0.0
    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear; isEditable = false; isSelectable = false
        showsVerticalScrollIndicator = false; alwaysBounceVertical = false
        textContainer.lineFragmentPadding = 0
        contentInsetAdjustmentBehavior = .never
        textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 20, right: 16)
        accessibilityLabel = "Teleprompter"
    }
    required init?(coder: NSCoder) { fatalError("Storyboard initialization is unsupported") }
    func apply(_ value: Prompter) {
        if text != value.text || pointSize != value.size {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = CGFloat(value.size * 0.19)
            attributedText = NSAttributedString(string: value.text, attributes: [
                .font: UIFont.systemFont(ofSize: CGFloat(value.size), weight: .semibold), .foregroundColor: UIColor.white, .paragraphStyle: style
            ])
            pointSize = value.size
            wordCount = max(1, value.text.split(whereSeparator: { $0.isWhitespace }).count)
            measuredWidth = 0
            setNeedsLayout()
        }
        if resetID != value.reset {
            resetID = value.reset
            setContentOffset(CGPoint(x: 0, y: -adjustedContentInset.top), animated: false)
        }
        transform = CGAffineTransform(scaleX: value.mirrored ? -1 : 1, y: 1)
        if let offset = value.speechOffset, offset != lastSpeechOffset, offset < textStorage.length {
            layoutManager.ensureLayout(for: textContainer)
            let glyph = layoutManager.glyphIndexForCharacter(at: offset)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            setContentOffset(CGPoint(x: 0, y: max(0, min(line.minY, contentSize.height - bounds.height))), animated: true)
        }
        lastSpeechOffset = value.speechOffset
        wordsPerMinute = CGFloat(value.speed)
        if value.running && link == nil {
            let next = CADisplayLink(target: self, selector: #selector(step(_:)))
            next.add(to: .main, forMode: .common); link = next
        } else if !value.running { stop() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let bottom = max(12, bounds.height - CGFloat(pointSize) * 1.8)
        if abs(textContainerInset.bottom - bottom) > 1 { textContainerInset.bottom = bottom }
        if measuredWidth != bounds.width, bounds.width > 0 {
            measuredWidth = bounds.width
            layoutManager.ensureLayout(for: textContainer)
            pointsPerWord = layoutManager.usedRect(for: textContainer).height / CGFloat(wordCount)
        }
    }
    func stop() { link?.invalidate(); link = nil; lastTimestamp = nil }
    @objc private func step(_ tick: CADisplayLink) {
        defer { lastTimestamp = tick.timestamp }
        guard let previous = lastTimestamp, !isDragging, !isDecelerating else { return }
        let limit = max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
        if contentOffset.y < limit {
            contentOffset.y = min(limit, contentOffset.y + wordsPerMinute / 60 * pointsPerWord * min(CGFloat(tick.timestamp - previous), 0.12))
        }
    }
}

struct RehearsalView: View {
    let script: Script
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cueWPM") private var speed = 125.0
    @AppStorage("cueSize") private var fontSize = 27.0
    @AppStorage("cueMirror") private var mirror = false
    @AppStorage("voiceFollow") private var voiceMode = false
    @State private var timedRead = false
    @StateObject private var voice = VoiceFollower()
    @State private var running = false
    @State private var reset = 0
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                SectionLabel("Rehearsal"); Spacer()
                Button("Timed read") { running = false; voice.stop(); timedRead = true }
                Button("Done") { dismiss() }
            }
            Text(script.displayTitle).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            Prompter(text: script.body, size: fontSize, speed: speed, running: running && !voice.listening, reset: reset, mirrored: mirror, speechOffset: voice.listening ? voice.offset : nil)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 16) {
                IconControl(icon: "backward.end.fill", label: "Restart script") { reset += 1 }
                Button { running.toggle() } label: {
                    Label(running ? "Pause" : "Read", systemImage: running ? "pause.fill" : "play.fill")
                }.buttonStyle(PrimaryStyle())
                IconControl(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Mirror text", selected: mirror) { mirror.toggle() }
            }
            Toggle("Follow my voice", isOn: $voiceMode)
            if voiceMode && !voice.message.isEmpty { Text(voice.message).font(.caption) }
            ValueSlider(title: "Reading pace", value: $speed, range: 50...260, step: 1, display: "\(Int(speed)) wpm")
        }.padding(16).background(Color.ink.ignoresSafeArea())
        .task(id: "\(running)-\(voiceMode)-\(reset)-\(scene == .background)") {
            if scene == .background { running = false; voice.stop() }
            else if running && voiceMode { await voice.start(script: script.body, reset: reset, cameraInput: nil) }
            else { voice.stop() }
        }
        .sheet(isPresented: $timedRead) { TimedRehearsal(script: script) }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { voice.stop(); UIApplication.shared.isIdleTimerDisabled = false }
    }
}
