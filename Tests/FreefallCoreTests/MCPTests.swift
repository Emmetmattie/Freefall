import XCTest
@testable import FreefallCore

final class MCPTests: XCTestCase {
    var script: String { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake_mcp.py").path }

    func testParseCommandAndURL() {
        let s = MCPServer.parse(name: "gh", "GITHUB_TOKEN=abc npx -y \"@scope/server github\"")!
        XCTAssertEqual(s.command, "npx"); XCTAssertEqual(s.args, ["-y", "@scope/server github"]); XCTAssertEqual(s.env, ["GITHUB_TOKEN": "abc"])
        let u = MCPServer.parse(name: "x", "https://mcp.example.com/mcp", token: "t")!
        XCTAssertEqual(u.url, "https://mcp.example.com/mcp"); XCTAssertEqual(u.headers["Authorization"], "Bearer t")
        XCTAssertNil(MCPServer.parse(name: "", "npx x"))
    }

    func testNames() {
        XCTAssertEqual(MCPNames.function(server: "My Gmail", tool: "send.mail"), "mcp_My_Gmail__send_mail")
        XCTAssertLessThanOrEqual(MCPNames.function(server: String(repeating: "a", count: 50), tool: String(repeating: "b", count: 50)).count, 64)
        XCTAssertNil(MCPNames.cleanSchema(["$schema": "x", "type": "object"])["$schema"])
    }

    func testStdioServer() async throws {
        let c = MCPClient(MCPServer(id: "fake", command: "/usr/bin/python3", args: [script], env: ["FAKE_TOKEN": "tok"]))
        try await c.connect()
        XCTAssertEqual(c.tools.map(\.name), ["echo", "send.mail"])   // both pages
        XCTAssertEqual(c.tools.map(\.readOnly), [true, false])
        let out = try await c.callTool("echo", ["text": "hi"])
        XCTAssertEqual(out, "echo:hi:tok")
        c.close()
    }

    func testBrokenServerFailsQuickly() async {
        let c = MCPClient(MCPServer(id: "bad", command: "/usr/bin/false"))
        do { try await c.connect(); XCTFail("should fail") } catch { XCTAssertTrue(error is MCPError, "\(error)") }
    }

    func testHTTPServerWithEventStream() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FakeHTTPMCP.self]
        FakeHTTPMCP.seen = []
        let c = MCPClient(MCPServer(id: "web", url: "https://mcp.test/mcp", headers: ["Authorization": "Bearer k"]),
                          session: URLSession(configuration: cfg))
        try await c.connect()
        XCTAssertEqual(c.tools.map(\.name), ["lookup"])
        let r = try await c.callTool("lookup", [:])
        XCTAssertEqual(r, "found it")
        // the session id from the first answer comes back on later requests
        XCTAssertEqual(FakeHTTPMCP.seen.last?.value(forHTTPHeaderField: "Mcp-Session-Id"), "s1")
        XCTAssertEqual(FakeHTTPMCP.seen.last?.value(forHTTPHeaderField: "Authorization"), "Bearer k")
    }

    func testHTTP401AsksForSignIn() async {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FakeHTTPMCP.self]
        let c = MCPClient(MCPServer(id: "locked", url: "https://mcp.test/locked"), session: URLSession(configuration: cfg))
        do { try await c.connect(); XCTFail() } catch { XCTAssertTrue((error as? MCPError)?.needsSignIn == true) }
    }
}

final class FakeHTTPMCP: URLProtocol {
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.seen.append(request)
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); var buf = [UInt8](repeating: 0, count: 65536)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        let msg = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let id = msg["id"] ?? NSNull()
        var status = 200, headers = ["Content-Type": "application/json", "Mcp-Session-Id": "s1"], out = ""
        if request.url?.path == "/locked" { status = 401 }
        else {
            switch msg["method"] as? String {
            case "initialize": out = json(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": "2025-06-18", "capabilities": [:]]])
            case "tools/list": out = json(["jsonrpc": "2.0", "id": id, "result": ["tools": [["name": "lookup", "inputSchema": ["type": "object"]]]]])
            case "tools/call":
                headers["Content-Type"] = "text/event-stream"
                out = "event: message\ndata: " + json(["jsonrpc": "2.0", "method": "notifications/progress"]) + "\n\n"
                    + "event: message\ndata: " + json(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": "found it"]]]]) + "\n\n"
            default: status = 202
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(out.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    private func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self) }
}
