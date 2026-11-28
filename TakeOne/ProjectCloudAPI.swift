import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CloudSession: Codable {
    struct User: Codable { let id: UUID; let email: String? }
    let user: User
    let access_token: String
    let refresh_token: String
    let expires_at: Double
}

struct CloudManifest: Codable, Equatable {
    let cut: Cut
    let sources: [String: String]
    let renders: [String: String]

    func validate(finished: Bool) throws {
        let identifiers = Array(sources.values) + Array(renders.values)
        guard Set(sources.keys) == cut.mediaFiles, !cut.clips.isEmpty,
              Set(cut.clips.map(\.id)).count == cut.clips.count,
              !finished || !renders.isEmpty,
              renders.keys.allSatisfy({ FrameShape(rawValue: $0) != nil }),
              identifiers.allSatisfy({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }),
              cut.mediaFiles.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") }),
              (cut.brand?.logo?.count ?? 0) <= 524288,
              (cut.brand?.placements ?? [:]).values.allSatisfy({ (0...1).contains($0.baseline) }),
              (0...1).contains(cut.musicVolume), cut.clips.allSatisfy(Self.valid), cut.takeSource.map(Self.valid) ?? true,
              cut.duration.isFinite, cut.duration > 0, cut.duration < Double(Int32.max) else {
            throw StudioError("This cloud version contains an invalid edit or media reference.")
        }
    }
    private static func valid(_ clip: Segment) -> Bool {
        if let audio = clip.polishedAudio {
            guard abs(audio.origin) < Double(Int32.max), audio.originalLevel.isFinite, audio.originalLevel >= 0,
                  audio.processedLevel.isFinite, audio.processedLevel >= 0,
                  audio.speech.allSatisfy({ $0.start.isFinite && $0.end > $0.start && abs($0.end) < Double(Int32.max) }) else { return false }
        }
        let framing = Array((clip.formats ?? [:]).values) + [clip.framing ?? Framing()]
        let style = clip.subtitleStyle ?? SubtitleStyle()
        let overlays = (clip.cutaways ?? []).sorted { $0.start < $1.start }
        guard overlays.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.end <= clip.sourceDuration }),
              (clip.brandOverrides?.heights ?? [:]).values.allSatisfy({ (0...1).contains($0) }),
              zip(overlays, overlays.dropFirst()).allSatisfy({ $0.end <= $1.start }),
              (clip.moments ?? []).allSatisfy({ $0 >= 0 && $0 < Double(Int32.max) }) else { return false }
        return (0.5...2).contains(clip.rate) && clip.start >= 0 && clip.end > clip.start
            && clip.end <= clip.sourceDuration && clip.sourceDuration < Double(Int32.max)
            && (0...1).contains(clip.volume) && (0...1).contains(clip.grade.blur) && (-2...2).contains(clip.grade.exposure)
            && framing.allSatisfy { (1...3).contains($0.zoom) && (-1...1).contains($0.horizontal) && (-1...1).contains($0.vertical) }
            && (0.5...2).contains(style.scale) && (0...1).contains(style.baseline)
            && (clip.subtitles ?? []).allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.end < Double(Int32.max) }
    }

}

struct CloudVersion: Codable, Identifiable {
    let id: UUID
    let name: String
    let stage: String
    let created_at: String
}

final class FixedHost: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

