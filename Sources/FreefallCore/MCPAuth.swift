import Foundation
import Network
import CryptoKit

/// What a sign-in leaves behind for one service.
public struct OAuthTokens: Codable, Equatable {
    public var access: String
    public var refresh: String?
    public var expires: Date?
    public var clientID: String
    public var tokenEndpoint: String
    public var resource: String

    public var expired: Bool { expires.map { $0 < Date().addingTimeInterval(60) } ?? false }
}

/// MCP's standard sign-in (OAuth 2.1 with PKCE): find the service's sign-in server, register Freefall
/// with it, send the user to their browser, catch the answer on a local port, swap it for a token.
public final class MCPAuth: @unchecked Sendable {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    struct Found { let meta: JSON; let resource: String; let scopes: [String] }

    /// Reads where to sign in from the 401's WWW-Authenticate header, or from the well-known addresses.
    func discover(_ server: URL, challenge: String?) async throws -> Found {
        var candidates: [URL] = []
        if let c = challenge, let r = c.range(of: #"resource_metadata="([^"]+)""#, options: .regularExpression) {
            let raw = c[r].dropFirst("resource_metadata=\"".count).dropLast()
            if let u = SafeURL.parse(String(raw)) { candidates.append(u) }
        }
        let origin = Self.origin(server)
        let path = server.path == "/" ? "" : server.path
        if !path.isEmpty { candidates.append(URL(string: origin + "/.well-known/oauth-protected-resource" + path)!) }
        candidates.append(URL(string: origin + "/.well-known/oauth-protected-resource")!)

        var authServer = origin, resource = server.absoluteString, scopes: [String] = []
        for u in candidates {
            if let prm = try? await getJSON(u), let first = (prm["authorization_servers"] as? [String])?.first {
                authServer = first
                if let r = prm["resource"] as? String {
                    // A service may only ask for a sign-in to itself, never to another one.
                    guard let ru = SafeURL.parse(r), Self.origin(ru) == origin else {
                        throw MCPError(message: "This service asked for a sign-in to a different service, so Freefall stopped.")
                    }
                    resource = r
                }
                scopes = prm["scopes_supported"] as? [String] ?? []
                break
            }
        }
        guard let issuer = SafeURL.parse(authServer) else { throw MCPError(message: "The service gave a bad sign-in address.") }
        let io = Self.origin(issuer), ip = issuer.path == "/" ? "" : issuer.path
        var metaURLs = [io + "/.well-known/oauth-authorization-server" + ip, io + "/.well-known/openid-configuration" + ip]
        if !ip.isEmpty { metaURLs.append(io + ip + "/.well-known/openid-configuration") }
        for m in metaURLs {
            if let meta = try? await getJSON(URL(string: m)!), meta["authorization_endpoint"] is String, meta["token_endpoint"] is String {
                return Found(meta: meta, resource: resource, scopes: scopes)
            }
        }
        // Old servers: fixed paths on the server itself.
        return Found(meta: ["authorization_endpoint": origin + "/authorize", "token_endpoint": origin + "/token",
                            "registration_endpoint": origin + "/register"], resource: resource, scopes: scopes)
    }

