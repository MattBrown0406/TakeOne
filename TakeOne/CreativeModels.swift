import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum AIProvider: String, CaseIterable {
    case openAI = "OpenAI", anthropic = "Anthropic"
    var defaultModel: String { self == .openAI ? "gpt-4.1-mini" : "claude-sonnet-4-6" }
    var model: String {
        let value = UserDefaults.standard.string(forKey: "model." + rawValue) ?? ""
        return value.isEmpty ? defaultModel : value
    }
    var endpoint: URL {
        URL(string: self == .openAI ? "https://api.openai.com/v1/chat/completions" : "https://api.anthropic.com/v1/messages")!
    }
}

struct SuggestedEdit: Decodable, Identifiable {
    var clip: Int
    var reason: String
    var trimStart: Double?
    var trimEnd: Double?
    var rate: Double?
    var look: String?
    var id: Int { clip }
    func revised(_ original: Segment) -> Segment? {
        var result = original
        let a = trimStart ?? original.start, b = trimEnd ?? original.end
        guard a.isFinite, b.isFinite, a >= original.start, b <= original.end, b - a >= min(0.1, original.end - original.start) else { return nil }
        result.start = a; result.end = b
        if let rate { guard [0.5, 0.75, 1, 1.25, 1.5, 2].contains(rate) else { return nil }; result.rate = rate }
        if let look { guard let value = Look(rawValue: look) else { return nil }; result.grade.look = value }
        return result != original ? result : nil
    }
}
struct CopyProposal: Decodable {
    var caption: String
    var hashtags: [String]
    var edits: [SuggestedEdit]
    var post: String {
        var seen = Set<String>()
        let tags = hashtags.compactMap { raw -> String? in
            let tag = raw.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return tag.isEmpty || !seen.insert(tag.lowercased()).inserted ? nil : "#" + tag
        }.prefix(8)
        return [caption, tags.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

enum ProviderWire {
    static func translations(from reply: String, count: Int) throws -> [String] {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
            if let first = lines.first, ["```json", "```"].contains(first.trimmingCharacters(in: .whitespaces).lowercased()),
               lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                text = lines.dropFirst().dropLast().joined(separator: "\n")
            }
        }
        guard let values = try? JSONDecoder().decode([String].self, from: Data(text.utf8)),
              values.count == count, values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw StudioError("Translation was incomplete. Try again.")
        }
        return values
    }

