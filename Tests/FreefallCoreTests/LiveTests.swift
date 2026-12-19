import XCTest
@testable import FreefallCore

final class FakeSocket: LiveSocket {
    var sent: [JSON] = []
    var raw: [String] = []
    var closed = false
    func send(_ t: String) { raw.append(t); sent.append(try! JSONSerialization.jsonObject(with: Data(t.utf8)) as! JSON) }
    func receive() async throws -> String { try await Task.sleep(for: .seconds(60)); return "{}" }
    func close() { closed = true }
    func count(_ t: String) -> Int { sent.filter { $0["type"] as? String == t }.count }
}
@MainActor final class FakeSpeaker: LiveSpeaker {
    var played: [String] = [], playing: (item: String, ms: Int)?
    func play(_ p: Data, item: String) { played.append(item); playing = (item, 250) }
    func interrupt() -> (item: String, ms: Int)? { defer { playing = nil }; return playing }
}

@MainActor final class LiveTests: XCTestCase {
    let live = LiveConversation(), socket = FakeSocket(), speaker = FakeSpeaker()
    var tasks: [String] = [], stops = 0

    override func setUp() async throws {
        live.onTask = { [unowned self] in tasks.append($0) }
        live.onStop = { [unowned self] in stops += 1 }
        live.start(socket: socket, speaker: speaker, model: "gpt-realtime-2.1-mini", voice: "marin", custom: "")
    }
    func ready() { live.handle(["type": "session.updated"]) }
    func audio(_ item: String) { live.handle(["type": "response.output_audio.delta", "item_id": item, "delta": "AAAA"]) }

