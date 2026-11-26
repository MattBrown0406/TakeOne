import CommonCrypto
import SwiftUI

private struct CloudAccount: Codable {
    let base: URL
    let key: String
    let session: CloudSession
}

private func mediaDigest(_ url: URL) async throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var sha = CC_SHA256_CTX()
    CC_SHA256_Init(&sha)
    while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        try Task.checkCancellation()
        _ = chunk.withUnsafeBytes { CC_SHA256_Update(&sha, $0.baseAddress, CC_LONG(chunk.count)) }
    }
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&digest, &sha)
    return digest.map { String(format: "%02x", $0) }.joined()
}

@MainActor
final class CloudLibrary: ObservableObject {
    @Published private(set) var email: String?
    @Published var message: String?
    @Published private(set) var busy = false
    @Published private(set) var step = ""
    @Published private(set) var versions: [CloudVersion] = []
    @Published private(set) var hasMore = false
    private var api: ProjectCloudAPI?
    init() {
        do {
            if let saved = try DeviceSecret.read("account", service: "TakeOne.Cloud") {
                let account = try JSONDecoder().decode(CloudAccount.self, from: Data(saved.utf8))
                api = Self.connection(base: account.base, key: account.key, session: account.session)
                email = account.session.user.email ?? "Signed in"
            }
        } catch { message = error.localizedDescription }
    }

    private static func connection(base: URL, key: String, session: CloudSession? = nil) -> ProjectCloudAPI {
        ProjectCloudAPI(base: base, key: key, session: session) { fresh in
            let account = CloudAccount(base: base, key: key, session: fresh)
            let data = try JSONEncoder().encode(account)
            try DeviceSecret.save(String(decoding: data, as: UTF8.self), for: "account", service: "TakeOne.Cloud")
        }
    }

    func run(_ label: String, action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; step = label; message = nil
        defer { busy = false; step = "" }
        do { try await action() } catch { message = error.localizedDescription }
    }

    func connect(host: String, key: String, email: String, password: String, create: Bool) async throws {
        let base = try ProjectCloudAPI.endpoint(host.trimmingCharacters(in: .whitespacesAndNewlines), key: key)
        let api = Self.connection(base: base, key: key)
        UserDefaults.standard.set(base.absoluteString, forKey: "cloudProjectURL")
        UserDefaults.standard.set(key, forKey: "cloudPublishableKey")
        guard let session = try await api.authenticate(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password, create: create) else {
            message = "Confirm your email, then sign in."; return
        }
        self.api = api; self.email = session.user.email ?? email
        try await list()
    }

    func disconnect() throws {
        try DeviceSecret.remove("account", service: "TakeOne.Cloud")
        api = nil; email = nil; versions = []; hasMore = false; message = nil
    }

    private func connection() throws -> ProjectCloudAPI {
        guard let api else { throw StudioError("Sign in to use cloud storage.") }
        return api
    }

    func list(more: Bool = false) async throws {
        let page = try await connection().versions(offset: more ? versions.count : 0)
        if more {
            let seen = Set(versions.map(\.id))
            versions += page.filter { !seen.contains($0.id) }
        } else { versions = page }
        hasMore = page.count == 30
    }

    func backup(_ cut: Cut, renders: [FrameShape: URL], version: UUID) async throws {
        let api = try connection()
        var sources: [String: String] = [:], outputs: [String: String] = [:]
        let total = cut.mediaFiles.count + renders.count
        for file in cut.mediaFiles.sorted() {
            step = "Uploading file \(sources.count + 1) of \(total)…"
            let source = Vault.url(file), hash = try await mediaDigest(source)
            try await api.upload(source, digest: hash)
            sources[file] = hash
        }
        for (shape, url) in renders {
            step = "Uploading file \(sources.count + outputs.count + 1) of \(total)…"
            let hash = try await mediaDigest(url)
            try await api.upload(url, digest: hash)
            outputs[shape.rawValue] = hash
        }
        try await api.publish(CloudManifest(cut: cut, sources: sources, renders: outputs), id: version)
        message = renders.isEmpty ? "Draft saved to the cloud." : "Finished project saved to the cloud."
    }

    func restore(_ version: CloudVersion, library: Library) async throws {
        let api = try connection(), manifest = try await api.manifest(version)
        var cut = manifest.cut
        var newFiles: [URL] = [], names: [String: String] = [:]
        defer { for url in newFiles { try? FileManager.default.removeItem(at: url) } }
        for (name, hash) in manifest.sources {
            step = "Restoring file \(newFiles.count + 1) of \(manifest.sources.count)…"
            let ext = (name as NSString).pathExtension
            let safe = !ext.isEmpty && ext.count <= 10 && ext.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
            let url = try Vault.newURL(ext: safe ? ext : "mov")
            newFiles.append(url)
            try await api.download(hash, to: url)
            guard try await mediaDigest(url) == hash else { throw StudioError("The downloaded media did not pass its integrity check.") }
            names[name] = url.lastPathComponent
        }
        for i in cut.clips.indices { cut.clips[i].file = names[cut.clips[i].file]! }
        cut.music = cut.music.flatMap { names[$0] }
        cut.id = UUID()
        guard library.save(cut) else { throw StudioError(library.error ?? "The restored project could not be saved.") }
        newFiles.removeAll()
        message = "Restored an editable copy to Cuts."
    }

