import Foundation

/// One MCP server the user connected: a local program (command) or a remote address (url).
public struct MCPServer: Codable, Identifiable, Equatable {
    public var id: String
    public var command: String?
    public var args: [String] = []
    public var env: [String: String] = [:]
    public var url: String?
    public var headers: [String: String] = [:]
    public var enabled = true

    public init(id: String, command: String? = nil, args: [String] = [], env: [String: String] = [:],
                url: String? = nil, headers: [String: String] = [:]) {
        self.id = id; self.command = command; self.args = args; self.env = env; self.url = url; self.headers = headers
    }

    /// Parses what the user typed: an https address, or a command line like
    /// `GITHUB_TOKEN=x npx -y @modelcontextprotocol/server-github`.
    public static func parse(name: String, _ line: String, token: String = "") -> MCPServer? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = name.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !id.isEmpty else { return nil }
        if text.hasPrefix("http://") || text.hasPrefix("https://") {
            var s = MCPServer(id: id, url: text)
            if !token.isEmpty { s.headers["Authorization"] = "Bearer " + token }
            return s
        }
        var words = splitWords(text), env: [String: String] = [:]
        while let w = words.first, let eq = w.firstIndex(of: "="), !w.hasPrefix("-"),
              w[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            env[String(w[..<eq])] = String(w[w.index(after: eq)...]); words.removeFirst()
        }
        guard let cmd = words.first else { return nil }
        return MCPServer(id: id, command: cmd, args: Array(words.dropFirst()), env: env)
    }

    /// Splits on spaces, keeping quoted parts together.
    static func splitWords(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?
        var started = false
        for ch in s {
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) }; continue }
            if ch == "\"" || ch == "'" { quote = ch; started = true; continue }
            if ch == " " || ch == "\t" { if started || !cur.isEmpty { out.append(cur); cur = ""; started = false }; continue }
            cur.append(ch)
        }
        if started || !cur.isEmpty { out.append(cur) }
        return out
    }
}

public struct MCPTool {
    public let name: String
    public let description: String
    public let schema: JSON
    public let readOnly: Bool
    public var destructive = false
}

public struct MCPError: LocalizedError {
    public let message: String
    /// The server wants the user to sign in (HTTP 401).
    public var needsSignIn = false
    /// The WWW-Authenticate header that came with a 401, which says where to sign in.
    public var challenge: String?
    public var errorDescription: String? { message }
}

/// Moves JSON-RPC messages to and from a server.
protocol MCPTransport: AnyObject {
    func request(_ msg: JSON) async throws -> JSON
    func notify(_ msg: JSON) async throws
    func close()
}

/// A local server: a child process speaking JSON-RPC, one message per line.
final class StdioTransport: MCPTransport, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var buffer = Data()
    private var stderrTail = ""

    init(_ s: MCPServer) throws {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A login shell finds npx, uvx and friends the way Terminal does.
        process.arguments = ["-l", "-c", "exec \"$0\" \"$@\"", s.command ?? ""] + s.args
        process.environment = ProcessInfo.processInfo.environment.merging(s.env) { _, new in new }
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in self?.received(h.availableData) }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let t = String(decoding: h.availableData, as: UTF8.self)
            self?.lock.withLock { self?.stderrTail = String(((self?.stderrTail ?? "") + t).suffix(600)) }
        }
        process.terminationHandler = { [weak self] p in self?.failAll("The server stopped (exit code \(p.terminationStatus)).") }
        try process.run()
    }

    private func received(_ d: Data) {
        guard !d.isEmpty else { return }
        var lines: [Data] = []
        lock.withLock {
            buffer.append(d)
            while let nl = buffer.firstIndex(of: 10) {
                lines.append(buffer[buffer.startIndex..<nl]); buffer.removeSubrange(buffer.startIndex...nl)
            }
        }
        for line in lines {
            guard let msg = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            if let id = (msg["id"] as? NSNumber)?.intValue, msg["method"] == nil {
                let c = lock.withLock { waiting.removeValue(forKey: id) }
                c?.resume(returning: msg)
            } else if let id = msg["id"], let method = msg["method"] as? String {
                // Requests from the server: answer ping, decline the rest.
                let reply: JSON = method == "ping" ? ["jsonrpc": "2.0", "id": id, "result": [:] as JSON]
                    : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported"] as JSON]
                write(reply)
            }
        }
    }

    private func write(_ msg: JSON) {
        guard var d = try? JSONSerialization.data(withJSONObject: msg) else { return }
        d.append(10)
        try? input.fileHandleForWriting.write(contentsOf: d)
    }

    private func failAll(_ why: String) {
        let tail = lock.withLock { stderrTail }.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = lock.withLock { () -> [CheckedContinuation<JSON, Error>] in defer { waiting = [:] }; return Array(waiting.values) }
        for c in all { c.resume(throwing: MCPError(message: tail.isEmpty ? why : why + " " + tail)) }
    }

    func request(_ msg: JSON) async throws -> JSON {
        guard let id = (msg["id"] as? NSNumber)?.intValue else { throw MCPError(message: "No id") }
        guard process.isRunning else { throw MCPError(message: "The server is not running. " + lock.withLock { stderrTail }) }
        return try await withCheckedThrowingContinuation { c in
            lock.withLock { waiting[id] = c }
            write(msg)
        }
    }
    func notify(_ msg: JSON) async throws { write(msg) }
    func close() {
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
}

