import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct CloudChecks {
    static func fail(_ text: String) -> StudioError { StudioError("Cloud regression: " + text) }
    static func require(_ ok: Bool, _ reason: String) throws { if !ok { throw fail(reason) } }

    static func main() async throws {
        guard let key = ProcessInfo.processInfo.environment["TAKEONE_LOCAL_ANON_KEY"] else { throw fail("Missing local anon key") }
        // This exercises real Auth, PostgREST, TUS and private Storage using only disposable local accounts.
        let base = URL(string: "http://127.0.0.1:54321")!
        func client() -> ProjectCloudAPI { ProjectCloudAPI(base: base, key: key) { _ in } }
        let owner = client(), other = client()
        let password = UUID().uuidString + "aA1!"
        let email = "takeone-\(UUID().uuidString)@example.test"
        guard let account = try await owner.authenticate(email: email, password: password, create: true),
              let stranger = try await other.authenticate(email: "takeone-\(UUID().uuidString)@example.test", password: password, create: true) else {
            throw fail("Local email confirmations should be disabled")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.mov"), output = folder.appendingPathComponent("result.mov")
        let bytes = Data(repeating: 83, count: 6 * 1024 * 1024 + 19)
        try bytes.write(to: file)
        let digest = "32da83eb8a23002e1c72e1d1d39114103e2c9e9d51d92a02f9bc79dccf49e53b"
        try await owner.upload(file, digest: digest)
        try await owner.upload(file, digest: digest)
        var segment = Segment(file: file.lastPathComponent, sourceDuration: 4, end: 4)
        segment.polishedAudio = PolishedAudio(file: "clean.m4a", origin: 0, speech: [SpeechSpan(start: 1, end: 3)], originalLevel: 0.09, processedLevel: 0.12)
        segment.subtitles = [Subtitle(start: 1, end: 2, text: "Hi", words: [TimedWord(text: "Hi", start: 1, end: 2)], translation: "Hola")]
        segment.cutaways = [Cutaway(file: "overlay.mov", kind: .video, start: 1, end: 3)]
        var kit = BrandKit(); kit.endCard = "Final frame"
        var cut = Cut(name: "Round trip", clips: [segment], shape: .horizontal, definition: .uhd)
        cut.brand = kit
        let sources = [segment.file:digest, "overlay.mov":digest, "clean.m4a":digest]
        let draftID = UUID()
        let draft = CloudManifest(cut: cut, sources: sources, renders: [:])
        try await owner.publish(draft, id: draftID)
        try await owner.publish(draft, id: draftID)
        var revision = cut
        revision.name = "Later edit"
        var rejectedConflict = false
        do { try await owner.publish(CloudManifest(cut: revision, sources: sources, renders: [:]), id: draftID) }
        catch { rejectedConflict = true }
        try require(rejectedConflict, "A conflicting retry reported a successful backup")
        try await owner.publish(CloudManifest(cut: cut, sources: sources, renders: [FrameShape.horizontal.rawValue:digest]))
        let again = client()
        _ = try await again.authenticate(email: email, password: password, create: false)
        let rows = try await again.versions()
        try require(rows.map(\.stage) == ["finished", "draft"], "Missing or unordered versions")
        let result = try await again.manifest(rows[0])
        try require(result.cut == cut && result.sources == sources && result.renders.count == 1, "Editable manifest lost data")
        try await again.download(digest, to: output)
        try require(try Data(contentsOf: output) == bytes, "Multi-chunk upload changed data")
        try require(try await other.versions().isEmpty, "Other account can list private projects")

        var req = URLRequest(url: base.appendingPathComponent("storage/v1/object/authenticated/takeone-media/" + account.user.id.uuidString.lowercased() + "/" + digest))
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue("Bearer " + stranger.access_token, forHTTPHeaderField: "Authorization")
        let (_, denied) = try await URLSession.shared.data(for: req)
        try require([400, 403, 404].contains((denied as? HTTPURLResponse)?.statusCode ?? 0), "Other account can download media")
        let expired = CloudSession(user: account.user, access_token: account.access_token, refresh_token: account.refresh_token, expires_at: 0)
        var refreshCount = 0
        let refreshing = ProjectCloudAPI(base: base, key: key, session: expired) { _ in refreshCount += 1 }
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 { group.addTask { try await refreshing.versions().count } }
            for try await count in group { try require(count == 2, "Token refresh failed") }
        }
        try require(refreshCount == 1, "Concurrent reads rotated the same refresh token more than once")
        for _ in 0..<30 { try await again.publish(draft) }
        let firstPage = try await again.versions()
        try require(firstPage.count == 30, "Unexpected page size")
        try await refreshing.publish(draft)
        let remainder = try await again.versions(after: firstPage.last)
        try require(remainder.map(\.id) == rows.map(\.id), "A concurrent backup shifted the page boundary")
        let end = try await again.versions(after: remainder.last)
        try require(end.isEmpty, "Pagination repeated the last version")
        print("Cloud checks passed for account sign-in, token refresh, private access, versioning, deduplication, and multi-chunk media round trips.")
    }
}
