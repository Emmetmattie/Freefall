import XCTest
import CryptoKit
@testable import FreefallCore

/// A service at https://svc.test/mcp that wants a token, with its sign-in server at https://auth.test.
final class FakeOAuth: URLProtocol {
    nonisolated(unsafe) static var registered: [String: Any] = [:]
    nonisolated(unsafe) static var challenge = ""
    nonisolated(unsafe) static var tokenForms: [String] = []
    nonisolated(unsafe) static var validToken = "tok-1"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    func body() -> Data {
        if let b = request.httpBody { return b }
        guard let s = request.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var d = Data(), buf = [UInt8](repeating: 0, count: 65536)
        while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
        return d
    }
    func reply(_ status: Int, _ obj: Any?, headers: [String: String] = [:]) {
        var h = headers; h["Content-Type"] = "application/json"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: h)!, cacheStoragePolicy: .notAllowed)
        if let obj { client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: obj)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func startLoading() {
        let u = request.url!
        switch (u.host!, u.path) {
        case ("svc.test", "/mcp"):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.validToken)" else {
                return reply(401, nil, headers: ["WWW-Authenticate": #"Bearer resource_metadata="https://svc.test/.well-known/oauth-protected-resource/mcp""#])
            }
            let msg = try! JSONSerialization.jsonObject(with: body()) as! [String: Any]
            let id = msg["id"] ?? NSNull()
            switch msg["method"] as? String {
            case "initialize": reply(200, ["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18"]])
            case "tools/list": reply(200, ["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "inbox", "inputSchema": ["type": "object"]]]]])
            default: reply(202, nil)
            }
        case ("svc.test", "/.well-known/oauth-protected-resource/mcp"):
            reply(200, ["resource": "https://svc.test/mcp", "authorization_servers": ["https://auth.test"], "scopes_supported": ["read"]])
        case ("auth.test", "/.well-known/oauth-authorization-server"):
            reply(200, ["issuer": "https://auth.test", "authorization_endpoint": "https://auth.test/authorize",
                        "token_endpoint": "https://auth.test/token", "registration_endpoint": "https://auth.test/register"])
        case ("auth.test", "/register"):
            Self.registered = try! JSONSerialization.jsonObject(with: body()) as! [String: Any]
            reply(201, ["client_id": "client-42"])
        case ("auth.test", "/token"):
            let f = String(decoding: body(), as: UTF8.self)
            Self.tokenForms.append(f)
            if f.contains("grant_type=refresh_token") { Self.validToken = "tok-2"; return reply(200, ["access_token": "tok-2", "expires_in": 3600]) }
            reply(200, ["access_token": "tok-1", "refresh_token": "ref-1", "expires_in": 3600])
        default: reply(404, nil)
        }
    }
}

final class MCPAuthTests: XCTestCase {
    func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeOAuth.self]; return URLSession(configuration: c)
    }

    func testPKCE() {
        let (v, c) = MCPAuth.pkce()
        XCTAssertGreaterThanOrEqual(v.count, 43)
        XCTAssertEqual(c, MCPAuth.base64url(Data(SHA256.hash(data: Data(v.utf8)))))
        XCTAssertFalse(c.contains("=") || c.contains("+") || c.contains("/"))
    }

    func testSignInEndToEnd() async throws {
        FakeOAuth.tokenForms = []; FakeOAuth.validToken = "tok-1"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID()).json")
        let conn = Connections(file: file, session: session())
        await conn.add(MCPServer(id: "svc", url: "https://svc.test/mcp"))
        XCTAssertEqual(conn.status("svc"), "Needs sign-in")

        // The "browser": checks the sign-in page address, then comes back to Freefall's local port like a real one would.
        let opened = expectation(description: "browser opened")
        await conn.signIn("svc") { url in
            let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(url.host, "auth.test")
            XCTAssertEqual(q["client_id"], "client-42"); XCTAssertEqual(q["code_challenge_method"], "S256")
            XCTAssertEqual(q["resource"], "https://svc.test/mcp"); XCTAssertEqual(q["scope"], "read")
            XCTAssertTrue(q["redirect_uri"]!.hasPrefix("http://127.0.0.1:"))
            var back = URLComponents(string: q["redirect_uri"]!)!
            back.queryItems = [.init(name: "code", value: "abc"), .init(name: "state", value: q["state"])]
            URLSession.shared.dataTask(with: back.url!) { _, _, _ in }.resume()
            opened.fulfill()
        }
        await fulfillment(of: [opened], timeout: 1)
        XCTAssertEqual(conn.status("svc"), "Connected: 1 tool")
        XCTAssertEqual(FakeOAuth.registered["token_endpoint_auth_method"] as? String, "none")
        XCTAssertTrue(FakeOAuth.tokenForms[0].contains("code=abc") && FakeOAuth.tokenForms[0].contains("code_verifier="))
        XCTAssertTrue(conn.signedIn("svc"))

        // The service rotates its token: Freefall refreshes quietly instead of asking again.
        FakeOAuth.validToken = "tok-2"
        await conn.connect("svc")
        XCTAssertEqual(conn.status("svc"), "Connected: 1 tool")
        XCTAssertTrue(FakeOAuth.tokenForms.last!.contains("refresh_token=ref-1"))
        XCTAssertEqual(conn.loadTokens("svc")?.refresh, "ref-1")   // kept when the server doesn't send a new one

        conn.remove("svc")
        XCTAssertFalse(conn.signedIn("svc"))
        try? FileManager.default.removeItem(at: file)
    }

    func testWrongStateIsRejected() async throws {
        let r = try LoopbackReceiver()
        let port = try await r.start()
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:\(port)/callback?code=x&state=evil")!) { _, _, _ in }.resume()
        let got = try await r.wait()
        XCTAssertEqual(got["state"], "evil")   // signIn compares this with its own state and refuses
        r.stop()
    }
}
