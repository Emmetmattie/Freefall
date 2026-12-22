import Foundation

public typealias JSON = [String: Any]

public struct Usage {
    public var input = 0, cached = 0, cacheWrite = 0, output = 0
    public init() {}
    public init(responses j: JSON?) {
        input = j?["input_tokens"] as? Int ?? 0
        output = j?["output_tokens"] as? Int ?? 0
        let d = j?["input_tokens_details"] as? JSON
        cached = d?["cached_tokens"] as? Int ?? 0
        cacheWrite = d?["cache_write_tokens"] as? Int ?? 0
    }
    public init(chat j: JSON?) {
        input = j?["prompt_tokens"] as? Int ?? 0
        output = j?["completion_tokens"] as? Int ?? 0
        cached = (j?["prompt_tokens_details"] as? JSON)?["cached_tokens"] as? Int ?? 0
    }
}

public struct Reply {
    public var output: [HItem]
    public var usage: Usage
    public var servedFast: Bool
    var uploadBytes: Int = 0
}

public struct APIError: LocalizedError {
    public let status: Int, message: String
    public let provider: String
    public init(status: Int, message: String, provider: String = "The provider") {
        self.status = status; self.message = message; self.provider = provider
    }
    /// Out of free quota or credit — the signal to rotate to the next provider.
    public var exhausted: Bool {
        if status == 429 { return true }
        let m = message.lowercased()
        return ["quota", "credits remaining", "billing", "insufficient", "exceeded your current"].contains { m.contains($0) }
    }
    public var badKey: Bool { status == 401 || status == 403 }
    public var errorDescription: String? {
        switch status {
        case 401, 403: return "\(provider) rejected the API key. Check it in Settings."
        case _ where exhausted: return "\(provider) is out of credit or quota for now."
        default: return message
        }
    }
}

/// Shared plumbing for both API shapes.
open class HTTPClient {
    let session: URLSession
    public var retryDelay: Double = 1
    public init(session: URLSession = .shared) { self.session = session }

    func post(_ url: URL, key: String, body: JSON, provider: String) async throws -> (URLSession.AsyncBytes, Int) {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.timeoutInterval = 180
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var b = body; b["stream"] = true
        let payload = try JSONSerialization.data(withJSONObject: b, options: [.withoutEscapingSlashes])
        r.httpBody = payload
        let (bytes, resp) = try await session.bytes(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw APIError(status: code, message: Self.message(data), provider: provider)
        }
        return (bytes, payload.count)
    }

    func retrying(_ provider: String, _ once: () async throws -> Reply) async throws -> Reply {
        var attempt = 0
        while true {
            do { return try await once() }
            catch let e as APIError where (e.status >= 500 || (e.status == 429 && e.message.lowercased().contains("rate"))) && attempt < 3 {
                attempt += 1
                try await Task.sleep(for: .seconds(retryDelay * pow(2, Double(attempt - 1))))
            }
        }
    }

    static func message(_ data: Data) -> String {
        let j = try? JSONSerialization.jsonObject(with: data) as? JSON
        return (j?["error"] as? JSON)?["message"] as? String
            ?? (j?["error"] as? String)
            ?? (j?["message"] as? String)
            ?? String(decoding: data.prefix(300), as: UTF8.self)
    }
}

