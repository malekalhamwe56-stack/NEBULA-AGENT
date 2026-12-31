// Added in this copy of Mobile Dive (Apache 2.0). See NOTICE.
import Foundation

/// The Claude models a call can use, by their names in Anthropic's API.
enum ClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case sonnet = "claude-sonnet-5-6", opus = "claude-opus-5-6", haiku = "claude-haiku-5-5"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .sonnet: "Claude Sonnet 5.6"
        case .opus: "Claude Opus 5.6"
        case .haiku: "Claude Haiku 5.5"
        }
    }
    private static let slot = "claude.model"
    static var chosen: Self {
        get { UserDefaults.standard.string(forKey: slot).flatMap(Self.init) ?? .sonnet }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: slot) }
    }
    /// Sonnet and Opus always think and refuse a request that turns it off, so
    /// they get the lowest effort. Haiku can go without.
    var pace: [String: Any] {
        self == .haiku ? ["thinking": ["type": "disabled"]] : ["output_config": ["effort": "low"]]
    }
}

/// What goes to Anthropic's Messages API and what comes back.
enum ClaudeWire {
    static let host = "https://api.anthropic.com/v1/"
    static func request(_ path: String, key: String, body: [String: Any]? = nil) throws -> URLRequest {
        var request = URLRequest(url: URL(string: host + path)!, timeoutInterval: body == nil ? 10 : 60)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// `messages` is the call as `RouterCall` keeps it: what was said, the steps
    /// and how they went, then one picture. All of it becomes one message.
    /// Earlier answers aren't sent back as answers, because their pictures are
    /// gone, and Claude's thinking only counts with everything before it intact.
    static func body(model: ClaudeModel, manual: String, tools: [[String: Any]], messages: [[String: Any]]) -> [String: Any] {
        var content = [[String: Any]](), lines = [String](), now = ""
        for message in messages {
            let role = message["role"] as? String
            if let parts = message["content"] as? [[String: Any]] {
                for part in parts {
                    if let text = part["text"] as? String { now = text }
                    guard let link = (part["image_url"] as? [String: Any])?["url"] as? String, let comma = link.firstIndex(of: ",") else { continue }
                    content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": String(link[link.index(after: comma)...])]])
                }
                continue
            }
            let text = message["content"] as? String ?? ""
            switch role {
            case "tool": lines.append("  Result: " + text)
            case "assistant":
                if !text.isEmpty { lines.append("You said: " + text) }
                for call in message["tool_calls"] as? [[String: Any]] ?? [] {
                    let step = call["function"] as? [String: Any]
                    lines.append("Your step: \(step?["name"] as? String ?? "") \(step?["arguments"] as? String ?? "")")
                }
            default: lines.append(text)
            }
        }
        // Text after the picture, the newest request last but one.
        content.append(["type": "text", "text": (now.isEmpty ? "" : now.trimmingCharacters(in: CharacterSet(charactersIn: ": ")) + ". It is the picture above.\n\n")
            + "The call so far, oldest first:\n" + lines.joined(separator: "\n") + "\n\nGo on with the owner's newest request from this screen. Don't repeat steps that worked."])
        var body: [String: Any] = [
            "model": model.rawValue, "max_tokens": 4096, "stream": true,
            // The same in every step of a call, so it is read from the cache.
            "system": [["type": "text", "text": manual + "\nThe owner's words come from speech recognition and can have mistakes in them. Speak to the owner in the language they speak.", "cache_control": ["type": "ephemeral"]] as [String: Any]],
            "tools": tools.map { ["name": $0["name"] ?? "", "description": $0["description"] ?? "", "input_schema": $0["parameters"] ?? ["type": "object"]] as [String: Any] },
            "messages": [["role": "user", "content": content] as [String: Any]],
        ]
        body.merge(model.pace) { $1 }
        return body
    }

    enum Part: Equatable {
        case text(String)
        case step(index: Int, id: String, name: String, arguments: String)
    }
    /// An answer that isn't one, as an HTTP status.
    struct Trouble: Error, Equatable { let status: Int }

    /// Reads the stream line by line. Words come as they arrive. Steps are held
    /// until the message ends with `tool_use`: one that was cut off or declined
    /// half way must not move a finger.
    struct Reader {
        private var open = [Int: (id: String, name: String, json: String)]()
        private var steps = [(id: String, name: String, json: String)]()
        private(set) var finished = false

        mutating func read(_ line: String) throws -> [Part] {
            guard line.hasPrefix("data:"), let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { return [] }
            let index = event["index"] as? Int ?? 0
            switch event["type"] as? String {
            case "content_block_start":
                guard let block = event["content_block"] as? [String: Any], block["type"] as? String == "tool_use" else { return [] }
                open[index] = (block["id"] as? String ?? "step\(index)", block["name"] as? String ?? "", "")
            case "content_block_delta":
                let delta = event["delta"] as? [String: Any]
                switch delta?["type"] as? String {
                case "text_delta": return [.text(delta?["text"] as? String ?? "")]
                case "input_json_delta": open[index]?.json += delta?["partial_json"] as? String ?? ""
                default: break
                }
            case "content_block_stop":
                if let step = open.removeValue(forKey: index) { steps.append(step) }
            case "message_delta":
                guard let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String else { return [] }
                finished = true
                switch reason {
                case "tool_use": return steps.enumerated().map { .step(index: $0.offset, id: $0.element.id, name: $0.element.name, arguments: $0.element.json.isEmpty ? "{}" : $0.element.json) }
                case "end_turn", "stop_sequence", "pause_turn": return []
                case "refusal": return [.text("Claude won’t help with that.")]
                default: throw Trouble(status: 500)
                }
            case "error":
                let kind = (event["error"] as? [String: Any])?["type"] as? String ?? ""
                throw Trouble(status: Self.status(kind))
            default: break
            }
            return []
        }
        private static func status(_ kind: String) -> Int {
            ["invalid_request_error": 400, "authentication_error": 401, "billing_error": 402, "permission_error": 403, "not_found_error": 404,
             "request_too_large": 413, "rate_limit_error": 429, "timeout_error": 504, "overloaded_error": 529][kind] ?? 500
        }
    }
    /// Used-up credit can also come as a plain bad request.
    static func status(_ status: Int, reply: Data) -> Int {
        guard status == 400 else { return status }
        let words = String(decoding: reply, as: UTF8.self).lowercased()
        return words.contains("billing_error") || words.contains("credit balance") ? 402 : 400
    }
}
