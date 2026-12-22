import Foundation

/// One entry in a conversation, kept in a provider-neutral form so the same
/// history can be sent to OpenAI's Responses API or to a Chat Completions
/// provider (Gemini, Groq, …) — which is what lets the agent fall back from one
/// to another mid-task.
public struct HItem {
    public enum Kind { case user, assistant, call, result, raw }
    public var kind: Kind
    public var text = ""
    public var image: String?            // a data: URL
    public var id = ""
    public var name = ""
    public var arguments = ""            // JSON string, for function calls
    public var actions: [JSON]?          // set for a computer call
    public var safety: [JSON] = []       // pending safety checks (Responses only)
    public var acked: [JSON] = []        // acknowledged safety checks
    public var itemID = ""               // a computer call's own id ("cu_…"), separate from its call id
    public var raw: JSON?                // opaque item (e.g. reasoning) replayed verbatim to Responses

    public static func user(_ text: String, image: String? = nil) -> HItem { HItem(kind: .user, text: text, image: image) }
    public static func assistant(_ text: String) -> HItem { HItem(kind: .assistant, text: text) }
    public static func computerCall(id: String, itemID: String = "", actions: [JSON], safety: [JSON] = []) -> HItem {
        HItem(kind: .call, id: id, name: "computer", arguments: "", actions: actions, safety: safety, itemID: itemID)
    }
    public static func functionCall(id: String, name: String, arguments: String) -> HItem {
        HItem(kind: .call, id: id, name: name, arguments: arguments)
    }
    public static func screenshotResult(id: String, image: String, acked: [JSON] = []) -> HItem {
        HItem(kind: .result, image: image, id: id, acked: acked)
    }
    public static func textResult(id: String, text: String) -> HItem { HItem(kind: .result, text: text, id: id) }
    public static func raw(_ j: JSON) -> HItem { HItem(kind: .raw, raw: j) }

    public var isComputer: Bool { name == "computer" }
    public var hasLiveImage: Bool { image != nil && image != Serialize.blank }
}

public enum Serialize {
    /// A 1x1 transparent PNG. Old screenshots are replaced with it instead of
    /// being dropped, so a tool call still has its matching output.
    public static let blank = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    public static func responses(_ h: [HItem]) -> [JSON] {
        h.map { i in
            switch i.kind {
            case .user:
                var c: [JSON] = [["type": "input_text", "text": i.text]]
                if let img = i.image { c.append(["type": "input_image", "image_url": img, "detail": "original"]) }
                return ["type": "message", "role": "user", "content": c]
            case .assistant:
                return ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": i.text]]]
            case .call:
                if let a = i.actions {
                    return ["type": "computer_call", "id": i.itemID.hasPrefix("cu") ? i.itemID : "cu_" + i.id, "call_id": i.id, "status": "completed",
                            "pending_safety_checks": i.safety, "actions": a]
                }
                return ["type": "function_call", "call_id": i.id, "name": i.name, "arguments": i.arguments]
            case .result:
                if let img = i.image {
                    var o: JSON = ["type": "computer_call_output", "call_id": i.id,
                                   "output": ["type": "computer_screenshot", "image_url": img, "detail": "original"]]
                    if !i.acked.isEmpty { o["acknowledged_safety_checks"] = i.acked }
                    return o
                }
                return ["type": "function_call_output", "call_id": i.id, "output": i.text]
            case .raw:
                return i.raw ?? [:]
            }
        }
    }

    /// Chat Completions needs each assistant turn's tool calls in one message,
    /// with the tool results right after, and images can't ride in a tool
    /// result — they go in a following user message.
    public static func chat(_ h: [HItem], system: String) -> [JSON] {
        var msgs: [JSON] = [["role": "system", "content": system]]
        var i = 0
        while i < h.count {
            if h[i].kind == .call {
                var calls: [JSON] = []
                while i < h.count, h[i].kind == .call {
                    let c = h[i]
                    let args = c.actions != nil ? (jsonString(["actions": c.actions!]) ?? "{}") : (c.arguments.isEmpty ? "{}" : c.arguments)
                    calls.append(["id": c.id, "type": "function", "function": ["name": c.name, "arguments": args] as JSON])
                    i += 1
                }
                msgs.append(["role": "assistant", "content": "", "tool_calls": calls])
                var images: [JSON] = []
                while i < h.count, h[i].kind == .result {
                    let r = h[i]; i += 1
                    if let img = r.image {
                        msgs.append(["role": "tool", "tool_call_id": r.id, "content": "Screenshot is in the next user message."])
                        images.append(["type": "image_url", "image_url": ["url": img] as JSON])
                    } else {
                        msgs.append(["role": "tool", "tool_call_id": r.id, "content": r.text])
                    }
                }
                if !images.isEmpty { msgs.append(["role": "user", "content": images]) }
            } else {
                switch h[i].kind {
                case .user:
                    if let img = h[i].image {
                        var c: [JSON] = []
                        if !h[i].text.isEmpty { c.append(["type": "text", "text": h[i].text]) }
                        c.append(["type": "image_url", "image_url": ["url": img] as JSON])
                        msgs.append(["role": "user", "content": c])
                    } else {
                        msgs.append(["role": "user", "content": h[i].text])
                    }
                case .assistant:
                    msgs.append(["role": "assistant", "content": h[i].text])
                default: break   // .raw is Responses-only
                }
                i += 1
            }
        }
        return msgs
    }

    /// Blanks all but the most recent screenshots, in batches, so the prompt
    /// cache is only broken occasionally.
    /// At most 12 screenshots go with each request, cut back to the latest 4 in one go so the
    /// rest of the request stays cacheable. More made long tasks upload megabytes every step.
    public static func prune(_ h: inout [HItem], max: Int = 12, keep: Int = 4) {
        let idx = h.indices.filter { h[$0].hasLiveImage }
        guard idx.count > max else { return }
        for i in idx.dropLast(keep) { h[i].image = blank }
    }

    /// Gives every tool call an answer before anything else follows it. A stop, a
    /// declined safety check or a provider switch mid-step can leave a call
    /// unanswered, and both APIs reject a history like that.
    public static func closeOpenCalls(_ h: inout [HItem]) {
        var out: [HItem] = [], open: [HItem] = []
        func close() {
            for c in open {
                out.append(c.isComputer ? .screenshotResult(id: c.id, image: blank)
                                        : .textResult(id: c.id, text: "Stopped before this ran."))
            }
            open = []
        }
        for item in h {
            switch item.kind {
            case .call: open.append(item)
            case .result: open.removeAll { $0.id == item.id }
            case .raw: break
            default: close()
            }
            out.append(item)
        }
        close()
        h = out
    }
}

public func jsonString(_ j: JSON) -> String? {
    (try? JSONSerialization.data(withJSONObject: j)).map { String(decoding: $0, as: UTF8.self) }
}
public func jsonObject(_ s: String) -> JSON? {
    try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? JSON
}