/// A remote server over MCP's Streamable HTTP: POST each message; the reply is JSON or an event stream.
final class HTTPTransport: MCPTransport, @unchecked Sendable {
    let url: URL
    var headers: [String: String]
    private let session: URLSession
    private var sessionID: String?
    var protocolVersion: String?

    init(url: URL, headers: [String: String], session: URLSession = .shared) {
        self.url = url; self.headers = headers; self.session = session
    }

    private func post(_ msg: JSON) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: url, timeoutInterval: 120)
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: msg)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID { r.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let protocolVersion { r.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw MCPError(message: "No response") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = sid }
        if http.statusCode == 401 {
            throw MCPError(message: "This service needs you to sign in.", needsSignIn: true,
                           challenge: http.value(forHTTPHeaderField: "WWW-Authenticate"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError(message: "The server answered \(http.statusCode): \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        return (data, http)
    }

    func request(_ msg: JSON) async throws -> JSON {
        let (data, http) = try await post(msg)
        let id = msg["id"] as? NSNumber
        if (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/event-stream") {
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
                let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if let j = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? JSON, j["id"] as? NSNumber == id { return j }
            }
            throw MCPError(message: "The server's event stream had no answer.")
        }
        guard let j = try JSONSerialization.jsonObject(with: data) as? JSON else { throw MCPError(message: "The server's answer was not JSON.") }
        return j
    }
    func notify(_ msg: JSON) async throws { _ = try? await post(msg) }
    func close() {}
}

/// Talks to one MCP server: start it up, learn its tools, call them.
public final class MCPClient: @unchecked Sendable {
    public let server: MCPServer
    public private(set) var tools: [MCPTool] = []
    private var transport: MCPTransport?
    private var nextID = 0
    private let lock = NSLock()
    private let session: URLSession

    public init(_ server: MCPServer, session: URLSession = .shared) { self.server = server; self.session = session }

    private func id() -> Int { lock.withLock { nextID += 1; return nextID } }

    private func call(_ method: String, _ params: JSON) async throws -> JSON {
        guard let transport else { throw MCPError(message: "Not connected") }
        let reply = try await transport.request(["jsonrpc": "2.0", "id": id(), "method": method, "params": params])
        if let e = reply["error"] as? JSON { throw MCPError(message: e["message"] as? String ?? "Error from the server") }
        return reply["result"] as? JSON ?? [:]
    }

    public func connect() async throws {
        if let u = server.url {
            guard let url = SafeURL.parse(u) else { throw MCPError(message: "Use an https address. Plain http would expose your sign-in, so it only works for this Mac.") }
            transport = HTTPTransport(url: url, headers: server.headers, session: session)
        } else {
            transport = try StdioTransport(server)
        }
        let start = try await withTimeout(60) {
            try await self.call("initialize", [
                "protocolVersion": "2025-06-18",
                "capabilities": [:] as JSON,
                "clientInfo": ["name": "Freefall", "version": "1.0"],
            ])
        }
        (transport as? HTTPTransport)?.protocolVersion = start["protocolVersion"] as? String
        try await transport?.notify(["jsonrpc": "2.0", "method": "notifications/initialized"])
        var all: [MCPTool] = [], cursor: String?
        repeat {
            let page = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            for t in page["tools"] as? [JSON] ?? [] {
                guard let name = t["name"] as? String else { continue }
                let ann = t["annotations"] as? JSON ?? [:]
                all.append(MCPTool(name: name, description: t["description"] as? String ?? "",
                                   schema: t["inputSchema"] as? JSON ?? ["type": "object"],
                                   readOnly: ann["readOnlyHint"] as? Bool ?? false,
                                   destructive: ann["destructiveHint"] as? Bool ?? false))
            }
            cursor = page["nextCursor"] as? String
        } while cursor != nil && all.count < 500
        tools = all
    }

    /// Calls a tool and turns its result into text for the model.
    public func callTool(_ name: String, _ args: JSON) async throws -> String {
        let r = try await withTimeout(300) { try await self.call("tools/call", ["name": name, "arguments": args]) }
        var parts: [String] = []
        for c in r["content"] as? [JSON] ?? [] {
            switch c["type"] as? String {
            case "text": parts.append(c["text"] as? String ?? "")
            case "image": parts.append("[an image was returned]")
            case "resource": parts.append(((c["resource"] as? JSON)?["text"] as? String) ?? "[a file was returned]")
            case "resource_link": parts.append("[link: \(c["uri"] as? String ?? "")]")
            default: break
            }
        }
        if parts.isEmpty, let structured = r["structuredContent"], let s = jsonString(["result": structured]) { parts.append(s) }
        let text = parts.joined(separator: "\n")
        let capped = text.count > 30_000 ? String(text.prefix(30_000)) + "\n[cut]" : text
        return (r["isError"] as? Bool == true ? "The tool reported an error: " : "") + (capped.isEmpty ? "(empty result)" : capped)
    }

    public func close() { transport?.close(); transport = nil }
}

/// Runs `work`, giving up after `seconds`.
func withTimeout<T>(_ seconds: Double, _ work: @escaping () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await work() }
        g.addTask { try await Task.sleep(for: .seconds(seconds)); throw MCPError(message: "It took too long to answer.") }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}

/// The tool names the model sees: mcp_<server>__<tool>, at most 64 safe characters.
public enum MCPNames {
    public static func function(server: String, tool: String) -> String {
        let clean = { (s: String) in String(s.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }) }
        let full = "mcp_\(clean(server))__\(clean(tool))"
        return full.count <= 64 ? full : String(full.prefix(55)) + "_" + String(abs(full.hashValue) % 100_000_000).prefix(8)
    }

    /// Gemini and others reject some JSON Schema keys; keep what they understand.
    public static func cleanSchema(_ s: JSON) -> JSON {
        var out = s
        out.removeValue(forKey: "$schema")
        if out["type"] == nil { out["type"] = "object" }
        if out["properties"] == nil, out["type"] as? String == "object" { out["properties"] = [:] as JSON }
        return out
    }
}

