import SwiftUI
import AVFoundation
import Speech

struct StudioView: View {
    @ObservedObject var camera: Camera
    @Binding var capturing: Bool
    var scripts: () -> Void
    @EnvironmentObject var library: Library
    @Environment(\.scenePhase) private var scene
    @Environment(\.verticalSizeClass) private var vertical
    @AppStorage("definition") private var definition: Definition = .hd
    @AppStorage("frontLens") private var front = true
    @AppStorage("cueWPM") private var speed = 125.0
    @AppStorage("cueSize") private var fontSize = 27.0
    @AppStorage("cueMirror") private var mirror = false
    @AppStorage("cueShade") private var shade = 0.48
    @AppStorage("countIn") private var countIn = 3
    @State private var grade = Grade()
    @State private var panel: StudioPanel?
    @AppStorage("voiceFollow") private var voiceMode = false
    @StateObject private var voice = VoiceFollower()
    @State private var running = false
    @State private var reset = 0
    @State private var counting: Int?
    @State private var timer: Task<Void, Never>?
    @State private var retry = 0
    @State private var manualFocus = false
    @State private var lensPosition = 0.5
    @State private var showText = true
    enum StudioPanel: String, Identifiable { case camera, prompt, script; var id: Self { self } }
    private var locked: Bool { camera.recording || camera.busy || counting != nil }
    private var script: Script? { library.script }
    private var compact: Bool { vertical == .compact }
    private var remoteState: RemoteState {
        RemoteState(available: scene == .active && panel == nil && camera.status == .ready,
                    recording: camera.recording, scrolling: running, countdown: counting ?? 0, speed: Int(speed), busy: camera.busy)
    }
    private func watchAction(_ command: RemoteAction) -> Bool {
        guard remoteState.available else { return false }
        switch command {
        case .start: guard !locked else { return false }; beginCount()
        case .stop: guard camera.recording && !camera.busy else { return false }; camera.stop()
        case .cancelCountdown: guard counting != nil else { return false }; cancelCount()
        case .pause: running = false
        case .play: guard script != nil && showText else { return false }; running = true
        case .faster: speed = min(260, speed + 5)
        case .slower: speed = max(50, speed - 5)
        case .mark: guard camera.recording else { return false }; camera.markMoment()
        case .refresh: break
        }
        return true
    }
    private var sessionKey: String { "\(definition.rawValue)-\(front)-\(scene == .active)-\(retry)" }
    var body: some View {
        VStack(spacing: compact ? 4 : 10) {
            if !compact && !locked {
                StudioHeader(title: "Take One") {
                    Button { panel = .camera } label: {
                        HStack(spacing: 6) { Image(systemName: "slider.horizontal.3"); Text("\(definition.rawValue) · 30").monospacedDigit() }
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 9).background(Color.raised, in: Capsule())
                    }.foregroundStyle(.white).accessibilityLabel("Camera settings, \(definition.rawValue), 30 frames per second")
                }
            }
            let layout = compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
            layout {
                monitor
                VStack(spacing: compact ? 8 : 12) {
                    if !locked { scriptRow }
                    controls
                }.frame(width: compact ? 217 : nil)
            }.padding(.horizontal, compact ? 6 : 14)
        }.padding(.vertical, compact ? 3 : 5)
        .task(id: sessionKey) {
            if scene == .active { await camera.activate(definition: definition, front: front) }
            else { cancelCount(); camera.suspend() }
        }
        .task(id: "\(running)-\(showText)-\(voiceMode)-\(reset)-\(camera.hasSpeechInput)-\(scene == .active)") {
            if running && showText && voiceMode && camera.hasSpeechInput && scene == .active, let script {
                await voice.start(script: script.body, reset: reset, cameraInput: camera.speechInput, allowPermissionPrompt: !camera.recording)
            } else { voice.stop() }
        }
        .task(id: voiceMode) {
            if voiceMode && !locked && SFSpeechRecognizer.authorizationStatus() == .notDetermined { try? await ContentAnalysis.speechPermission() }
        }
        .onChange(of: locked) { _, value in capturing = value }
        .onChange(of: camera.recording) { _, value in
            running = value
            UIApplication.shared.isIdleTimerDisabled = value
        }
        .onChange(of: script?.id) { _, _ in reset += 1 }
        .onChange(of: camera.status) { _, status in
            if status == .ready && manualFocus { camera.setFocusPosition(lensPosition) }
        }
        .onChange(of: grade) { _, value in camera.setGrade(value) }
        .onAppear {
            camera.setGrade(grade)
            WatchRemote.shared.handle = watchAction
            WatchRemote.shared.publish(remoteState)
        }
        .onChange(of: remoteState) { _, state in
            WatchRemote.shared.handle = watchAction
            WatchRemote.shared.publish(state)
        }
        .onDisappear {
            WatchRemote.shared.handle = nil; WatchRemote.shared.publish(RemoteState())
            voice.stop(); cancelCount(); camera.suspend(); capturing = false; UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(item: $panel) { sheet in
            switch sheet {
            case .camera: settings
            case .prompt: promptSettings
            case .script: ScriptForm(initial: script ?? Script(), onSave: { _ in })
            }
        }
    }

