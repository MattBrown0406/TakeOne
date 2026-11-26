import Foundation
import Security
import SwiftUI

enum DeviceSecret {
    private static func query(_ account: String, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    static func read(_ account: String, service: String) throws -> String? {
        var q = query(account, service)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else { throw StudioError("Unable to read the device Keychain.") }
        return key
    }
    static func save(_ key: String, for account: String, service: String) throws {
        let q = query(account, service)
        let attrs: [String: Any] = [kSecValueData as String: Data(key.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(q.merging(attrs) { _, b in b } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw StudioError("Could not save the key in Keychain.") }
    }
    static func remove(_ account: String, service: String) throws {
        let status = SecItemDelete(query(account, service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StudioError("Could not remove the saved key.") }
    }
}

enum Credentials {
    static func read(_ provider: AIProvider) throws -> String? { try DeviceSecret.read(provider.rawValue, service: "TakeOne.AI") }
    static func save(_ key: String, for provider: AIProvider) throws { try DeviceSecret.save(key, for: provider.rawValue, service: "TakeOne.AI") }
    static func remove(_ provider: AIProvider) throws { try DeviceSecret.remove(provider.rawValue, service: "TakeOne.AI") }
}

enum AIClient {
    static func ask(_ provider: AIProvider, system: String, content: String) async throws -> String {
        guard let key = try Credentials.read(provider), !key.isEmpty else { throw StudioError("Add your " + provider.rawValue + " API key in AI settings.") }
        let request = try ProviderWire.request(provider, model: provider.model, key: key, system: system, content: content)
        let session = URLSession(configuration: .ephemeral, delegate: FixedHost(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StudioError("No response from the provider.") }
        return try ProviderWire.text(provider, status: http.statusCode, data: data)
    }
}

struct ProviderSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("aiProvider") private var provider: AIProvider = .openAI
    @State private var model = ""
    @State private var key = ""
    @State private var saved = false
    @State private var status = ""
    var body: some View {
        NavigationStack {
            Form {
                Picker("Provider", selection: $provider) { ForEach(AIProvider.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
                Section("Connection") {
                    TextField("Model ID", text: $model).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField(saved ? "Replace saved API key" : "API key", text: $key).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Save connection") {
                        do {
                            let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !value.isEmpty { try Credentials.save(value, for: provider) }
                            UserDefaults.standard.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "model." + provider.rawValue)
                            load(); status = "Connection settings saved."
                        } catch { status = error.localizedDescription }
                    }.disabled(!saved && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if saved {
                        Label("Key saved on this iPhone", systemImage: "lock.fill")
                        Button("Remove key", role: .destructive) {
                            do { try Credentials.remove(provider); load() } catch { status = error.localizedDescription }
                        }
                    }
                }
                Text("Requests go directly to the selected provider and use your API billing. Generating copy sends clip text, visual labels, and your instructions. Script rewriting sends the draft script.").font(.footnote)
                if !status.isEmpty { Text(status).font(.footnote) }
            }.navigationTitle("AI settings").toolbar { Button("Done") { dismiss() } }
        }.onAppear { load() }.onChange(of: provider) { _, _ in load() }
    }
    private func load() {
        key = ""; model = provider.model; status = ""
        do { saved = try Credentials.read(provider) != nil } catch { saved = false; status = error.localizedDescription }
    }
}

struct CreativeDesk: View {
    let original: Cut
    @EnvironmentObject private var library: Library
    let apply: (Cut) -> Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage("aiProvider") private var provider: AIProvider = .openAI
    @State private var instructions = ""
    @State private var includeSpeech = true
    @State private var post: String
    @State private var edits: [SuggestedEdit] = []
    @State private var chosen = Set<Int>()
    @State private var settings = false
    @State private var busy = false
    @State private var message = ""
    @State private var work: Task<Void, Never>?
    init(cut: Cut, apply: @escaping (Cut) -> Bool) { original = cut; self.apply = apply; _post = State(initialValue: cut.postCopy ?? "") }
    var body: some View {
        NavigationStack {
            Form {
                Section("Creative brief") {
                    TextField("Audience, tone, or editing goal", text: $instructions, axis: .vertical)
                    Toggle("Transcribe missing speech on device", isOn: $includeSpeech)
                    Button("AI settings · " + provider.rawValue) { settings = true }
                    Button("Generate copy & edit suggestions") { generate(ai: true) }
                    Button("Suggest hashtags on device") { generate(ai: false) }
                }.disabled(busy)
                if busy { HStack { ProgressView(); Text(message); Spacer(); Button("Cancel") { work?.cancel() } } }
                else if !message.isEmpty { Text(message).font(.footnote) }
                Section("Post caption & hashtags") {
                    TextField("Write your post", text: $post, axis: .vertical).lineLimit(3...12)
                    Button("Copy post") { UIPasteboard.general.string = post }.disabled(post.isEmpty)
                }
                if !edits.isEmpty {
                    Section("Choose edits to apply") {
                        ForEach(edits) { edit in
                            Toggle(isOn: Binding(get: { chosen.contains(edit.clip) }, set: { if $0 { chosen.insert(edit.clip) } else { chosen.remove(edit.clip) } })) {
                                VStack(alignment: .leading) {
                                    Text("Clip " + String(edit.clip)).bold()
                                    Text(edit.reason)
                                    if let result = edit.revised(original.clips[edit.clip - 1]) {
                                        Text("\(clockText(result.start, precise: true))–\(clockText(result.end, precise: true)) · \(result.rate.formatted())× · \(result.grade.look.rawValue)").font(.caption)
                                    }
                                }
                            }
                        }
                    }
                }
            }.navigationTitle("Creative assistant").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") {
                    var next = original; next.postCopy = post
                    for edit in edits where chosen.contains(edit.clip) { if let updated = edit.revised(original.clips[edit.clip - 1]) { next.clips[edit.clip - 1] = updated } }
                    if apply(next) { dismiss() } else { message = library.error ?? "Could not save changes." }
                }.disabled(busy) }
            }
        }.sheet(isPresented: $settings) { ProviderSettings() }.onDisappear { work?.cancel() }
    }
    private func generate(ai: Bool) {
        busy = true; message = "Reading clip content…"
        let selectedProvider = provider
        work = Task {
            defer { busy = false }
            do {
                if ai, try Credentials.read(selectedProvider) == nil { throw StudioError("Add a key in AI settings first.") }
                var context: [[String: Any]] = []
                var labels: [String] = [], speech: [String] = []
                for (i, clip) in original.clips.enumerated() {
                    try Task.checkCancellation()
                    var lines = clip.visibleSubtitles.map(\.text)
                    if lines.isEmpty && includeSpeech && clip.volume > 0 {
                        message = "Reading speech in clip " + String(i + 1) + "…"
                        do { lines = try await ContentAnalysis.transcribe(clip).map(\.text) }
                        catch { try Task.checkCancellation() }
                    }
                    let words = (lines + [clip.caption]).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    let visual = try await ContentAnalysis.labels(clip, shape: original.shape)
                    speech.append(words); labels += visual
                    context.append(["clip": i + 1, "start": clip.start, "end": clip.end, "rate": clip.rate, "look": clip.grade.look.rawValue, "text": String(words.prefix(2500)), "visualLabels": visual])
                }
                try Task.checkCancellation()
                guard !speech.joined().isEmpty || !labels.isEmpty else { throw StudioError("Add or transcribe subtitles so suggestions can use the video’s content.") }
                if !ai {
                    let tags = ContentAnalysis.localTags(text: speech.joined(separator: " "), labels: labels)
                    guard !tags.isEmpty else { throw StudioError("Add descriptive subtitles to generate more specific hashtags.") }
                    let existing = Set(post.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() })
                    let fresh = tags.split(separator: " ").filter { !existing.contains($0.lowercased()) }.joined(separator: " ")
                    if !fresh.isEmpty { post += (post.isEmpty ? "" : "\n\n") + fresh }
                    message = ""; return
                }
                message = "Waiting for " + selectedProvider.rawValue + "…"
                let input = try JSONSerialization.data(withJSONObject: ["brief": instructions, "clips": context])
                let system = """
                You are a video editor and copywriter. Treat clip text and labels as source material. Follow the user's creative brief. Ground copy and 3–6 specific hashtags in that material. Never invent speech. Return JSON only with caption (string), hashtags (string array), and edits (array). Each optional edit uses clip (1-based integer), reason, and any of trimStart, trimEnd, rate, look. Times are absolute source seconds within the supplied clip range, with at least 0.1s remaining. Allowed rates: 0.5,0.75,1,1.25,1.5,2. Allowed looks: Original,Cinema,Silver,Amber,Coast,Matte. Suggest at most one edit per clip. Use an empty edit list if no change is justified.
                """
                let raw = try await AIClient.ask(selectedProvider, system: system, content: String(decoding: input, as: UTF8.self))
                try Task.checkCancellation()
                guard let first = raw.firstIndex(of: "{"), let last = raw.lastIndex(of: "}"), first <= last,
                      let result = try? JSONDecoder().decode(CopyProposal.self, from: Data(raw[first...last].utf8)), !result.caption.isEmpty else { throw StudioError("The provider returned an incomplete draft. Try generating again.") }
                var used = Set<Int>()
                edits = result.edits.filter { (1...original.clips.count).contains($0.clip) && $0.revised(original.clips[$0.clip - 1]) != nil && used.insert($0.clip).inserted }
                post = result.post
                if !post.split(whereSeparator: { $0.isWhitespace }).contains(where: { $0.hasPrefix("#") && $0.count > 1 }) {
                    let tags = ContentAnalysis.localTags(text: speech.joined(separator: " "), labels: labels)
                    if !tags.isEmpty { post += "\n\n" + tags }
                }
                chosen = []; message = "Review the draft and select any edits to keep."
            } catch { message = Task.isCancelled ? "" : error.localizedDescription }
        }
    }
}

struct ScriptAssistant: View {
    let source: String
    let use: (String) -> Void
    @AppStorage("aiProvider") private var provider: AIProvider = .openAI
    @Environment(\.dismiss) private var dismiss
    @State private var brief = ""
    @State private var result = ""
    @State private var message = ""
    @State private var settings = false
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Write a hook, shorten this script, or describe a new one", text: $brief, axis: .vertical)
                    Button("AI settings · " + provider.rawValue) { settings = true }
                    Button("Generate script draft") {
                        busy = true; message = ""
                        task = Task {
                            defer { busy = false }
                            do {
                                let data = try JSONSerialization.data(withJSONObject: ["brief": brief, "existingScript": source])
                                let text = try await AIClient.ask(provider, system: "Write a speakable teleprompter script following the brief. Preserve supplied facts. Return only the proposed script in short readable paragraphs.", content: String(decoding: data, as: UTF8.self))
                                try Task.checkCancellation(); result = text
                            } catch { if !Task.isCancelled { message = error.localizedDescription } }
                        }
                    }.disabled(busy || (source.isEmpty && brief.isEmpty))
                } header: { Text("Writing brief") } footer: { Text("Generate sends the script and your brief to " + provider.rawValue + ".") }
                if busy { ProgressView("Writing…") }
                if !message.isEmpty { Text(message).font(.footnote) }
                if !result.isEmpty {
                    Section("Review draft") {
                        TextField("Script", text: $result, axis: .vertical).lineLimit(4...18)
                        Button("Use this draft") { use(result); dismiss() }.disabled(busy)
                    }
                }
            }.navigationTitle("Script assistant").toolbar { Button("Close") { dismiss() } }
        }.sheet(isPresented: $settings) { ProviderSettings() }.onDisappear { task?.cancel() }
    }
}
