import SwiftUI
import AVFoundation
import PhotosUI

struct ScriptsView: View {
    @EnvironmentObject var library: Library
    let record: () -> Void
    @State private var timed: Script?
    @State private var comparing: Script?
    @State private var rehearsal: Script?
    @State private var editing: Script?
    @State private var deleting: Script?
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StudioHeader(title: "Scripts") { IconControl(icon: "plus", label: "New script", selected: true) { editing = Script() } }
            TextField("Search scripts", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 16)
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(library.catalog.scripts.filter { query.isEmpty || ($0.displayTitle + " " + $0.body).localizedCaseInsensitiveContains(query) }) { script in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                SectionLabel("\(script.words) words")
                                Spacer()
                                if library.catalog.selected == script.id { Label("On prompter", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Color.lime) }
                                Menu {
                                    Button("Timed rehearsal") { timed = script }
                                    Button("Compare takes") { comparing = script }
                                    Button("Edit script") { editing = script }
                                    Button("Duplicate") {
                                        var copy = script; copy.id = UUID(); copy.title = script.displayTitle + " copy"; editing = copy
                                    }
                                    Button("Delete", role: .destructive) { deleting = script }
                                } label: { Image(systemName: "ellipsis").frame(width: 40, height: 32) }.accessibilityLabel("Script actions")
                            }
                            Button { editing = script } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(script.displayTitle).font(.title2.bold())
                                    Text(script.body).font(.subheadline).lineLimit(3).foregroundStyle(Color.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.multilineTextAlignment(.leading)
                            HStack(spacing: 22) {
                                Button { rehearsal = script } label: { Label("Rehearse", systemImage: "play.fill").font(.subheadline.weight(.semibold)) }
                                Button { library.select(script.id); record() } label: {
                                Label("Use in studio", systemImage: "video.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Color.lime)
                                }
                            }
                        }.padding(16).background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if library.catalog.scripts.isEmpty { ContentUnavailableView("No scripts yet", systemImage: "text.alignleft", description: Text("Tap + to write or paste your first script.")) }
                }.padding(.horizontal, 16)
            }
        }.sheet(item: $editing) { ScriptForm(initial: $0, onSave: { _ in }) }
            .sheet(item: $timed) { TimedRehearsal(script: $0) }
            .sheet(item: $comparing) { TakeComparison(script: $0) }
            .fullScreenCover(item: $rehearsal) { RehearsalView(script: $0) }
            .alert("Delete this script?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Delete", role: .destructive) { if let deleting { library.deleteScript(deleting.id) } }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct ScriptForm: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    @State private var writing = false
    @State private var script: Script
    let onSave: (Script) -> Void
    init(initial: Script, onSave: @escaping (Script) -> Void) { _script = State(initialValue: initial); self.onSave = onSave }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Title")
                TextField("Untitled script", text: $script.title).font(.title2.bold()).textFieldStyle(.plain)
                Divider()
                HStack {
                    SectionLabel("Script")
                    Spacer()
                    Text("\(script.words) words").font(.caption.monospaced()).foregroundStyle(Color.muted)
                }
                TextEditor(text: $script.body).font(.system(size: 20)).scrollContentBackground(.hidden).padding(6)
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Script text")
                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.joined(separator: "\n")
                        if !script.body.isEmpty { script.body += "\n\n" }
                        script.body += text
                    }.labelStyle(.titleAndIcon)
                    Button { UIPasteboard.general.string = script.body } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.bordered).disabled(script.body.isEmpty)
                    Button { writing = true } label: { Label("Write", systemImage: "sparkles") }.buttonStyle(.bordered)
                    Spacer()
                }
            }.padding(18).background(Color.ink).navigationTitle("Script editor").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") {
                        script.updated = Date()
                        if library.saveScript(script) { onSave(script); dismiss() }
                    }.disabled(script.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }
        }.sheet(isPresented: $writing) { ScriptAssistant(source: script.body) { script.body = $0 } }
    }
}

struct Thumbnail: View {
    let file: String
    var time: Double = 0
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.raised
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: "film").foregroundStyle(Color.muted) }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.task(id: "\(file)-\(time)") {
            image = nil
            let asset = AVURLAsset(url: Vault.url(file))
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let range = try? await track.load(.timeRange) else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 520, height: 520)
            if let (cg, _) = try? await generator.image(at: CMTimeAdd(range.start, mediaTime(time))), !Task.isCancelled { image = UIImage(cgImage: cg) }
        }
    }
}