    private var monitor: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                CameraMonitor(camera: camera)
                if let frame = camera.frame, grade != Grade(), camera.status == .ready {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height).clipped().allowsHitTesting(false)
                }
                if camera.status == .ready {
                    VStack(spacing: 6) {
                        HStack {
                            statusPill
                            Spacer()
                            if !locked {
                                Button { panel = .camera } label: { Image(systemName: "camera.aperture").padding(9).background(.black.opacity(0.6), in: Circle()) }
                                .accessibilityLabel("Focus and camera settings")
                            }
                        }
                        if showText, let script, !script.body.isEmpty {
                            HStack(spacing: 0) {
                                Capsule().fill(Color.lime).frame(width: 3, height: 28).padding(.leading, 4)
                                Prompter(text: script.body, size: fontSize, speed: speed, running: running && !voice.listening, reset: reset, mirrored: mirror, speechOffset: voice.listening ? voice.offset : nil)
                            }.frame(maxWidth: compact ? 580 : .infinity)
                            .frame(height: min(geo.size.height * 0.51, fontSize * 6.3))
                            .background(.black.opacity(shade), in: RoundedRectangle(cornerRadius: 12))
                        }
                        Spacer()
                        HStack {
                            Text(front ? "FRONT" : "REAR").font(.caption2.monospaced().bold()).tracking(1)
                            Spacer()
                            if showText && script != nil {
                                Button { reset += 1 } label: { Image(systemName: "backward.end.fill").padding(8) }.accessibilityLabel("Rewind script")
                                Button { running.toggle() } label: { Image(systemName: running ? "pause.fill" : "play.fill").padding(8) }
                                    .accessibilityLabel(running ? "Pause teleprompter" : "Rehearse script")
                            }
                        }.padding(.horizontal, 10).padding(.vertical, 3).background(.black.opacity(0.56), in: Capsule())
                    }.padding(10)
                } else {
                    unavailable
                }
                if let counting {
                    Text("\(counting)").font(.system(size: 82, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.lime).frame(width: 130, height: 130).background(.black.opacity(0.7), in: Circle())
                        .accessibilityLabel("Recording in \(counting)")
                }
            }.frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 19)).overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.12)) }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle().fill(camera.recording ? Color.coral : .lime).frame(width: 7, height: 7)
            if let began = camera.began {
                TimelineView(.periodic(from: began, by: 0.25)) { tick in Text(clockText(tick.date.timeIntervalSince(began))) }
            } else { Text("STANDBY") }
        }.font(.caption.monospaced().weight(.bold)).padding(.horizontal, 10).padding(.vertical, 7).background(.black.opacity(0.65), in: Capsule())
    }

    @ViewBuilder private var unavailable: some View {
        ZStack {
            RadialGradient(colors: [.raised, .ink], center: .center, startRadius: 3, endRadius: 230)
            VStack(spacing: 9) {
                switch camera.status {
                case .loading:
                    ProgressView().tint(.lime); Text("Opening camera").font(.headline)
                case .blocked:
                    Image(systemName: "video.slash").font(.title)
                    Text("Camera access needed").font(.headline)
                    Text("Enable camera and microphone access in Settings to record a take.").font(.subheadline).foregroundStyle(Color.muted)
                    Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }.tint(.lime)
                case .unavailable(let reason):
                    Image(systemName: "viewfinder").font(.title).foregroundStyle(Color.lime)
                    Text("Camera unavailable").font(.headline)
                    Text(reason).font(.subheadline).foregroundStyle(Color.muted)
                    HStack {
                        Button("Retry camera") { retry += 1 }
                        Button("Camera settings") { panel = .camera }.disabled(locked)
                    }.tint(.lime)
                case .ready: EmptyView()
                }
            }.padding(16).multilineTextAlignment(.center)
        }
    }

    private var scriptRow: some View {
        HStack(spacing: 10) {
            Button(action: scripts) {
                HStack(spacing: 10) {
                    Image(systemName: "text.alignleft").font(.headline).foregroundStyle(Color.lime)
                    VStack(alignment: .leading, spacing: 3) {
                        SectionLabel("Script")
                        Text(script?.displayTitle ?? "Choose a script").font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.foregroundStyle(.white)
            Button { panel = .script } label: { Image(systemName: "square.and.pencil").frame(width: 40, height: 40) }.accessibilityLabel("Edit script")
        }.padding(.horizontal, 13).padding(.vertical, 6).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
    }
    private var controls: some View {
        HStack {
            IconControl(icon: "textformat.size", label: "Teleprompter controls") { panel = .prompt }
            Spacer()
            Button {
                if camera.recording { camera.stop() }
                else if counting != nil { cancelCount() }
                else { beginCount() }
            } label: {
                ZStack {
                    Circle().strokeBorder(camera.status == .ready ? Color.white : Color.muted, lineWidth: 3)
                    if camera.recording || counting != nil { RoundedRectangle(cornerRadius: 7).fill(Color.coral).frame(width: 25, height: 25) }
                    else { Circle().fill(Color.coral).padding(6) }
                }.frame(width: compact ? 57 : 67, height: compact ? 57 : 67)
            }.disabled((camera.status != .ready && !camera.recording) || camera.busy)
            .accessibilityLabel(camera.recording ? "Stop recording" : (counting != nil ? "Cancel countdown" : "Record take"))
            Spacer()
            IconControl(icon: "arrow.triangle.2.circlepath.camera", label: "Switch camera") { front.toggle() }.disabled(locked).opacity(locked ? 0.35 : 1)
        }.padding(.horizontal, compact ? 1 : 22).padding(.bottom, 2)
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Recording") {
                    Picker("Resolution", selection: $definition) { ForEach(Definition.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    LabeledContent("Frame rate", value: "30 fps")
                    Picker("Lens", selection: $front) { Text("Front").tag(true); Text("Rear").tag(false) }
                    Picker("Countdown", selection: $countIn) { ForEach([0, 3, 5], id: \.self) { Text($0 == 0 ? "Off" : "\($0)s").tag($0) } }
                }
                SoundCheckSection(camera: camera, script: script?.body ?? "")
                Section("Focus") {
                    if camera.manualFocusAvailable {
                        Toggle("Manual focus", isOn: $manualFocus)
                            .onChange(of: manualFocus) { _, enabled in camera.setFocusPosition(enabled ? lensPosition : nil) }
                        if manualFocus {
                            ValueSlider(title: "Lens position", value: $lensPosition, range: 0...1, display: String(format: "%.2f", lensPosition))
                                .onChange(of: lensPosition) { _, value in camera.setFocusPosition(value) }
                        }
                    } else { Text("This lens uses the focus modes available on your iPhone.").font(.footnote) }
                }
                Section("Image") {
                    Picker("Look", selection: $grade.look) { ForEach(Look.allCases) { Text($0.rawValue).tag($0) } }
                    ValueSlider(title: "Portrait blur", value: $grade.blur, range: 0...1, display: "\(Int(grade.blur * 100))%")
                }
                if !camera.monitorAvailable { Text("This camera format shows the original image while filming. Your selected look and blur appear in the editor and export.").font(.footnote) }
                Section { Text("Turn your iPhone before recording to choose portrait or landscape. Tap the camera view to set focus. Portrait blur keeps people clear and softens the background.").font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Camera settings").toolbar { Button("Done") { panel = nil } }
        }.presentationDetents([.medium, .large])
    }
    private var promptSettings: some View {
        NavigationStack {
            Form {
                Toggle("Follow my voice", isOn: $voiceMode)
                if voiceMode && !camera.hasSpeechInput { Text("Timed scrolling is active for this camera format. Voice-follow is also available in Rehearse.").font(.footnote) }
                if voiceMode && !voice.message.isEmpty { Text(voice.message).font(.footnote) }
                Toggle("Show script", isOn: $showText)
                Toggle("Mirror for prompter glass", isOn: $mirror)
                ValueSlider(title: "Scroll speed", value: $speed, range: 50...260, step: 1, display: "\(Int(speed)) wpm")
                ValueSlider(title: "Text size", value: $fontSize, range: 16...56, step: 1, display: "\(Int(fontSize)) pt")
                ValueSlider(title: "Background shade", value: $shade, range: 0...0.95, display: "\(Int(shade * 100))%")
                Button("Restart script") { reset += 1; panel = nil }
            }.navigationTitle("Teleprompter").toolbar { Button("Done") { panel = nil } }
        }.presentationDetents([.medium, .large])
    }
    private func cancelCount() { timer?.cancel(); timer = nil; counting = nil }
    private func beginCount() {
        cancelCount(); running = false; reset += 1
        let seconds = countIn
        timer = Task { @MainActor in
            if seconds > 0 {
                for n in (1...seconds).reversed() {
                    counting = n
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            counting = nil
            guard !Task.isCancelled, scene == .active else { return }
            camera.start(grade: grade, name: script?.displayTitle ?? "New take", script: script)
        }
    }
}