/// Every server the user connected, kept running, with their tools offered to the agent.
public final class Connections: @unchecked Sendable {
    public static let defaultFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Freefall/mcp.json")

    private let lock = NSLock()
    private let file: URL
    private let session: URLSession
    private var _servers: [MCPServer] = []
    private var clients: [String: MCPClient] = [:]
    private var _status: [String: String] = [:]
    private var challenges: [String: String] = [:]
    /// Where sign-in tokens live (the app keeps them in the Keychain). Default: memory only.
    public var loadTokens: (String) -> OAuthTokens?
    public var saveTokens: (String, OAuthTokens?) -> Void
    /// Called on any queue when a server connects, fails or is removed.
    public var onChange: () -> Void = {}

    public init(file: URL = Connections.defaultFile, session: URLSession = .shared) {
        self.file = file; self.session = session
        var memory: [String: OAuthTokens] = [:]
        let mlock = NSLock()
        loadTokens = { id in mlock.withLock { memory[id] } }
        saveTokens = { id, t in mlock.withLock { memory[id] = t } }
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode([MCPServer].self, from: d) { _servers = s }
    }

    public var servers: [MCPServer] { lock.withLock { _servers } }
    public func status(_ id: String) -> String { lock.withLock { _status[id] ?? "Not connected" } }