    /// Registers Freefall as an app with the sign-in server (dynamic client registration).
    func register(_ meta: JSON, redirect: String) async throws -> String {
        guard let reg = SafeURL.parse(meta["registration_endpoint"] as? String) else {
            throw MCPError(message: "This service doesn't let new apps sign in by themselves. It may need a token instead.")
        }
        var r = URLRequest(url: reg)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": "Freefall", "redirect_uris": [redirect], "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
        ] as JSON)
        let (d, resp) = try await session.data(for: r)
        guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let j = try JSONSerialization.jsonObject(with: d) as? JSON, let id = j["client_id"] as? String else {
            throw MCPError(message: "The service wouldn't register Freefall: \(String(decoding: d.prefix(200), as: UTF8.self))")
        }
        return id
    }

    static func pkce() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let v = base64url(Data(bytes))
        return (v, base64url(Data(SHA256.hash(data: Data(v.utf8)))))
    }

    /// The whole sign-in. `open` shows the sign-in page in the user's browser.
    public func signIn(_ server: URL, challenge: String?, open: @escaping @Sendable (URL) -> Void) async throws -> OAuthTokens {
        let found = try await discover(server, challenge: challenge)
        let receiver = try LoopbackReceiver()
        defer { receiver.stop() }
        let port = try await receiver.start()
        let redirect = "http://127.0.0.1:\(port)/callback"
        let clientID = try await register(found.meta, redirect: redirect)
        let (verifier, challengeCode) = Self.pkce()
        let state = Self.pkce().verifier

        // Only a real web page may be opened: any other kind of link could launch an app.
        guard let page = SafeURL.parse(found.meta["authorization_endpoint"] as? String),
              var c = URLComponents(url: page, resolvingAgainstBaseURL: false) else {
            throw MCPError(message: "The service gave a bad sign-in address.")
        }
        var q = c.queryItems ?? []
        q += [.init(name: "response_type", value: "code"), .init(name: "client_id", value: clientID),
              .init(name: "redirect_uri", value: redirect), .init(name: "code_challenge", value: challengeCode),
              .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state),
              .init(name: "resource", value: found.resource)]
        if !found.scopes.isEmpty { q.append(.init(name: "scope", value: found.scopes.joined(separator: " "))) }
        c.queryItems = q
        open(c.url!)

        let answer = try await withTimeout(300) { try await receiver.wait() }
        if let e = answer["error"] { throw MCPError(message: "Sign-in was cancelled (\(e)).") }
        guard answer["state"] == state, let code = answer["code"] else { throw MCPError(message: "The sign-in answer didn't match. Try again.") }

        let tokenEndpoint = found.meta["token_endpoint"] as? String ?? ""
        return try await token(tokenEndpoint, ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
                                               "client_id": clientID, "code_verifier": verifier, "resource": found.resource],
                               clientID: clientID, resource: found.resource, oldRefresh: nil)
    }

    public func refresh(_ t: OAuthTokens) async throws -> OAuthTokens {
        guard let r = t.refresh else { throw MCPError(message: "Signed out. Sign in again.", needsSignIn: true) }
        return try await token(t.tokenEndpoint, ["grant_type": "refresh_token", "refresh_token": r, "client_id": t.clientID, "resource": t.resource],
                               clientID: t.clientID, resource: t.resource, oldRefresh: r)
    }

    private func token(_ endpoint: String, _ form: [String: String], clientID: String, resource: String, oldRefresh: String?) async throws -> OAuthTokens {
        guard let url = SafeURL.parse(endpoint) else { throw MCPError(message: "Bad token address.") }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = Data(Self.form(form).utf8)
        let (d, resp) = try await session.data(for: r)
        guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              let j = try? JSONSerialization.jsonObject(with: d) as? JSON, let access = j["access_token"] as? String else {
            throw MCPError(message: "Sign-in failed at the last step.", needsSignIn: true)
        }
        let expires = (j["expires_in"] as? NSNumber).map { Date().addingTimeInterval($0.doubleValue) }
        return OAuthTokens(access: access, refresh: j["refresh_token"] as? String ?? oldRefresh, expires: expires,
                           clientID: clientID, tokenEndpoint: endpoint, resource: resource)
    }

    private func getJSON(_ u: URL) async throws -> JSON {
        var r = URLRequest(url: u, timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (d, resp) = try await session.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let j = try JSONSerialization.jsonObject(with: d) as? JSON else {
            throw MCPError(message: "not found")
        }
        return j
    }

    static func origin(_ u: URL) -> String {
        "\(u.scheme ?? "https")://\(u.host ?? "")" + (u.port.map { ":\($0)" } ?? "")
    }
    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func form(_ f: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
    }
}

/// A tiny web server on 127.0.0.1 that catches the browser coming back from a sign-in page.
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var result: [String: String]?
    private var waiter: CheckedContinuation<[String: String], Error>?
    private var started = false
    private func claimStart() -> Bool { lock.withLock { defer { started = true }; return !started } }

    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            listener.stateUpdateHandler = { [weak self, listener] s in
                guard let self else { return }
                switch s {
                case .ready: if self.claimStart() { c.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let e): if self.claimStart() { c.resume(throwing: e) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
            listener.start(queue: .global())
        }
    }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: .global())
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            let req = String(decoding: data ?? Data(), as: UTF8.self)
            let target = req.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var found: [String: String]?
            if target.hasPrefix("/callback"), let items = URLComponents(string: "http://x" + target)?.queryItems {
                found = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            }
            let page = found == nil ? "Not found" :
                "<html><body style='font:16px -apple-system;text-align:center;padding-top:80px'><h2>Signed in to Freefall</h2><p>You can close this tab.</p></body></html>"
            let head = "HTTP/1.1 \(found == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data((head + page).utf8), completion: .contentProcessed { _ in conn.cancel() })
            if let found, let self { self.deliver(found) }
        }
    }

    private func deliver(_ r: [String: String]) {
        let w = lock.withLock { () -> CheckedContinuation<[String: String], Error>? in
            guard result == nil else { return nil }
            result = r; defer { waiter = nil }; return waiter
        }
        w?.resume(returning: r)
    }

    func wait() async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let ready = lock.withLock { () -> [String: String]? in if let r = result { return r }; waiter = c; return nil }
                if let ready { c.resume(returning: ready) }
            }
        } onCancel: {
            let w = lock.withLock { () -> CheckedContinuation<[String: String], Error>? in defer { waiter = nil }; return waiter }
            w?.resume(throwing: CancellationError())
        }
    }

    func stop() { listener.cancel() }
}
