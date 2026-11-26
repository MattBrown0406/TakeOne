import AVFoundation
import SwiftUI

struct SoundCheckSection: View {
    @ObservedObject var camera: Camera
    let script: String
    @State private var task: Task<Void, Never>?
    @State private var prompt = ""
    @State private var microphone = ""
    @State private var measurement = ""
    @State private var active = false
    var body: some View {
        Section("Five-second sound check") {
            if !microphone.isEmpty { LabeledContent("Input", value: microphone) }
            if !prompt.isEmpty { Text(prompt) }
            if !measurement.isEmpty { Text(measurement).font(.caption.monospacedDigit()) }
            if active { Button("Cancel check") { task?.cancel() } }
            else { Button("Check microphone") { start() }.disabled(camera.status != .ready || camera.recording) }
        }.onDisappear { task?.cancel() }
    }
    private func start() {
        active = true; measurement = ""
        let route = AVAudioSession.sharedInstance().currentRoute.inputs
        microphone = route.map(\.portName).joined(separator: ", ")
        prompt = "Stay quiet for one second."
        task = Task { @MainActor in
            defer { active = false }
            var room = [Float](), voice = [Float](), peaks = [Float]()
            do {
                for tick in 0..<50 {
                    if tick == 10 {
                        let line = TakeLines.sentences(script).first ?? "Today I’m recording a short sound check."
                        prompt = "Read aloud: “\(line)”"
                    }
                    try await Task.sleep(for: .milliseconds(100))
                    guard AVAudioSession.sharedInstance().currentRoute.inputs.map(\.uid) == route.map(\.uid),
                          let level = await camera.microphoneLevels() else { throw StudioError("Microphone changed or became unavailable. Start the check again.") }
                    if tick < 10 { room.append(level.average) }
                    else { voice.append(level.average); peaks.append(level.peak) }
                }
                let floor = room.sorted()[room.count/2], speech = voice.sorted()[voice.count * 3/4], peak = peaks.max() ?? -160
                measurement = String(format: "Room %.0f dBFS · Speech %.0f dBFS · Peak %.0f dBFS", floor, speech, peak)
                prompt = SoundAdvice.result(room: floor, speech: speech, peak: peak)
            } catch is CancellationError { prompt = ""; measurement = "" }
            catch { prompt = error.localizedDescription }
        }
    }
}