    /// OpenAI rejects numbers with more than 16 decimal places (0.7 must not go out as 0.69999999999999996).
    func testVoiceLockAnswersOnlyTheOwner() async {
        var checked: [Int] = [], strangers = 0
        var ownerNext = false
        live.speakerCheck = { clip in checked.append(clip.count); return ownerNext }
        live.onStranger = { strangers += 1 }
        let socket = FakeSocket()
        live.start(socket: socket, speaker: speaker, model: "gpt-realtime-2.1-mini", voice: "marin", custom: "")
        let cfg = (socket.sent.last!["session"] as! JSON)
        let td = ((cfg["audio"] as! JSON)["input"] as! JSON)["turn_detection"] as! JSON
        XCTAssertEqual(td["create_response"] as? Bool, false)
        XCTAssertEqual(td["interrupt_response"] as? Bool, false)
        ready()
        live.hear(Data(count: 48 * 3000))                  // 3 s of audio
        audio("reply1")                                    // it's talking…
        // a stranger speaks from 1.0 s to 2.0 s: the reply keeps playing, their words are dropped
        live.handle(["type": "input_audio_buffer.speech_started", "audio_start_ms": 1000])
        XCTAssertEqual(speaker.playing?.item, "reply1")
        live.handle(["type": "input_audio_buffer.speech_stopped", "audio_end_ms": 2000])
        live.handle(["type": "input_audio_buffer.committed", "item_id": "u1"])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(checked, [96_000])   // a 1 s turn is short, so it includes what came before (all 2 s there is)
        XCTAssertEqual(socket.sent.last?["item_id"] as? String, "u1")
        XCTAssertEqual(socket.sent.last?["type"] as? String, "conversation.item.delete")
        XCTAssertEqual(strangers, 1)
        live.handle(["type": "conversation.item.input_audio_transcription.completed", "item_id": "u1", "transcript": "stop"])
        XCTAssertEqual(stops, 0)                            // a stranger can't stop it either

        // the owner speaks: the reply is cut and a new one requested
        ownerNext = true
        live.handle(["type": "input_audio_buffer.speech_started", "audio_start_ms": 2000])
        live.handle(["type": "input_audio_buffer.speech_stopped", "audio_end_ms": 3000])
        live.handle(["type": "input_audio_buffer.committed", "item_id": "u2"])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(speaker.playing)
        XCTAssertEqual(socket.count("response.create"), 1)
        live.handle(["type": "conversation.item.input_audio_transcription.completed", "item_id": "u2", "transcript": "stop"])
        XCTAssertEqual(stops, 1)
    }
    func testEveryTurnCarriesTheLatestScreen() async {
        var looks = 0
        live.look = { looks += 1; return "data:image/jpeg;base64,AAAA" }
        let socket = FakeSocket()
        live.start(socket: socket, speaker: speaker, model: "gpt-realtime-2.1-mini", voice: "marin", custom: "")
        let td = (((socket.sent.last!["session"] as! JSON)["audio"] as! JSON)["input"] as! JSON)["turn_detection"] as! JSON
        XCTAssertEqual(td["create_response"] as? Bool, false)       // it waits for the screen before replying
        ready()
        for (n, item) in ["u1", "u2"].enumerated() {
            live.handle(["type": "input_audio_buffer.speech_started", "audio_start_ms": n * 1000])
            live.handle(["type": "input_audio_buffer.speech_stopped", "audio_end_ms": n * 1000 + 800])
            live.handle(["type": "input_audio_buffer.committed", "item_id": item])
            try? await Task.sleep(for: .milliseconds(50))
            live.handle(["type": "response.done", "response": ["status": "completed"] as JSON])
        }
        XCTAssertEqual(looks, 2)
        let screens = socket.sent.filter { ($0["item"] as? JSON)?["id"] as? String ?? "" != "" && (($0["item"] as? JSON)?["id"] as! String).hasPrefix("screen") }
        XCTAssertEqual(screens.count, 2)
        let first = (screens[0]["item"] as! JSON)["id"] as! String
        XCTAssertTrue(socket.sent.contains { $0["type"] as? String == "conversation.item.delete" && $0["item_id"] as? String == first })   // old look removed
        let content = (screens[1]["item"] as! JSON)["content"] as! [JSON]
        XCTAssertEqual(content.last?["type"] as? String, "input_image")
        XCTAssertEqual(socket.count("response.create"), 2)
        // the image goes in before the reply is asked for
        let lastImage = socket.sent.lastIndex { ($0["item"] as? JSON)?["id"] as? String == (screens[1]["item"] as! JSON)["id"] as? String }!
        let lastCreate = socket.sent.lastIndex { $0["type"] as? String == "response.create" }!
        XCTAssertLessThan(lastImage, lastCreate)
    }
    func testSessionNumbersAreSentExactly() {
        let update = socket.raw.first { $0.contains("session.update") }!
        print("SESSION_UPDATE_RAW:", update)
        XCTAssertTrue(update.contains("\"retention_ratio\":0.7"), update)
        XCTAssertNil(update.range(of: #"\d\.\d{17,}"#, options: .regularExpression), update)
    }
    func testNoAudioBeforeReady() {
        live.hear(Data([1, 2])); XCTAssertEqual(socket.count("input_audio_buffer.append"), 0)
        ready(); XCTAssertEqual(socket.count("input_audio_buffer.append"), 1)   // what was said while connecting isn't lost
        live.hear(Data([1, 2])); XCTAssertEqual(socket.count("input_audio_buffer.append"), 2)
    }
    func testToolCallRunsTaskAndIsAnswered() {
        ready()
        let item: JSON = ["type": "function_call", "status": "completed", "call_id": "c", "name": "use_mac", "arguments": #"{"instruction":"open Notes"}"#]
        live.handle(["type": "response.output_item.done", "item": item])
        XCTAssertEqual(tasks, ["open Notes"])
        XCTAssertEqual((socket.sent.last!["item"] as! JSON)["call_id"] as? String, "c")
    }
    func testInterruptedToolCallIsIgnored() {
        ready()
        live.handle(["type": "response.output_item.done", "item": ["type": "function_call", "status": "incomplete", "name": "use_mac", "arguments": "{\"instr"] as JSON])
        XCTAssertEqual(tasks, [])
    }
    func testTalkingOverTheReplyCutsIt() {
        ready(); audio("a")
        live.handle(["type": "input_audio_buffer.speech_started"])
        let t = socket.sent.last!
        XCTAssertEqual(t["type"] as? String, "conversation.item.truncate")
        XCTAssertEqual(t["audio_end_ms"] as? Int, 250)
        audio("a"); XCTAssertEqual(speaker.played, ["a"])
        audio("b"); XCTAssertEqual(speaker.played, ["a", "b"])
    }
    func testNewsWaitsForAGap() {
        ready()
        live.handle(["type": "response.created"])
        live.tell("done")
        XCTAssertEqual(socket.count("response.create"), 0)
        live.handle(["type": "input_audio_buffer.speech_started"])
        live.handle(["type": "response.done", "response": ["status": "cancelled"] as JSON])
        XCTAssertEqual(socket.count("response.create"), 0)
        live.handle(["type": "input_audio_buffer.speech_stopped"])
        live.handle(["type": "response.created"])   // the server's own reply covers the news
        live.handle(["type": "response.done", "response": ["status": "completed"] as JSON])
        XCTAssertEqual(socket.count("response.create"), 0)
        live.tell("more")
        XCTAssertEqual(socket.count("response.create"), 1)
    }
    func testWakePhrase() {
        XCTAssertEqual(WakePhrase.match("Hey Jarvis, open Notes."), "open Notes")
        XCTAssertEqual(WakePhrase.match("jarvis"), "")
        XCTAssertNil(WakePhrase.match("the service is down"))
    }
    func testWordsAfterTheNameAreSentFirst() async {
        let s = FakeSocket()
        live.start(socket: s, speaker: speaker, model: "gpt-realtime-2.1-mini", voice: "marin", custom: "", firstWords: "open Notes")
        ready()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue("\(s.sent)".contains("open Notes"))
        XCTAssertEqual(s.count("response.create"), 1)
        ready(); XCTAssertEqual(s.count("response.create"), 1)
    }
    func testSpokenStop() {
        ready()
        live.handle(["type": "conversation.item.input_audio_transcription.completed", "transcript": "Stop."])
        live.handle(["type": "conversation.item.input_audio_transcription.completed", "transcript": "Don't stop now"])
        XCTAssertEqual(stops, 1)
    }
    func testStartErrorEndsSession() {
        live.handle(["type": "error", "error": ["message": "nope"]])
        XCTAssertEqual(live.state, .off); XCTAssertEqual(live.problem, "nope"); XCTAssertTrue(socket.closed)
    }
    func testVoiceCost() {
        let u: JSON = ["input_token_details": ["audio_tokens": 1000, "text_tokens": 1000, "cached_tokens_details": ["audio_tokens": 500, "text_tokens": 0]] as JSON,
                       "output_token_details": ["audio_tokens": 1000, "text_tokens": 0]]
        XCTAssertEqual(VoiceModel.all[0].cost(u), (500 * 10 + 500 * 0.3 + 1000 * 0.6 + 1000 * 20) / 1e6, accuracy: 1e-9)
    }
}
