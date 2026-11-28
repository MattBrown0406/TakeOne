import AVFoundation
import SwiftUI
import UIKit

// Session configuration is confined to work, preview frames to displayQueue, and observable state to the main queue.
final class Camera: NSObject, @unchecked Sendable, ObservableObject, AVCaptureFileOutputRecordingDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    enum Status: Equatable { case loading, ready, blocked, unavailable(String) }
    @Published private(set) var status: Status = .loading
    @Published private(set) var recording = false
    @Published private(set) var busy = false
    @Published private(set) var began: Date?
    @Published private(set) var manualFocusAvailable = false
    @Published private(set) var monitorAvailable = true
    @Published var frame: CGImage?
    @Published var message: String?
    @Published var finished: RecordingReceipt?
    let speechInput = SpeechInput()
    @Published private(set) var hasSpeechInput = false
    private let speechAudio = AVCaptureAudioDataOutput()
    private let speechQueue = DispatchQueue(label: "studio.takeone.speech")
    let session = AVCaptureSession()
    private let work = DispatchQueue(label: "studio.takeone.camera", qos: .userInitiated)
    private let displayQueue = DispatchQueue(label: "studio.takeone.monitor", qos: .userInitiated)
    private let renderer = FrameRenderer()
    private let movie = AVCaptureMovieFileOutput()
    private let display = AVCaptureVideoDataOutput()
    private var manualFocus = false
    private var device: AVCaptureDevice?
    private var active = false
    private var pendingRecording = false
    private var configureAfterFinish = false
    private var stopWhenStarted = false
    private var requested: (Definition, Bool) = (.hd, true)
    private var lastFrame: Double = 0
    private var monitorGrade = Grade()
    private var take: RecordingReceipt?
    private var captureAngle: CGFloat = 90
    private var previewAngle: CGFloat = 90
    @Published private(set) var monitorDevice: AVCaptureDevice?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(resume), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(sessionError), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func interrupted() {
        DispatchQueue.main.async { self.status = .unavailable("Camera interrupted. Waiting for the camera to become available.") }
    }
    @objc private func resume() {
        work.async { if self.active { self.configure() } }
    }
    @objc private func sessionError(_ n: Notification) {
        let error = n.userInfo?[AVCaptureSessionErrorKey] as? AVError
        if error?.code == .mediaServicesWereReset { resume() }
        else { publish(.unavailable(error?.localizedDescription ?? "The camera session stopped.")) }
    }
    private func publish(_ value: Status) { DispatchQueue.main.async { self.status = value } }

    @MainActor func activate(definition: Definition, front: Bool) async {
        status = .loading
        for type: AVMediaType in [.video, .audio] {
            let permission = AVCaptureDevice.authorizationStatus(for: type)
            let granted: Bool
            if permission == .notDetermined { granted = await AVCaptureDevice.requestAccess(for: type) }
            else { granted = permission == .authorized }
            guard !Task.isCancelled else { return }
            guard granted else { status = .blocked; return }
        }
        guard !Task.isCancelled else { return }
        work.async {
            self.active = true
            self.requested = (definition, front)
            self.configure()
        }
    }
    func suspend() {
        work.async {
            self.active = false
            if self.movie.isRecording { self.movie.stopRecording() }
            else if self.pendingRecording { self.stopWhenStarted = true }
            else if self.session.isRunning { self.session.stopRunning() }
        }
    }
    private func configure() {
        guard !movie.isRecording, !pendingRecording else { configureAfterFinish = true; return }
        configureAfterFinish = false
        publish(.loading)
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        let definition = requested.0
        do {
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: requested.1 ? .front : .back) else {
                throw StudioError("This camera is unavailable. Switch lenses or import a video in Cuts.")
            }
            guard let mic = AVCaptureDevice.default(for: .audio) else { throw StudioError("No microphone is available.") }
            let camIn = try AVCaptureDeviceInput(device: camera)
            let micIn = try AVCaptureDeviceInput(device: mic)
            for input in [camIn, micIn] {
                guard session.canAddInput(input) else { throw StudioError("Could not connect the camera or microphone.") }
                session.addInput(input)
            }
            let matches = camera.formats.filter {
                let size = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return size.width == Int32(definition.width) && size.height == Int32(definition.height) &&
                    $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
            }
            guard let format = matches.first(where: { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }) ?? matches.first else {
                throw StudioError("This lens does not support \(definition.rawValue) at 30 fps. Choose another resolution or lens.")
            }
            try camera.lockForConfiguration()
            camera.activeFormat = format
            camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            if camera.isFocusModeSupported(.continuousAutoFocus) { camera.focusMode = .continuousAutoFocus }
            camera.unlockForConfiguration()
            manualFocus = false
            device = camera
            display.alwaysDiscardsLateVideoFrames = true
            display.automaticallyConfiguresOutputBufferDimensions = false
            display.deliversPreviewSizedOutputBuffers = true
            display.videoSettings = [:]
            display.setSampleBufferDelegate(self, queue: displayQueue)
            guard session.canAddOutput(movie) else { throw StudioError("The camera cannot run the selected recording format.") }
            session.addOutput(movie)
            let canMonitor = session.canAddOutput(display)
            if canMonitor { session.addOutput(display) }
            let canHear = session.canAddOutput(speechAudio)
            if canHear {
                speechAudio.setSampleBufferDelegate(self, queue: speechQueue)
                session.addOutput(speechAudio)
            }
            DispatchQueue.main.async { self.hasSpeechInput = canHear }
            let manual = camera.isLockingFocusWithCustomLensPositionSupported
            DispatchQueue.main.async { self.monitorDevice = camera; self.manualFocusAvailable = manual; self.monitorAvailable = canMonitor; self.frame = nil }
            updateConnections()
            if let connection = movie.connection(with: .video), movie.availableVideoCodecTypes.contains(.hevc) {
                movie.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
            }
            session.commitConfiguration()
            session.startRunning()
            publish(session.isRunning ? .ready : .unavailable("The camera could not start."))
        } catch {
            session.commitConfiguration()
            publish(.unavailable(error.localizedDescription))
        }
    }
    private func updateConnections() {
        for connection in [display.connection(with: .video), movie.connection(with: .video)].compactMap({ $0 }) {
            let angle = connection === movie.connection(with: .video) ? captureAngle : previewAngle
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = requested.1
            }
        }
    }
    func align(capture: CGFloat, preview: CGFloat) {
        work.async {
            self.captureAngle = capture; self.previewAngle = preview
            guard !self.movie.isRecording, !self.pendingRecording else { return }
            self.updateConnections()
        }
    }
    func setGrade(_ grade: Grade) {
        displayQueue.async {
            self.monitorGrade = grade
            DispatchQueue.main.async { self.frame = nil }
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === speechAudio { speechInput.append(sampleBuffer); return }
        guard monitorGrade != Grade() else { return }
        let now = CACurrentMediaTime()
        guard now - lastFrame >= 1 / 15.0, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        autoreleasepool {
            let input = CIImage(cvPixelBuffer: pixel)
            let scale = min(1, 800 / max(input.extent.width, input.extent.height))
            let image = renderer.apply(monitorGrade, to: input.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
            if let cg = FrameRenderer.context.createCGImage(image, from: image.extent) {
                DispatchQueue.main.async { self.frame = cg }
            }
        }
    }
    func setFocusPosition(_ position: Double?) {
        work.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if let position, device.isLockingFocusWithCustomLensPositionSupported {
                self.manualFocus = true
                device.setFocusModeLocked(lensPosition: Float(position), completionHandler: nil)
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                self.manualFocus = false
                device.focusMode = .continuousAutoFocus
            }
        }
    }
    func focus(at point: CGPoint) {
        work.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            defer { d.unlockForConfiguration() }
            if !self.manualFocus, d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus) {
                d.focusPointOfInterest = point; d.focusMode = .autoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = point; d.exposureMode = .continuousAutoExposure
            }
        }
    }
    @MainActor func start(grade: Grade, name: String, script: Script? = nil) {
        guard status == .ready, !busy, !recording else { return }
        busy = true
        work.async {
            guard self.active, self.session.isRunning, !self.session.isInterrupted, !self.movie.isRecording else {
                DispatchQueue.main.async { self.busy = false }; return
            }
            do {
                let take = RecordingReceipt(grade: grade, name: name, script: script)
                try FileManager.default.createDirectory(at: Vault.media, withIntermediateDirectories: true)
                try take.persist()
                self.take = take
                self.stopWhenStarted = false
                self.pendingRecording = true
                self.movie.startRecording(to: take.movie, recordingDelegate: self)
            } catch { DispatchQueue.main.async { self.busy = false; self.message = error.localizedDescription } }
        }
    }
    func markMoment() {
        work.async {
            let time = self.movie.recordedDuration.seconds
            if self.movie.isRecording, time.isFinite { self.take?.moments.append(max(0, time)) }
        }
    }

    func microphoneLevels() async -> (average: Float, peak: Float)? {
        await withCheckedContinuation { continuation in
            work.async {
                let input = self.speechAudio.connection(with: .audio) ?? self.movie.connection(with: .audio)
                let channels = input?.audioChannels ?? []
                guard let average = channels.map(\.averagePowerLevel).max(),
                      let peak = channels.map(\.peakHoldLevel).max(), self.session.isRunning else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: (average, peak))
            }
        }
    }
    @MainActor func stop() {
        guard recording, !busy else { return }
        busy = true
        work.async { if self.movie.isRecording { self.movie.stopRecording() } }
    }
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { self.recording = true; self.busy = false; self.began = Date() }
        work.async { if !self.active || self.stopWhenStarted { self.movie.stopRecording() } }
    }
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        let ns = error as NSError?
        let success = ns == nil || ns?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        work.async {
            self.pendingRecording = false
            let take = self.take
            self.take = nil
            // The initial receipt already protects the movie if storage fills while saving markers.
            if let take, !take.moments.isEmpty { try? take.persist() }
            if !self.active, self.session.isRunning { self.session.stopRunning() }
            if self.active && self.configureAfterFinish { self.configure() } else { self.updateConnections() }
            DispatchQueue.main.async {
                self.recording = false; self.busy = false; self.began = nil
                self.finished = take
                if !success { self.message = ns?.localizedDescription ?? "Recording stopped before completion." }
            }
        }
    }
}