    func exportedFiles(_ version: CloudVersion, to directory: URL) async throws -> ([URL], String) {
        let api = try connection(), manifest = try await api.manifest(version)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var urls: [URL] = []
        for shape in FrameShape.allCases {
            guard let hash = manifest.renders[shape.rawValue] else { continue }
            step = "Downloading \(shape.rawValue) video…"
            let file = directory.appendingPathComponent(manifest.cut.exportFileName(for: shape))
            try await api.download(hash, to: file)
            guard try await mediaDigest(file) == hash else { throw StudioError("The exported video did not pass its integrity check.") }
            urls.append(file)
        }
        return (urls, manifest.cut.postCopy ?? "")
    }
}

private final class CloudShare: Identifiable {
    let id = UUID()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var files: [URL] = []
    var caption = ""
    deinit { try? FileManager.default.removeItem(at: folder) }
}

struct CloudProjectsView: View {
    var cut: Cut? = nil
    var renders: [FrameShape: URL] = [:]
    @EnvironmentObject private var cloud: CloudLibrary
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var host = UserDefaults.standard.string(forKey: "cloudProjectURL") ?? "https://rslnwzfzokayojnzilkj.supabase.co"
    @State private var key = UserDefaults.standard.string(forKey: "cloudPublishableKey")
        ?? (Bundle.main.object(forInfoDictionaryKey: "TakeOneSupabasePublishableKey") as? String) ?? ""
    @State private var email = ""
    @State private var password = ""
    @State private var share: CloudShare?
    @State private var didSave = false
    @State private var versionID = UUID()
    @State private var setup = false

    var body: some View {
        NavigationStack {
            Form {
                if let signedIn = cloud.email {
                    if let cut {
                        Section {
                            Button(renders.isEmpty ? "Save current draft" : "Save finished project") {
                                Task { await cloud.run("Saving project…") {
                                    try await cloud.backup(cut, renders: renders, version: versionID)
                                    didSave = true
                                } }
                            }.disabled(didSave)
                        } header: { Text(cut.name) } footer: { Text(renders.isEmpty ? "Saves an editable version with its clips and soundtrack." : "Includes your editable project and the selected rendered videos.") }
                    } else {
                        Section {
                            ForEach(cloud.versions) { version in
                                Menu {
                                    Button("Restore editable copy") { Task { await cloud.run("Restoring project…") { try await cloud.restore(version, library: library) } } }
                                    if version.stage == "finished" {
                                        Button("Download and share MP4") {
                                            Task { await cloud.run("Downloading video…") {
                                                let item = CloudShare()
                                                (item.files, item.caption) = try await cloud.exportedFiles(version, to: item.folder)
                                                share = item
                                            } }
                                        }
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(version.name).font(.headline)
                                        Text(version.stage.capitalized + " · " + Self.dateLabel(version.created_at)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            if cloud.versions.isEmpty && !cloud.busy { Text("No cloud versions yet. Save a draft from Cuts or a finished project from Export.").foregroundStyle(.secondary) }
                            if cloud.hasMore { Button("Load older versions") { load(more: true) } }
                        } header: { Text("Saved versions") }
                        Button("Refresh") { load() }
                    }
                    Section { Button("Disconnect this iPhone") { do { try cloud.disconnect() } catch { cloud.message = error.localizedDescription } } } footer: { Text(signedIn) }
                } else {
                    Section("Supabase project") {
                        TextField("Project URL", text: $host).keyboardType(.URL)
                        TextField("Publishable key", text: $key)
                    }.textInputAutocapitalization(.never).autocorrectionDisabled()
                    Section("Account") {
                        TextField("Email", text: $email).keyboardType(.emailAddress).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(setup ? .newPassword : .password)
                        Toggle("Create a new account", isOn: $setup)
                        Button(setup ? "Create account" : "Sign in") {
                            Task { await cloud.run("Connecting…") {
                                try await cloud.connect(host: host, key: key.trimmingCharacters(in: .whitespacesAndNewlines), email: email, password: password, create: setup)
                                password = ""; setup = false
                            } }
                        }.disabled(host.isEmpty || key.isEmpty || email.isEmpty || password.isEmpty)
                    }
                }
                if cloud.busy { ProgressView(cloud.step) }
                if let message = cloud.message { Text(message).accessibilityLabel(message) }
            }.disabled(cloud.busy)
            .navigationTitle("Cloud projects").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(cloud.busy) }
        }.interactiveDismissDisabled(cloud.busy)
        .task {
            if cloud.email != nil && cut == nil { await cloud.run("Loading projects…") { try await cloud.list() } }
            else if !cloud.busy { cloud.message = nil }
        }
        .sheet(item: $share) { ShareActivity(urls: $0.files, copy: $0.caption) }
    }

    private func load(more: Bool = false) { Task { await cloud.run("Loading projects…") { try await cloud.list(more: more) } } }
    private static func dateLabel(_ date: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (parser.date(from: date) ?? ISO8601DateFormatter().date(from: date))?.formatted(date: .abbreviated, time: .shortened) ?? date
    }
}