struct CutsView: View {
    @EnvironmentObject var library: Library
    let open: (Cut) -> Void
    @State private var item: PhotosPickerItem?
    @State private var importing = false
    @State private var deleting: Cut?
    @State private var discarding: RecordingReceipt?
    @State private var sharing: RecordingReceipt?
    @State private var cloudBrowser = false
    @State private var cloudCut: Cut?
    var body: some View {
        VStack(spacing: 12) {
            StudioHeader(title: "Cuts") {
                IconControl(icon: "icloud", label: "Cloud projects") { cloudBrowser = true }
                PhotosPicker(selection: $item, matching: .videos) {
                    Label("Import", systemImage: "plus").font(.subheadline.bold()).foregroundStyle(Color.ink)
                        .padding(.horizontal, 14).padding(.vertical, 9).background(Color.lime, in: Capsule())
                }.disabled(importing)
            }
            if importing { ProgressView("Importing video…") }
            if library.catalog.cuts.isEmpty && library.pendingRecordings.isEmpty {
                Spacer()
                ContentUnavailableView("Your first cut", systemImage: "film.stack", description: Text("Record a take in Studio or import a video from Photos to start editing."))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(library.pendingRecordings) { take in
                            HStack {
                                VStack(alignment: .leading) { Text(take.name).font(.headline); Text("Pending recording").font(.caption) }
                                Spacer()
                                if library.importingRecordings.contains(take.id) { ProgressView() }
                                else {
                                    Menu("Recover") {
                                        Button("Retry saving to Cuts") { Task { if let cut = await library.importRecording(take) { open(cut) } } }
                                        if FileManager.default.fileExists(atPath: take.movie.path) {
                                            Button("Share original movie") { sharing = take }
                                        }
                                        Button("Discard pending recording", role: .destructive) { discarding = take }
                                    }
                                }
                            }.padding(10).background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                        }
                        ForEach(library.catalog.cuts) { cut in
                            HStack(spacing: 13) {
                                Button { open(cut) } label: {
                                    HStack(spacing: 13) {
                                        if let clip = cut.clips.first { Thumbnail(file: clip.file, time: clip.start).frame(width: 82, height: 82).clipShape(RoundedRectangle(cornerRadius: 11)) }
                                        VStack(alignment: .leading, spacing: 5) {
                                            SectionLabel("\(cut.shape.rawValue)  ·  \(cut.definition.rawValue)")
                                            Text(cut.name).font(.headline).lineLimit(2)
                                            Text("\(clockText(cut.duration))  ·  \(cut.clips.count) \(cut.clips.count == 1 ? "clip" : "clips")")
                                                .font(.caption.monospaced()).foregroundStyle(Color.muted)
                                        }
                                        Spacer()
                                    }
                                }.foregroundStyle(.white)
                                Menu {
                                    Button("Open editor") { open(cut) }
                                    Button("Save draft to cloud") { cloudCut = cut }
                                    if let script = library.script, cut.recordedScript?.id != script.id {
                                        Button("Link to script: " + script.displayTitle) { var next = cut; next.recordedScript = script; library.save(next) }
                                    }
                                    Button("Duplicate edit") { var copy = cut; copy.id = UUID(); copy.name += " copy"; _ = library.save(copy) }
                                    Button("Delete", role: .destructive) { deleting = cut }
                                } label: { Image(systemName: "ellipsis").frame(width: 38, height: 44) }.accessibilityLabel("Cut actions")
                            }.padding(10).background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                        }
                    }.padding(.horizontal, 14)
                }
            }
        }.sheet(isPresented: $cloudBrowser) { CloudProjectsView() }
        .sheet(item: $sharing) { ShareActivity(urls: [$0.movie], copy: "") }
        .confirmationDialog("Discard this pending recording?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), presenting: discarding) { take in
            Button("Discard recording", role: .destructive) { library.discardRecording(take); discarding = nil }
        } message: { _ in Text("This removes the pending take and its original movie unless another cut uses it.") }
        .sheet(item: $cloudCut) { CloudProjectsView(cut: $0) }
        .task(id: item) {
            guard let selected = item else { return }
            importing = true
            defer { importing = false; item = nil }
            do {
                guard let movie = try await selected.loadTransferable(type: ImportedMovie.self) else { throw StudioError("Could not load this video from Photos.") }
                let (clip, shape, definition) = try await inspectMovie(movie.url)
                let cut = Cut(name: "Untitled cut", clips: [clip], shape: shape, definition: definition)
                try Task.checkCancellation()
                if library.save(cut) { movie.staged.keep(); open(cut) }
            } catch { if !Task.isCancelled { library.error = error.localizedDescription } }
        }.alert("Delete this cut and its unused media?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { library.deleteCut(deleting.id) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}