    static func request(_ provider: AIProvider, model: String, key: String, system: String, content: String) throws -> URLRequest {
        var request = URLRequest(url: provider.endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let message = ["role": "user", "content": content]
        var body: [String: Any] = ["model": model]
        switch provider {
        case .openAI:
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            body["messages"] = [["role": "system", "content": system], message]
            body["max_completion_tokens"] = 3000
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = system; body["messages"] = [message]; body["max_tokens"] = 3000
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    static func text(_ provider: AIProvider, status: Int, data: Data) throws -> String {
        guard (200..<300).contains(status) else {
            switch status {
            case 401, 403: throw StudioError("Check the saved API key and its model permissions.")
            case 400, 404: throw StudioError("Check the model ID in AI settings. This provider rejected the request.")
            case 429: throw StudioError("The provider’s quota or rate limit was reached.")
            default: throw StudioError("The provider returned HTTP " + String(status) + ". Try again later.")
            }
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let output: String?
        if provider == .anthropic {
            guard json?["stop_reason"] as? String != "max_tokens" else { throw StudioError("The draft exceeded the response limit. Request a shorter draft.") }
            output = (json?["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        } else {
            let choice = (json?["choices"] as? [[String: Any]])?.first
            if let finish = choice?["finish_reason"] as? String, finish != "stop" { throw StudioError("The provider did not finish the draft. Try a shorter request.") }
            output = (choice?["message"] as? [String: Any])?["content"] as? String
        }
        guard let output = output?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else { throw StudioError("The provider returned no usable text.") }
        return output
    }
}

struct ScriptMatcher {
    struct Token { var value: String; var offset: Int }
    let tokens: [Token]
    private let expression = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
    private(set) var position = 0
    init(_ text: String) {
        let source = text as NSString
        tokens = expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            Token(value: source.substring(with: $0.range).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current), offset: $0.range.location)
        }
    }
    mutating func locate(_ heard: String) -> Int? {
        guard !tokens.isEmpty else { return nil }
        let words = heard.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).split { !$0.isLetter && !$0.isNumber }.suffix(5).map(String.init)
        guard !words.isEmpty else { return nil }
        var best: (index: Int, score: Int)?
        for i in tokens.indices where tokens[i].value == words.last {
            var count = 1
            while count < words.count && count <= i && tokens[i-count].value == words[words.count-1-count] { count += 1 }
            let distance = abs(i - position)
            guard count >= 3 || (count == 2 && distance <= 35) || distance <= 3 else { continue }
            let score = count * 1000 - min(999, distance)
            if score > (best?.score ?? Int.min) { best = (i, score) }
        }
        guard let best else { return nil }
        position = best.index; return tokens[position].offset
    }
}

enum RollRequest {
    static func openAIResult(_ data: Data) throws -> Data {
        struct Response: Decodable {
            struct Item: Decodable { let b64_json: Data }
            let data: [Item]
        }
        guard let bytes = try JSONDecoder().decode(Response.self, from: data).data.first?.b64_json,
              !bytes.isEmpty else { throw StudioError("OpenAI returned no image.") }
        return bytes
    }
    static func mediaResult(_ data: Data, kind: RollKind) throws -> URL {
        struct File: Decodable { let url: URL }
        struct Response: Decodable { let images: [File]?; let video: File? }
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard let remote = (kind == .video ? result.video : result.images?.first)?.url,
              remote.scheme == "https", remote.host != nil, remote.user == nil, remote.password == nil
        else { throw StudioError("The generator returned no downloadable media.") }
        return remote
    }
    static func openAIImage(prompt: String, shape: FrameShape, key: String) throws -> URLRequest {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        req.httpMethod = "POST"; req.timeoutInterval = 240
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let size = shape == .square ? "1024x1024" : (shape == .vertical ? "1024x1536" : "1536x1024")
        req.httpBody = try JSONEncoder().encode(["model": "gpt-image-1.5", "prompt": prompt, "size": size, "output_format": "jpeg"])
        return req
    }
    static func submit(kind: RollKind, prompt: String, shape: FrameShape, key: String) throws -> URLRequest {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.count <= 1500 else {
            throw StudioError("Enter a fal key and a shot description of up to 1,500 characters.")
        }
        let endpoint = kind == .image ? "fal-ai/flux/schnell" : "wan/v2.6/text-to-video"
        let url = URL(string: "https://queue.fal.run/" + endpoint)!
        var fields = ["prompt": prompt]
        if kind == .video {
            fields["aspect_ratio"] = shape.rawValue; fields["duration"] = "5"; fields["resolution"] = "1080p"
        } else {
            fields["image_size"] = shape == .vertical ? "portrait_16_9" : (shape == .horizontal ? "landscape_16_9" : "square_hd")
            fields["output_format"] = "jpeg"
        }
        return try queueRequest(url, method: "POST", key: key, body: JSONEncoder().encode(fields))
    }
    static func queueRequest(_ url: URL, method: String, key: String, body: Data?) throws -> URLRequest {
        guard url.scheme == "https", url.host == "queue.fal.run", url.port == nil, url.user == nil, url.password == nil else {
            throw StudioError("Unexpected generation service address.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        request.setValue("Key " + key, forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }
}

struct FalJob: Codable, Equatable {
    let status_url: URL
    let response_url: URL
    let cancel_url: URL
}

struct PendingRoll: Codable {
    let job: FalJob
    let kind: RollKind
    let prompt: String

    static func read(_ key: String, from defaults: UserDefaults = .standard) throws -> PendingRoll? {
        try defaults.data(forKey: key).map { try JSONDecoder().decode(Self.self, from: $0) }
    }

    func store(_ key: String, in defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: key)
    }

    static func clear(_ key: String, matching job: FalJob, in defaults: UserDefaults = .standard) {
        guard let saved = try? read(key, from: defaults), saved.job == job else { return }
        defaults.removeObject(forKey: key)
    }
}