/// OpenAI Responses API, with the hosted computer tool.
public final class OpenAIClient: HTTPClient {
    public func check(base: URL, key: String, model: String) async throws {
        var r = URLRequest(url: base.appendingPathComponent("models/\(model)"))
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw APIError(status: code, message: Self.message(data), provider: "OpenAI") }
    }

    public func respond(base: URL, key: String, provider: String, body: JSON, onText: @escaping (String) -> Void) async throws -> Reply {
        try await retrying(provider) { try await self.once(base, key, provider, body, onText) }
    }

    private func once(_ base: URL, _ key: String, _ provider: String, _ body: JSON, _ onText: @escaping (String) -> Void) async throws -> Reply {
        let (bytes, uploadBytes) = try await post(base.appendingPathComponent("responses"), key: key, body: body, provider: provider)
        var text = ""
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let ev = jsonObject(String(line.dropFirst(5).trimmingCharacters(in: .whitespaces))) else { continue }
            switch ev["type"] as? String {
            case "response.output_text.delta":
                text += ev["delta"] as? String ?? ""; onText(text)
            case "response.completed":
                let o = ev["response"] as? JSON ?? [:]
                return Reply(output: Self.parse(o["output"] as? [JSON] ?? []),
                             usage: Usage(responses: o["usage"] as? JSON),
                             servedFast: o["service_tier"] as? String == "priority", uploadBytes: uploadBytes)
            case "response.failed", "response.incomplete":
                let o = ev["response"] as? JSON
                let m = (o?["error"] as? JSON)?["message"] as? String ?? (o?["incomplete_details"] as? JSON)?["reason"] as? String
                throw APIError(status: 0, message: m ?? "The model stopped before finishing.", provider: provider)
            case "error":
                let m = ev["message"] as? String ?? (ev["error"] as? JSON)?["message"] as? String
                throw APIError(status: 0, message: m ?? "The provider returned an error.", provider: provider)
            default: break
            }
        }
        try Task.checkCancellation()
        throw APIError(status: 0, message: "The connection closed early.", provider: provider)
    }

    static func parse(_ output: [JSON]) -> [HItem] {
        output.map { item in
            switch item["type"] as? String {
            case "message":
                let text = (item["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String ?? $0["refusal"] as? String }.joined(separator: "\n")
                return .assistant(text)
            case "computer_call":
                var actions = item["actions"] as? [JSON] ?? []
                if actions.isEmpty, let a = item["action"] as? JSON { actions = [a] }
                return .computerCall(id: item["call_id"] as? String ?? "", itemID: item["id"] as? String ?? "", actions: actions, safety: item["pending_safety_checks"] as? [JSON] ?? [])
            case "function_call":
                return .functionCall(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: item["arguments"] as? String ?? "{}")
            default:
                return .raw(item)   // reasoning and anything else, replayed verbatim
            }
        }
    }
}

/// OpenAI-compatible Chat Completions (Gemini, Groq, OpenRouter, Ollama…).
/// No hosted computer tool, so the agent grounds clicks through a function tool.
public final class ChatClient: HTTPClient {
    public func check(base: URL, key: String) async throws {
        var r = URLRequest(url: base.appendingPathComponent("models"))
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw APIError(status: code, message: Self.message(data)) }
    }

    public func respond(base: URL, key: String, provider: String, body: JSON, onText: @escaping (String) -> Void) async throws -> Reply {
        try await retrying(provider) { try await self.once(base, key, provider, body, onText) }
    }

    private func once(_ base: URL, _ key: String, _ provider: String, _ body: JSON, _ onText: @escaping (String) -> Void) async throws -> Reply {
        var b = body
        b["stream_options"] = ["include_usage": true]
        let (bytes, uploadBytes) = try await post(base.appendingPathComponent("chat/completions"), key: key, body: b, provider: provider)
        var text = ""
        var calls: [Int: (id: String, name: String, args: String)] = [:]
        var usage: JSON?
        var finish: String?
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let payload = String(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            if payload == "[DONE]" { break }
            guard let ev = jsonObject(payload) else { continue }
            if let e = ev["error"] as? JSON { throw APIError(status: 0, message: e["message"] as? String ?? "error", provider: provider) }
            if let u = ev["usage"] as? JSON { usage = u }
            guard let choice = (ev["choices"] as? [JSON])?.first else { continue }
            if let f = choice["finish_reason"] as? String { finish = f }
            let delta = choice["delta"] as? JSON ?? [:]
            if let c = delta["content"] as? String, !c.isEmpty { text += c; onText(text) }
            for tc in delta["tool_calls"] as? [JSON] ?? [] {
                let i = tc["index"] as? Int ?? 0
                var cur = calls[i] ?? ("", "", "")
                if let id = tc["id"] as? String, !id.isEmpty { cur.id = id }
                if let fn = tc["function"] as? JSON {
                    if let n = fn["name"] as? String, !n.isEmpty { cur.name = n }
                    if let a = fn["arguments"] as? String { cur.args += a }
                }
                calls[i] = cur
            }
        }
        if finish == "length", calls.isEmpty, text.isEmpty {
            throw APIError(status: 0, message: "The model hit its output limit before acting.", provider: provider)
        }
        var out: [HItem] = []
        if !text.isEmpty { out.append(.assistant(text)) }
        for (_, c) in calls.sorted(by: { $0.key < $1.key }) {
            let id = c.id.isEmpty ? "call_\(out.count)" : c.id
            if c.name == "computer", let actions = jsonObject(c.args)?["actions"] as? [JSON] {
                out.append(.computerCall(id: id, actions: actions))
            } else {
                out.append(.functionCall(id: id, name: c.name, arguments: c.args.isEmpty ? "{}" : c.args))
            }
        }
        return Reply(output: out, usage: Usage(chat: usage), servedFast: false, uploadBytes: uploadBytes)
    }
}