actor ProjectCloudAPI {
    let base: URL
    let key: String
    private var session: CloudSession?
    private let persist: (CloudSession) throws -> Void
    private var refreshTask: Task<CloudSession, Error>?
    private let network: URLSession
    init(base: URL, key: String, session: CloudSession? = nil, persist: @escaping (CloudSession) throws -> Void) {
        self.base = base; self.key = key; self.session = session; self.persist = persist
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 90
        network = URLSession(configuration: config, delegate: FixedHost(), delegateQueue: nil)
    }

    static func endpoint(_ raw: String, key: String) throws -> URL {
        guard let url = URL(string: raw), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path) else {
            throw StudioError("Enter the HTTPS project URL from Supabase.")
        }
        var publicKey = key.hasPrefix("sb_publishable_") && key.count > 20
        let parts = key.split(separator: ".")
        if parts.count == 3 {
            var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            if let data = Data(base64Encoded: payload), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                publicKey = claims["role"] as? String == "anon"
            }
        }
        guard publicKey else { throw StudioError("Use the Supabase publishable key or legacy anon key.") }
        return url
    }

    private func request(_ path: String, _ method: String, query: [URLQueryItem] = []) -> URLRequest {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            parts.queryItems = query
            // PostgREST decodes a literal plus as a space in timestamp offsets.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var req = URLRequest(url: parts.url!)
        req.httpMethod = method
        req.setValue(key, forHTTPHeaderField: "apikey")
        return req
    }

    private func validated(_ response: URLResponse, data: Data = Data()) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw StudioError("Supabase returned an unreadable response.") }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = ["message", "msg", "error_description", "error"].compactMap { body?[$0] as? String }.first
            throw StudioError(message ?? "Supabase request failed (HTTP \(http.statusCode)).")
        }
        return http
    }

    func authenticate(email: String, password: String, create: Bool) async throws -> CloudSession? {
        let req = create ? request("auth/v1/signup", "POST") :
            request("auth/v1/token", "POST", query: [.init(name: "grant_type", value: "password")])
        return try await authenticate(req, fields: ["email": email, "password": password], allowConfirmation: create)
    }

    private func authenticate(_ input: URLRequest, fields: [String: String], allowConfirmation: Bool) async throws -> CloudSession? {
        var req = input
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(fields)
        let (data, response) = try await network.data(for: req)
        _ = try validated(response, data: data)
        if allowConfirmation, let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           body["id"] != nil, body["access_token"] == nil { return nil }
        let fresh = try JSONDecoder().decode(CloudSession.self, from: data)
        try persist(fresh); session = fresh
        return fresh
    }

    private func refreshedSession(_ current: CloudSession) async throws -> CloudSession {
        if let refreshTask { return try await refreshTask.value }
        let task = Task {
            defer { refreshTask = nil }
            let req = request("auth/v1/token", "POST", query: [.init(name: "grant_type", value: "refresh_token")])
            guard let next = try await authenticate(req, fields: ["refresh_token": current.refresh_token], allowConfirmation: false)
            else { throw StudioError("Sign in to Supabase again.") }
            return next
        }
        refreshTask = task
        return try await task.value
    }

    private func authorized(_ req: URLRequest) async throws -> URLRequest {
        guard var current = session else { throw StudioError("Sign in to use cloud storage.") }
        if current.expires_at < Date().timeIntervalSince1970 + 90 {
            current = try await refreshedSession(current)
        }
        var result = req
        result.setValue("Bearer " + current.access_token, forHTTPHeaderField: "Authorization")
        return result
    }

    func versions(after cursor: CloudVersion? = nil) async throws -> [CloudVersion] {
        var filters = ["select":"id,name,stage,created_at", "order":"created_at.desc,id.desc", "limit":"30"]
        if let cursor {
            filters["or"] = "(created_at.lt.\(cursor.created_at),and(created_at.eq.\(cursor.created_at),id.lt.\(cursor.id.uuidString)))"
        }
        let req = request("rest/v1/takeone_versions", "GET", query: filters.map { .init(name: $0.key, value: $0.value) })
        let (data, response) = try await network.data(for: authorized(req))
        _ = try validated(response, data: data)
        return try JSONDecoder().decode([CloudVersion].self, from: data)
    }

    func manifest(_ version: CloudVersion) async throws -> CloudManifest {
        try await storedManifest(id: version.id, finished: version.stage == "finished")
    }

    private func storedManifest(id: UUID, finished: Bool) async throws -> CloudManifest {
        struct Row: Decodable { let manifest: CloudManifest }
        let req = request("rest/v1/takeone_versions", "GET", query: [.init(name: "id", value: "eq." + id.uuidString),
                                                                       .init(name: "select", value: "manifest")])
        let (data, response) = try await network.data(for: authorized(req))
        _ = try validated(response, data: data)
        guard let manifest = try JSONDecoder().decode([Row].self, from: data).first?.manifest else { throw StudioError("This version is unavailable.") }
        try manifest.validate(finished: finished)
        return manifest
    }

    func publish(_ manifest: CloudManifest, id: UUID = UUID()) async throws {
        struct Row: Encodable { let id: UUID; let project_id: UUID; let name: String; let stage: String; let manifest: CloudManifest }
        let finished = !manifest.renders.isEmpty
        try manifest.validate(finished: finished)
        var req = request("rest/v1/takeone_versions", "POST", query: [.init(name: "select", value: "id")])
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("resolution=ignore-duplicates,return=representation", forHTTPHeaderField: "Prefer")
        req.httpBody = try JSONEncoder().encode(Row(id: id, project_id: manifest.cut.id, name: manifest.cut.name,
                                                   stage: finished ? "finished" : "draft", manifest: manifest))
        let (data, response) = try await network.data(for: authorized(req))
        _ = try validated(response, data: data)
        struct Inserted: Decodable { let id: UUID }
        let inserted = try JSONDecoder().decode([Inserted].self, from: data)
        if inserted.isEmpty {
            // A lost response can make an identical retry hit the immutable version ID.
            let existing = try await storedManifest(id: id, finished: finished)
            guard existing == manifest else { throw StudioError("A different backup already uses this version. Reopen cloud storage to save a new version.") }
        }
    }

    private func objectName(_ digest: String) throws -> String {
        guard let session else { throw StudioError("Sign in to access project media.") }
        return session.user.id.uuidString.lowercased() + "/" + digest
    }

    private func objectExists(_ name: String) async throws -> Bool {
        let req = request("storage/v1/object/info/authenticated/takeone-media/" + name, "GET")
        let (data, response) = try await network.data(for: authorized(req))
        // Storage versions can report a missing object as HTTP 400 with statusCode 404.
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 404 { return false }
        if code == 400, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           String(describing: body["statusCode"] ?? "") == "404" { return false }
        _ = try validated(response, data: data)
        return true
    }

    func upload(_ file: URL, digest: String) async throws {
        let name = try objectName(digest)
        if try await objectExists(name) { return }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length > 0 else { throw StudioError("An empty media file cannot be backed up.") }
        var create = request("storage/v1/upload/resumable", "POST")
        create.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
        create.setValue(String(length), forHTTPHeaderField: "Upload-Length")
        let metadata = ["bucketName":"takeone-media", "objectName":name, "contentType":"application/octet-stream"]
        create.setValue(metadata.map { $0.key + " " + Data($0.value.utf8).base64EncodedString() }.joined(separator: ","), forHTTPHeaderField: "Upload-Metadata")
        let (data, response) = try await network.data(for: authorized(create))
        let http = try validated(response, data: data)
        guard let location = http.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: create.url)?.absoluteURL,
              target.scheme == base.scheme, target.host == base.host, target.port == base.port else {
            throw StudioError("Supabase returned an unexpected upload address.")
        }
        var offset: UInt64 = 0
        while offset < length {
            try Task.checkCancellation()
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.read(upToCount: 6 * 1024 * 1024), !chunk.isEmpty else { throw StudioError("The media changed during upload.") }
            var patch = URLRequest(url: target)
            patch.httpMethod = "PATCH"
            patch.setValue(key, forHTTPHeaderField: "apikey")
            patch.setValue("application/offset+octet-stream", forHTTPHeaderField: "Content-Type")
            patch.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
            patch.setValue(String(offset), forHTTPHeaderField: "Upload-Offset")
            let (body, reply) = try await network.upload(for: authorized(patch), from: chunk)
            do {
                let ack = try validated(reply, data: body)
                guard let next = ack.value(forHTTPHeaderField: "Upload-Offset").flatMap(UInt64.init),
                      next == offset + UInt64(chunk.count) else { throw StudioError("Supabase did not acknowledge the media chunk.") }
                offset = next
            } catch {
                if try await objectExists(name) { return } // Another device finished the same object.
                throw error
            }
        }
    }

    func download(_ digest: String, to destination: URL) async throws {
        let req = request("storage/v1/object/authenticated/takeone-media/" + (try objectName(digest)), "GET")
        let (temporary, response) = try await network.download(for: authorized(req))
        defer { try? FileManager.default.removeItem(at: temporary) }
        _ = try validated(response)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}
