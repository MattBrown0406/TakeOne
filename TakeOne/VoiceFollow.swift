import Speech
import SwiftUI
import AVFoundation

/// Capture delegates can hand off microphone samples without touching UI state.
final class SpeechInput: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }; request = next
    }
    func append(_ sample: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }; request?.appendAudioSampleBuffer(sample)
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }; request?.append(buffer)
    }
}

@MainActor
final class VoiceFollower: ObservableObject {
    @Published var offset: Int?
    @Published var listening = false
    @Published var message = ""
    private var input: SpeechInput?
    private var engine: AVAudioEngine?
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var pass = UUID()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var generation = UUID()
    private var matcher = ScriptMatcher("")
    private var matchedScript = ""
    private var matchedReset: Int?
    func stop() {
        generation = UUID(); input?.set(nil); input = nil; task?.cancel(); task = nil
        if let engine {
            engine.stop(); engine.inputNode.removeTap(onBus: 0)
        }
        if let previousAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(previousAudio.0, mode: previousAudio.1, options: previousAudio.2)
            self.previousAudio = nil
        }
        engine = nil; listening = false
    }
    func start(script: String, reset: Int, cameraInput: SpeechInput?, allowPermissionPrompt: Bool = true) async {
        stop(); message = ""; let token = generation
        if matchedScript != script || matchedReset != reset {
            matcher = ScriptMatcher(script); matchedScript = script; matchedReset = reset; offset = nil
        }
        do {
            if !allowPermissionPrompt && SFSpeechRecognizer.authorizationStatus() != .authorized {
                throw StudioError("Enable voice-follow before recording to grant speech access. Timed scrolling is active.")
            }
            try await ContentAnalysis.speechPermission()
            try Task.checkCancellation()
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
                throw StudioError("Voice-follow is unavailable for this language. Using timed scrolling.")
            }
            let input = cameraInput ?? SpeechInput()
            if cameraInput == nil {
                guard await AVAudioApplication.requestRecordPermission() else { throw StudioError("Microphone access is required for voice-follow.") }
                try Task.checkCancellation()
                guard token == generation else { return }
                let session = AVAudioSession.sharedInstance()
                previousAudio = (session.category, session.mode, session.categoryOptions)
                try session.setCategory(.record, mode: .measurement); try session.setActive(true)
                let engine = AVAudioEngine(), node = engine.inputNode
                let format = node.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw StudioError("No microphone is available.") }
                node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in input.append(buffer) }
                self.engine = engine; try engine.start()
            }
            guard token == generation else { return }
            self.recognizer = recognizer; self.input = input
            listening = true; beginPass(token)
        } catch {
            if !Task.isCancelled && token == generation { stop(); message = error.localizedDescription }
        }
    }
    private func beginPass(_ token: UUID) {
        let passID = UUID(); pass = passID
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true; request.shouldReportPartialResults = true
        input?.set(request)
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.generation == token, self.pass == passID else { return }
                if let result, let next = self.matcher.locate(result.bestTranscription.formattedString) { self.offset = next }
                if let error, (error as NSError).domain == "kAFAssistantErrorDomain", (error as NSError).code == 1110 {
                    try? await Task.sleep(for: .milliseconds(350))
                    if self.generation == token && self.pass == passID { self.beginPass(token) }
                } else if let error {
                    self.stop(); self.message = "Voice-follow stopped. Timed scrolling is active. " + error.localizedDescription
                } else if result?.isFinal == true { self.beginPass(token) }
            }
        }
    }
}
