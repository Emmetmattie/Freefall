import XCTest
@testable import MidairCore

/// One scripted model turn, rendered into whichever API shape the request uses.
enum Step { case say(String), act([JSON]), actChecks([JSON], [JSON]), fn(String, String), fail(Int, String) }

final class MockAPI: URLProtocol {
    static var steps: [Step] = []
    static var bodies: [(path: String, json: JSON)] = []
    static var delay = 0.0
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path
        let isChat = path.hasSuffix("/chat/completions")
        if let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { d.append(buf, count: n) }
            let j = (try? JSONSerialization.jsonObject(with: d) as? JSON) ?? [:]
            Self.lock.withLock { Self.bodies.append((path, j ?? [:])) }
        }
        let step = Self.lock.withLock { Self.steps.isEmpty ? Step.fail(500, "no step") : Self.steps.removeFirst() }
        let (code, text) = Self.render(step, isChat: isChat)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay) { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    static func render(_ step: Step, isChat: Bool) -> (Int, String) {
        if case let .fail(code, msg) = step {
            return (code, "{\"error\":{\"message\":\"\(msg)\"}}")
        }
        return isChat ? (200, chat(step)) : (200, responses(step))
    }

    static func sse(_ objs: [JSON]) -> String {
        objs.map { "data: " + String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }.joined(separator: "\n\n") + "\n\n"
    }
    static func responses(_ step: Step) -> String {
        var output: [JSON] = []
        switch step {
        case .say(let t): output = [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": t]]]]
        case .act(let a): output = [["type": "computer_call", "id": "cu", "call_id": "c1", "status": "completed", "pending_safety_checks": [], "actions": a]]
        case .actChecks(let a, let checks): output = [["type": "computer_call", "id": "cu", "call_id": "c1", "status": "completed", "pending_safety_checks": checks, "actions": a]]
        case .fn(let n, let a): output = [["type": "function_call", "call_id": "f1", "name": n, "arguments": a]]
        case .fail: break
        }
        return sse([["type": "response.completed", "response": [
            "output": output, "service_tier": "default",
            "usage": ["input_tokens": 1000, "output_tokens": 100, "input_tokens_details": ["cached_tokens": 0, "cache_write_tokens": 0]] as JSON] as JSON]])
    }
    static func chat(_ step: Step) -> String {
        var delta: JSON = [:]
        var finish = "stop"
        switch step {
        case .say(let t): delta = ["content": t]
        case .act(let a), .actChecks(let a, _):
            delta = ["tool_calls": [["index": 0, "id": "c1", "type": "function", "function": ["name": "computer", "arguments": jsonString(["actions": a])!] as JSON]]]
            finish = "tool_calls"
        case .fn(let n, let a):
            delta = ["tool_calls": [["index": 0, "id": "f1", "type": "function", "function": ["name": n, "arguments": a] as JSON]]]
            finish = "tool_calls"
        case .fail: break
        }
        return sse([
            ["choices": [["delta": delta, "finish_reason": NSNull()] as JSON]],
            ["choices": [["delta": [:] as JSON, "finish_reason": finish] as JSON],
             "usage": ["prompt_tokens": 1000, "completion_tokens": 100, "prompt_tokens_details": ["cached_tokens": 0]] as JSON],
        ]) + "data: [DONE]\n\n"
    }
}

@MainActor final class FakeMac: Computer {
    var done: [String] = []
    var userTookOver = false
    var onPerform: (() -> Void)?
    var drawn = 0
    var texts: [String] = []
    func showText(_ t: String, color: String?, background: String?) { texts.append(t) }
    func screenshot() async throws -> Screenshot { userTookOver = false; return Screenshot(data: Data([1]), mime: "image/jpeg", width: 100, height: 100) }
    func perform(_ a: JSON) async throws { done.append(a["type"] as! String); onPerform?() }
    func openApp(_ n: String) async -> String { done.append("app:" + n); return "ok" }
    func openURL(_ u: String) async -> String { "ok" }
    func draw(_ s: [JSON]) { drawn += s.count }
    func clearDrawings() { drawn = 0 }
    func waitForUserIdle() async throws {}
}

@MainActor final class AgentTests: XCTestCase {
    var mac: FakeMac!, agent: Agent!, cfg = AgentSettings()
    let click: JSON = ["type": "click", "button": "left", "x": 1, "y": 2]

    func openai(_ key: String = "test") -> Provider { var p = ProviderCatalog.template("openai")!; p.key = key; return p }
    func gemini(_ key: String = "test") -> Provider { var p = ProviderCatalog.template("gemini")!; p.key = key; p.inputUSD = 0; return p }

    override func setUp() async throws {
        MockAPI.bodies = []; MockAPI.steps = []; MockAPI.delay = 0
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [MockAPI.self]
        let s = URLSession(configuration: c)
        let r = OpenAIClient(session: s), ch = ChatClient(session: s)
        r.retryDelay = 0.01; ch.retryDelay = 0.01
        mac = FakeMac(); cfg = AgentSettings(); cfg.providers = [openai()]
        agent = Agent(responses: r, chat: ch, computer: mac)
        agent.settings = { [unowned self] in cfg }
    }
    func until(_ what: String, _ f: @escaping () -> Bool) async {
        for _ in 0..<300 { if f() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail("timed out: \(what); error: \(agent.error ?? "none")")
    }
    func input(_ i: Int) -> [JSON] { MockAPI.bodies.filter { $0.path.hasSuffix("/responses") }[i].json["input"] as! [JSON] }
    func assertAnswered(_ h: [JSON]) {
        let calls = h.filter { ($0["type"] as? String ?? "").hasSuffix("_call") }.count
        XCTAssertEqual(calls, h.filter { ($0["type"] as? String ?? "").hasSuffix("_output") }.count)
    }

    func testUploadSizeUsesStreamedPayload() async throws {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MockAPI.self]
        let client = OpenAIClient(session: URLSession(configuration: c))
        MockAPI.steps = [.say("OK")]
        let body = ["input": "data:image/jpeg;base64,////"]
        let reply = try await client.respond(base: URL(string: "https://example.invalid")!, key: "test", provider: "test", body: body, onText: { _ in })
        XCTAssertEqual(reply.uploadBytes, #"{"input":"data:image/jpeg;base64,////","stream":true}"#.utf8.count)
        XCTAssertEqual(MockAPI.bodies.first?.json["input"] as? String, body["input"])
    }

    func testActsThenFinishes() async {
        MockAPI.steps = [.act([click, ["type": "type", "text": "hi"]]), .say("Done")]
        agent.send("do it")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, ["click", "type"])
        XCTAssertEqual(agent.said, "Done")
        XCTAssertEqual(agent.cost, 0.003, accuracy: 1e-9)   // two calls: 1000 in @ $1/M + 100 out @ $5/M each
        XCTAssertEqual(MockAPI.bodies[0].json["store"] as? Bool, false)
        let out = input(1).last!
        XCTAssertEqual(out["type"] as? String, "computer_call_output")
        XCTAssertTrue(((out["output"] as! JSON)["image_url"] as! String).hasPrefix("data:image/jpeg;base64,"))
    }
    func testChatBackendDrivesTheMac() async {
        cfg.providers = [gemini()]
        MockAPI.steps = [.act([click]), .say("done")]
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, ["click"])
        XCTAssertEqual(agent.said, "done")
        let chat = MockAPI.bodies.filter { $0.path.hasSuffix("/chat/completions") }
        XCTAssertEqual(chat.count, 2)
        let msgs = chat[1].json["messages"] as! [JSON]
        XCTAssertEqual(msgs[0]["role"] as? String, "system")
        // The screenshot after the tool call must come back as a user image message.
        XCTAssertTrue(msgs.contains { $0["role"] as? String == "tool" })
        XCTAssertTrue("\(msgs)".contains("image_url"))
    }
    func testFallsBackWhenAProviderRunsOut() async {
        cfg.providers = [openai(), gemini()]
        MockAPI.steps = [.fail(429, "You have no credits remaining."), .say("done on gemini")]
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(agent.said, "done on gemini")
        XCTAssertEqual(agent.providerName, "Google Gemini")
        XCTAssertNil(agent.error)
        XCTAssertTrue(MockAPI.bodies.last!.path.hasSuffix("/chat/completions"))
    }
    func testNoFallbackLeftSurfacesError() async {
        MockAPI.steps = [.fail(429, "You have no credits remaining.")]
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(MockAPI.bodies.count, 1)
        XCTAssertTrue(agent.error!.contains("out of credit"))
    }
    func testMissingKeyAsksForIt() async {
        cfg.providers = [openai("")]
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertTrue(agent.error!.contains("Add your OpenAI"))
        XCTAssertEqual(MockAPI.bodies.count, 0)
    }
    func testSteeringMidActionsSkipsTheRest() async {
        MockAPI.steps = [.act([click, click, click]), .say("ok")]
        mac.onPerform = { [unowned self] in mac.onPerform = nil; agent.send("wait, other one") }
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done.count, 1)
        XCTAssertTrue("\(input(1))".contains("wait, other one"))
        assertAnswered(input(1))
    }
    func testSteeringWhileThinkingRestartsRequest() async {
        MockAPI.delay = 0.3
        MockAPI.steps = [.act([click]), .say("ok")]
        agent.send("go")
        await until("request") { MockAPI.bodies.count == 1 }
        agent.send("actually no")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, [])
        XCTAssertEqual(agent.said, "ok")
    }
    func testStopHaltsAndHistoryStaysValid() async {
        MockAPI.steps = [.act([click, click, click]), .say("fresh")]
        mac.onPerform = { [unowned self] in mac.onPerform = nil; agent.stop() }
        agent.send("go")
        await until("stop") { !self.agent.isRunning }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(mac.done.count, 1)
        agent.send("again")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(agent.said, "fresh")
        assertAnswered(input(1))
    }
    func testUserTakeoverSkipsRemainingActions() async {
        MockAPI.steps = [.act([click, click]), .say("ok")]
        mac.onPerform = { [unowned self] in mac.userTookOver = true }
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done.count, 1)
        XCTAssertTrue("\(input(1))".contains("stepped in"))
    }
    func testPermissionDeclined() async {
        MockAPI.steps = [.fn("ask_permission", #"{"action":"Send to Sam"}"#), .say("ok")]
        agent.send("send it")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertEqual(agent.approval, "Send to Sam")
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertTrue((input(1).last!["output"] as! String).hasPrefix("Declined"))
    }
    func testSafetyCheckBlocksUntilApproved() async {
        MockAPI.steps = [.actChecks([click], [["id": "s1", "code": "x", "message": "Looks risky"]]), .say("ok")]
        agent.send("go")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertEqual(mac.done, [])
        agent.answerApproval(true)
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, ["click"])
        XCTAssertEqual((input(1).last!["acknowledged_safety_checks"] as! [JSON])[0]["id"] as? String, "s1")
    }
    func testApproveEverythingDeclined() async {
        cfg.approveEverything = true
        MockAPI.steps = [.act([click]), .say("ok")]
        agent.send("go")
        await until("prompt") { self.agent.approval != nil }
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, [])
    }
    func testSpendingPause() async {
        cfg.pauseEveryUSD = 0.001
        MockAPI.steps = [.act([click]), .say("ok")]
        agent.send("go")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertTrue(agent.approval!.contains("Keep going?"))
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(MockAPI.bodies.count, 1)
    }
    func testRetriesServerErrors() async {
        MockAPI.steps = [.fail(503, "down"), .say("ok")]
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(agent.said, "ok")
    }
    func testPrunesOldScreenshots() async {
        MockAPI.steps = (0..<45).map { _ in Step.act([click]) } + [.say("ok")]
        cfg.pauseEveryUSD = 0
        agent.send("go")
        await until("finish") { !self.agent.isRunning }
        let live = agent.history.filter { $0.hasLiveImage }
        XCTAssertLessThan(live.count, 20)
    }
    func testRemembersAndShowsText() async throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: f) }
        agent.memory = Memory(file: f)
        cfg.fullAccess = false; cfg.approveEverything = false
        MockAPI.steps = [.fn("remember", #"{"text":"I take the 8:15 train"}"#), .say("ok")]
        agent.send("remember that")
        await until("asks") { self.agent.approval != nil }
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(agent.memory.facts, [])

        cfg.fullAccess = true
        MockAPI.steps = [.fn("remember", #"{"text":"I take the 8:15 train"}"#), .fn("show_text", #"{"text":"Hi","color":"red"}"#), .say("ok")]
        MockAPI.bodies = []
        agent.send("remember that")
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(Memory(file: f).facts, ["I take the 8:15 train"])
        XCTAssertEqual(mac.texts, ["Hi"])
        XCTAssertTrue((MockAPI.bodies[1].json["instructions"] as! String).contains("8:15 train"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(agent.memory.remove("8:15"), "Forgot 1.")
    }
    func testFullAccessDropsPermissionPromptsButKeepsSafetyChecks() async {
        cfg.fullAccess = true
        cfg.approveEverything = false
        MockAPI.steps = [.actChecks([click], [["id": "s1", "code": "x", "message": "Possible injection"]]), .say("ok")]
        agent.send("go")
        await until("safety prompt") { self.agent.approval != nil }   // OpenAI's flags still stop it
        let body = MockAPI.bodies[0].json
        let names = (body["tools"] as! [JSON]).compactMap { $0["name"] as? String }
        XCTAssertFalse(names.contains("ask_permission"))     // full means full
        XCTAssertTrue(names.contains("slice_for_print"))
        XCTAssertTrue(names.contains("fusion_script"))
        XCTAssertTrue((body["instructions"] as! String).contains("full permission"))
        XCTAssertFalse((body["instructions"] as! String).contains("Call ask_permission"))
        agent.answerApproval(true)
        await until("finish") { !self.agent.isRunning }
        XCTAssertEqual(mac.done, ["click"])
    }
    func testFileChangesAskUnlessFullAccess() async throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("ff-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: f) }
        let args = jsonString(["path": f.path, "content": "hi"])!
        // Without full access: asks, and declining changes nothing.
        MockAPI.steps = [.fn("write_file", args), .say("ok")]
        agent.send("write it")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertTrue(agent.approval!.hasPrefix("Write "))
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path))
        // With full access: just does it.
        cfg.fullAccess = true
        MockAPI.bodies = []
        MockAPI.steps = [.fn("write_file", args), .say("done")]
        agent.send("write it")
        await until("finish") { !self.agent.isRunning }
        XCTAssertNil(agent.approval)
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), "hi")
        XCTAssertTrue((input(1).last!["output"] as! String).hasPrefix("Wrote 2 bytes"))
    }
    func testCommandsRunFreelyUnlessRisky() async {
        cfg.fullAccess = true
        MockAPI.steps = [.fn("run_command", #"{"command":"echo midair-ok"}"#), .say("done")]
        agent.send("run it")
        await until("finish") { !self.agent.isRunning }
        XCTAssertNil(agent.approval)
        XCTAssertTrue((input(1).last!["output"] as! String).contains("midair-ok"))

        MockAPI.bodies = []
        MockAPI.steps = [.fn("run_command", #"{"command":"rm -f /tmp/midair-no-such-file; echo gone"}"#), .say("ok")]
        agent.send("remove it")
        await until("finish") { !self.agent.isRunning }
        XCTAssertNil(agent.approval)
        XCTAssertTrue((input(1).last!["output"] as! String).contains("gone"))

        cfg.fullAccess = false
        MockAPI.bodies = []
        MockAPI.steps = [.fn("run_command", #"{"command":"brew install ffmpeg"}"#), .say("ok")]
        agent.send("install it")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertTrue(agent.approval!.contains("big download"), agent.approval!)
        XCTAssertTrue(agent.approval!.contains("brew install ffmpeg"))
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        XCTAssertTrue((input(1).last!["output"] as! String).contains("did not run"))
    }
    func testCommandsAlwaysAskWithoutFullAccess() async {
        MockAPI.steps = [.fn("run_command", #"{"command":"echo hi"}"#), .say("ok")]
        agent.send("go")
        await until("prompt") { self.agent.approval != nil }
        agent.answerApproval(true)
        await until("finish") { !self.agent.isRunning }
        XCTAssertTrue((input(1).last!["output"] as! String).contains("hi"))
    }
    func testWebSearchOnlyOnOpenAI() {
        let r = Agent.tools(responses: true, webSearch: true).compactMap { $0["type"] as? String }
        XCTAssertTrue(r.contains("web_search"))
        let c = Agent.tools(responses: false, webSearch: true).compactMap { $0["type"] as? String }
        XCTAssertFalse(c.contains("web_search"))
        XCTAssertFalse(Agent.tools(responses: true).compactMap { $0["name"] as? String }.contains("rebuild_myself"))
        XCTAssertTrue(Agent.tools(responses: true, canRebuild: true).compactMap { $0["name"] as? String }.contains("rebuild_myself"))
    }
    func testConnectedToolsAreOfferedAndCalled() async {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake_mcp.py").path
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID()).json")
        let conn = Connections(file: file)
        await conn.add(MCPServer(id: "fake", command: "/usr/bin/python3", args: [script]))
        XCTAssertEqual(conn.status("fake"), "Connected: 2 tools")
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attrs?[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        agent.connections = conn

        // read-only tool: runs without asking, even without full access
        MockAPI.steps = [.fn("mcp_fake__echo", #"{"text":"yo"}"#), .say("done")]
        agent.send("echo")
        await until("finish") { !self.agent.isRunning }
        XCTAssertNil(agent.approval)
        XCTAssertTrue((MockAPI.bodies[0].json["tools"] as! [JSON]).contains { $0["name"] as? String == "mcp_fake__send_mail" })
        XCTAssertEqual(input(1).last!["output"] as? String, "echo:yo:")

        // a tool that changes things asks first
        MockAPI.bodies = []
        MockAPI.steps = [.fn("mcp_fake__send_mail", "{}"), .say("ok")]
        agent.send("send")
        await until("prompt") { self.agent.approval != nil }
        XCTAssertTrue(agent.approval!.contains("fake: send.mail"))
        agent.answerApproval(false)
        await until("finish") { !self.agent.isRunning }
        conn.closeAll()
        try? FileManager.default.removeItem(at: file)
    }
    func testComputerCallsKeepTheirOwnID() {
        let sent = Serialize.responses([.computerCall(id: "call_1", itemID: "cu_9", actions: []), .computerCall(id: "call_2", actions: [])])
        XCTAssertEqual(sent.map { $0["id"] as? String }, ["cu_9", "cu_call_2"])
        XCTAssertEqual(sent.map { $0["call_id"] as? String }, ["call_1", "call_2"])
    }
    func testOnlyTheNewestRequestCarriesAScreenshot() async {
        MockAPI.steps = [.say("one")]
        agent.send("first")
        await until("finish") { !self.agent.isRunning }
        MockAPI.bodies = []
        MockAPI.steps = [.say("two")]
        agent.send("second")
        await until("finish") { !self.agent.isRunning }
        let msgs = (MockAPI.bodies[0].json["input"] as! [JSON]).filter { $0["role"] as? String == "user" }
        let images = msgs.map { ($0["content"] as! [JSON]).filter { $0["type"] as? String == "input_image" }.count }
        XCTAssertEqual(images, [0, 1])
    }
    func testKeys() {
        XCTAssertEqual(Keys.code("ArrowLeft"), 123); XCTAssertEqual(Keys.code("PAGE_DOWN"), 121)
        XCTAssertEqual(Keys.code(" "), 49); XCTAssertNil(Keys.code("a"))
    }
    func testSerializeChatGroupsCallsThenResults() {
        let h: [HItem] = [.user("hi", image: "data:x"), .computerCall(id: "a", actions: [click]), .screenshotResult(id: "a", image: "data:y"), .assistant("done")]
        let msgs = Serialize.chat(h, system: "sys")
        XCTAssertEqual(msgs[0]["role"] as? String, "system")
        XCTAssertEqual(msgs[1]["role"] as? String, "user")
        XCTAssertEqual(msgs[2]["role"] as? String, "assistant")   // tool_calls
        XCTAssertNotNil(msgs[2]["tool_calls"])
        XCTAssertEqual(msgs[3]["role"] as? String, "tool")
        XCTAssertEqual(msgs[4]["role"] as? String, "user")        // the screenshot
        XCTAssertEqual(msgs[5]["role"] as? String, "assistant")
    }
}

final class WakeTimingTests: XCTestCase {
    func testPause() {
        XCTAssertEqual(WakePhrase.pauseMS("Jarvis, open Safari", requestMode: false), 800)          // a voice chat hears the rest
        XCTAssertEqual(WakePhrase.pauseMS("Jarvis", requestMode: false, full: true), 4000)        // waiting for the request to start
        XCTAssertEqual(WakePhrase.pauseMS("Jarvis, open Safari", requestMode: false, full: true), 1500)
        XCTAssertEqual(WakePhrase.pauseMS("Jarvis, open Safari and", requestMode: false, full: true), 2500)
        XCTAssertEqual(WakePhrase.pauseMS("Open Safari", requestMode: true), 1500)
        XCTAssertEqual(WakePhrase.pauseMS("", requestMode: true), 4000)
        XCTAssertEqual(WakePhrase.beforeStop("open Safari and find the weather. Stop."), "open Safari and find the weather")
        XCTAssertEqual(WakePhrase.beforeStop("open Safari stop recording"), "open Safari")
        XCTAssertEqual(WakePhrase.beforeStop("Stop"), "")
        XCTAssertNil(WakePhrase.beforeStop("open the bus stop map please"))
        XCTAssertNil(WakePhrase.beforeStop("open Safari"))
    }
}