    private func save() {
        let list = servers
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(list) else { return }
        // Holds tokens, so only this user can read it.
        FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func set(_ id: String, _ text: String) { lock.withLock { _status[id] = text }; onChange() }

    /// Adds or replaces a server and connects to it.
    public func add(_ s: MCPServer) async {
        lock.withLock { _servers.removeAll { $0.id == s.id }; _servers.append(s) }
        save()
        await connect(s.id)
    }

    public func remove(_ id: String) {
        let c = lock.withLock { () -> MCPClient? in _servers.removeAll { $0.id == id }; _status[id] = nil; return clients.removeValue(forKey: id) }
        c?.close(); saveTokens(id, nil); save(); onChange()
    }

    public func connectAll() async {
        await withTaskGroup(of: Void.self) { g in
            for s in servers where s.enabled { g.addTask { await self.connect(s.id) } }
        }
    }

    public func connect(_ id: String) async {
        guard var s = servers.first(where: { $0.id == id }) else { return }
        lock.withLock { clients.removeValue(forKey: id) }?.close()
        set(id, "Connecting…")
        for attempt in 0..<2 {
            if s.url != nil, var t = loadTokens(id) {
                if t.expired || attempt == 1, let fresh = try? await MCPAuth(session: session).refresh(t) { t = fresh; saveTokens(id, t) }
                s.headers["Authorization"] = "Bearer " + t.access
            }
            let c = MCPClient(s, session: session)
            do {
                try await c.connect()
                lock.withLock { clients[id] = c }
                set(id, "Connected: \(c.tools.count) tool\(c.tools.count == 1 ? "" : "s")")
                return
            } catch let e as MCPError where e.needsSignIn {
                c.close()
                lock.withLock { challenges[id] = e.challenge }
                if attempt == 0, loadTokens(id)?.refresh != nil { continue }   // try a refreshed token once
                set(id, "Needs sign-in")
                return
            } catch {
                c.close()
                set(id, "Failed: \(error.localizedDescription)")
                return
            }
        }
    }

    /// Signs in to a web service in the user's browser, then connects.
    public func signIn(_ id: String, open: @escaping @Sendable (URL) -> Void) async {
        guard let s = servers.first(where: { $0.id == id }), let u = s.url.flatMap(URL.init(string:)) else { return }
        set(id, "Waiting for you to sign in, in your browser…")
        do {
            let t = try await MCPAuth(session: session).signIn(u, challenge: lock.withLock { challenges[id] }, open: open)
            saveTokens(id, t)
            await connect(id)
        } catch {
            set(id, "Sign-in failed: \(error.localizedDescription)")
        }
    }

    public func signedIn(_ id: String) -> Bool { loadTokens(id) != nil }

    /// Calls a tool; if the service signed Freefall out, refreshes the sign-in and tries once more.
    public func call(_ client: MCPClient, _ tool: String, _ args: JSON) async throws -> String {
        do { return try await client.callTool(tool, args) }
        catch let e as MCPError where e.needsSignIn {
            let id = client.server.id
            await connect(id)
            guard let again = lock.withLock({ clients[id] }) else { throw e }
            return try await again.callTool(tool, args)
        }
    }

    public func closeAll() { for c in lock.withLock({ Array(clients.values) }) { c.close() } }

    /// The function tools to offer the model.
    public func functionTools(responses: Bool) -> [JSON] {
        let all = lock.withLock { clients.values.sorted { $0.server.id < $1.server.id } }
        var out: [JSON] = []
        for c in all {
            for t in c.tools.prefix(200) {
                let name = MCPNames.function(server: c.server.id, tool: t.name)
                let desc = "[\(c.server.id)] " + String(t.description.prefix(900))
                let params = MCPNames.cleanSchema(t.schema)
                out.append(responses ? ["type": "function", "name": name, "description": desc, "strict": false, "parameters": params]
                                     : ["type": "function", "function": ["name": name, "description": desc, "parameters": params] as JSON])
            }
        }
        return out
    }

    /// Which server and tool a function name stands for.
    public func route(_ function: String) -> (client: MCPClient, tool: MCPTool)? {
        lock.withLock {
            for c in clients.values { for t in c.tools where MCPNames.function(server: c.server.id, tool: t.name) == function { return (c, t) } }
            return nil
        }
    }
}