final class MonitorView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    weak var camera: Camera?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observations: [NSKeyValueObservation] = []
    func configureRotation() {
        guard let device = camera?.monitorDevice else { return }
        if let rotation, rotation.device === device {
            updatePreviewAngle(rotation.videoRotationAngleForHorizonLevelPreview)
            return
        }
        observations.removeAll()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        rotation = coordinator
        observations = [\AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview,
                        \AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelCapture].map { key in
            coordinator.observe(key, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.applyRotation() }
            }
        }
    }
    private func applyRotation() {
        guard let rotation else { return }
        let angle = rotation.videoRotationAngleForHorizonLevelPreview
        updatePreviewAngle(angle)
        camera?.align(capture: rotation.videoRotationAngleForHorizonLevelCapture, preview: angle)
    }
    private func updatePreviewAngle(_ angle: CGFloat) {
        if camera?.recording != true, let connection = preview.connection,
           connection.videoRotationAngle != angle, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }
    @objc func tapped(_ tap: UITapGestureRecognizer) {
        camera?.focus(at: preview.captureDevicePointConverted(fromLayerPoint: tap.location(in: self)))
        let ring = CAShapeLayer()
        let p = tap.location(in: self)
        ring.path = UIBezierPath(roundedRect: CGRect(x: p.x - 24, y: p.y - 24, width: 48, height: 48), cornerRadius: 8).cgPath
        ring.strokeColor = UIColor(white: 1, alpha: 0.95).cgColor; ring.fillColor = UIColor.clear.cgColor
        layer.addSublayer(ring)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { ring.removeFromSuperlayer() }
    }
}

struct CameraMonitor: UIViewRepresentable {
    @ObservedObject var camera: Camera
    func makeUIView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.camera = camera; view.preview.session = camera.session; view.preview.videoGravity = .resizeAspect
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(MonitorView.tapped(_:))))
        return view
    }
    func updateUIView(_ view: MonitorView, context: Context) { view.configureRotation() }
}
