import CommonCrypto
import CryptoKit
import SQLite3
import XCTest
@testable import BrowserCore

/// 보낸 글을 모아 두고, 시험이 응답·이벤트를 넣어 주는 가짜 통로
final class FakeTransport: CDPTransport {
    var onMessage: ((String) -> Void)?
    var onClose: ((Error?) -> Void)?
    private let lock = NSLock()
    private var _sent: [[String: Any]] = []
    var sent: [[String: Any]] { lock.locked { _sent } }

    func send(_ text: String) {
        let message = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        lock.locked { _sent.append(message) }
    }
    func close() { onClose?(nil) }

    func reply(_ id: Int, _ result: [String: Any]) { push(["id": id, "result": result]) }
    func push(_ message: [String: Any]) {
        onMessage?(String(data: try! JSONSerialization.data(withJSONObject: message), encoding: .utf8)!)
    }
    /// 보낸 요청이 n 개가 될 때까지 기다린다
    func waitSent(_ n: Int) async {
        for _ in 0..<200 where sent.count < n { try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}

final class CDPClientTests: XCTestCase {
    func testRequestsArePairedWithResponsesById() async throws {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        async let a = client.send("Target.getTargets")
        async let b = client.send("Page.enable", sessionId: "S1")
        await t.waitSent(2)
        let ids = t.sent.map { $0["id"] as! Int }
        XCTAssertEqual(t.sent.first(where: { $0["method"] as? String == "Page.enable" })?["sessionId"] as? String, "S1")
        // 거꾸로 답해도 짝이 맞는다
        let enable = t.sent.first(where: { $0["method"] as? String == "Page.enable" })!["id"] as! Int
        t.reply(enable, ["ok": true])
        t.reply(ids.first(where: { $0 != enable })!, ["targetInfos": []])
        let (ra, rb) = try await (a, b)
        XCTAssertNotNil(ra["targetInfos"])
        XCTAssertEqual(rb["ok"] as? Bool, true)
    }

    func testProtocolErrorAndClose() async {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        async let failing = client.send("Nope.method")
        async let waiting = client.send("Page.enable")
        await t.waitSent(2)
        let nope = t.sent.first(where: { $0["method"] as? String == "Nope.method" })!["id"] as! Int
        t.push(["id": nope, "error": ["message": "not found"]])
        do { _ = try await failing; XCTFail() } catch { XCTAssertEqual(error as? CDPError, .protocolError("not found")) }
        t.close()
        do { _ = try await waiting; XCTFail() } catch { XCTAssertEqual(error as? CDPError, .closed) }
        do { _ = try await client.send("After.close"); XCTFail() } catch { XCTAssertEqual(error as? CDPError, .closed) }
    }

    func testTimeout() async {
        let client = CDPClient(transport: FakeTransport())
        do { _ = try await client.send("Slow.call", timeout: 0.05); XCTFail() } catch {
            XCTAssertEqual(error as? CDPError, .timeout("Slow.call"))
        }
    }

    func testPostKeepsCallOrder() {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        for i in 0..<50 { client.post("Input.insertText", ["text": "\(i)"], sessionId: "S") }
        XCTAssertEqual(t.sent.compactMap { ($0["params"] as? [String: Any])?["text"] as? String }, (0..<50).map(String.init))
        t.reply(t.sent[0]["id"] as! Int, [:]) // 짝 없는 응답은 조용히 버린다
    }

    func testEventsCarryTheirSession() {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        var got: CDPEvent?
        client.onEvent = { got = $0 }
        t.push(["method": "Target.targetCreated", "params": ["targetInfo": ["type": "page"]], "sessionId": "S9"])
        XCTAssertEqual(got?.method, "Target.targetCreated")
        XCTAssertEqual(got?.sessionId, "S9")
    }
}

final class ScreencastTests: XCTestCase {
    func frameEvent(session: String, ack: Int) -> CDPEvent {
        CDPEvent(method: "Page.screencastFrame", params: [
            "data": Data([0xFF, 0xD8, 0xFF]).base64EncodedString(), "sessionId": ack,
            "metadata": ["deviceWidth": 1280, "deviceHeight": 800, "timestamp": 1.5],
        ], sessionId: session)
    }

    func testShowAttachesStartsAndAcksOnlyItsOwnFrames() async throws {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        let stream = ScreencastStream(client: client)
        var frames: [ScreencastFrame] = []
        stream.onFrame = { frames.append($0) }
        let showing = Task { try await stream.show(target: "T1") }
        await t.waitSent(1)
        t.reply(t.sent[0]["id"] as! Int, ["sessionId": "S1"])
        await t.waitSent(2)
        t.reply(t.sent[1]["id"] as! Int, [:]) // Page.enable
        await t.waitSent(3)
        XCTAssertEqual(t.sent[2]["method"] as? String, "Page.startScreencast")
        XCTAssertEqual((t.sent[2]["params"] as? [String: Any])?["format"] as? String, "jpeg")
        t.reply(t.sent[2]["id"] as! Int, [:])
        try await showing.value

        XCTAssertFalse(stream.handle(frameEvent(session: "OTHER", ack: 1)))
        XCTAssertTrue(stream.handle(frameEvent(session: "S1", ack: 7)))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].viewport, CGSize(width: 1280, height: 800))
        await t.waitSent(4)
        let ack = t.sent[3]
        XCTAssertEqual(ack["method"] as? String, "Page.screencastFrameAck")
        XCTAssertEqual((ack["params"] as? [String: Any])?["sessionId"] as? Int, 7) // 정수 ack id
        XCTAssertEqual(ack["sessionId"] as? String, "S1") // 문자열 CDP session
    }
}

/// 요청에 바로 답하는 가짜 통로: attachToTarget 은 탭마다 연결 이름(S-<탭>)을, `silent` 탭의 Page.enable 에는 답하지 않는다(멈춘 렌더러)
final class AutoTransport: CDPTransport {
    var onMessage: ((String) -> Void)?
    var onClose: ((Error?) -> Void)?
    var silent: Set<String> = []
    /// 같은 탭에 다시 붙으면 다른 연결 이름("S-T1#2")을 준다
    var uniqueSessions = false
    private var attaches: [String: Int] = [:]
    /// 답을 보내기 직전에 부른다(method, sessionId) — 응답 전에 알림이 끼어드는 경우를 만든다
    var beforeReply: ((String, String) -> Void)?
    private let lock = NSLock()
    private var _sent: [[String: Any]] = []
    var sent: [[String: Any]] { lock.locked { _sent } }
    func methods(_ name: String) -> [[String: Any]] { sent.filter { $0["method"] as? String == name } }

    func send(_ text: String) {
        let message = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        lock.locked { _sent.append(message) }
        let method = message["method"] as? String ?? ""
        let session = message["sessionId"] as? String ?? ""
        var result: [String: Any] = [:]
        if method == "Target.attachToTarget", let target = (message["params"] as? [String: Any])?["targetId"] as? String {
            let n = lock.locked { () -> Int in attaches[target, default: 0] += 1; return attaches[target]! }
            result = ["sessionId": "S-" + target + (uniqueSessions && n > 1 ? "#\(n)" : "")]
        }
        if method == "Page.enable", silent.contains(String(session.dropFirst(2).split(separator: "#").first ?? "")) { return }
        beforeReply?(method, session)
        let reply: [String: Any] = ["id": message["id"]!, "result": result]
        DispatchQueue.global().async { self.push(reply) }
    }
    func close() { onClose?(nil) }
    func push(_ message: [String: Any]) {
        onMessage?(String(data: try! JSONSerialization.data(withJSONObject: message), encoding: .utf8)!)
    }
}

final class ScreencastDialogTests: XCTestCase {
    func dialogEvent(_ session: String, type: String = "confirm", message: String = "발송할까요?") -> CDPEvent {
        CDPEvent(method: "Page.javascriptDialogOpening", params: ["type": type, "message": message, "url": "http://x/", "defaultPrompt": ""],
                 sessionId: session)
    }
    func closedEvent(_ session: String) -> CDPEvent {
        CDPEvent(method: "Page.javascriptDialogClosed", params: ["result": false], sessionId: session)
    }
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// 모두 보기 ↔ 크게 보기: 같은 연결에서 그림만 새 크기로 다시 받는다(다시 붙으면 떠 있는 대화상자에 답할 연결이 사라진다)
    func testChangingSettingsRestartsTheScreencastOnTheSameSession() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t), settings: .overview)
        try await stream.show(target: "T1")
        XCTAssertTrue(stream.handle(dialogEvent("S-T1")))
        stream.update(settings: .overview) // 같으면 아무것도 보내지 않는다
        XCTAssertEqual(t.methods("Page.startScreencast").count, 1)
        stream.update(settings: ScreencastSettings(quality: 85, maxWidth: 2560, maxHeight: 1600))
        await until { t.methods("Page.startScreencast").count == 2 }
        let starts = t.methods("Page.startScreencast").compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(starts.map { $0["maxWidth"] as? Int }, [800, 2560])
        XCTAssertEqual(starts.map { $0["everyNthFrame"] as? Int }, [2, 1])
        XCTAssertEqual(t.methods("Page.stopScreencast").count, 1)
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 1)
        XCTAssertTrue(t.methods("Target.detachFromTarget").isEmpty)
        XCTAssertEqual(stream.currentDialog?.targetId, "T1")
    }

    func testDialogOnShownTabIsAnnouncedAnsweredAndCleared() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        var seen: [PageDialog?] = []
        stream.onDialog = { seen.append($0) }
        try await stream.show(target: "T1")
        XCTAssertTrue(stream.handle(dialogEvent("S-T1")))
        XCTAssertEqual(stream.currentDialog?.message, "발송할까요?")
        XCTAssertEqual(seen.last??.type, "confirm")
        XCTAssertFalse(stream.handle(dialogEvent("S-OTHER"))) // 이 스트림이 붙인 연결이 아니면 모른다

        let shown = try XCTUnwrap(stream.currentDialog)
        await stream.answerDialog(target: "T1", dialogId: shown.id + 1, accept: true) // 다른(새) 대화상자 번호: 보내지 않는다
        XCTAssertTrue(t.methods("Page.handleJavaScriptDialog").isEmpty)
        await stream.answerDialog(target: "T1", dialogId: shown.id, accept: true)
        await stream.answerDialog(target: "T1", dialogId: shown.id, accept: false) // 두 번째 누름은 버린다
        XCTAssertEqual(t.methods("Page.handleJavaScriptDialog").count, 1)
        let answer = t.methods("Page.handleJavaScriptDialog").first
        XCTAssertEqual(answer?["sessionId"] as? String, "S-T1")
        XCTAssertEqual((answer?["params"] as? [String: Any])?["accept"] as? Bool, true)
        // 대화상자가 떠 있는 동안은 계산을 보내지 않는다(답이 오지 않아 시간 초과까지 기다리게 된다)
        XCTAssertTrue(stream.isBlocked)
        let value = await stream.evaluate("1")
        XCTAssertNil(value)
        XCTAssertTrue(t.methods("Runtime.evaluate").isEmpty)
        XCTAssertTrue(stream.handle(closedEvent("S-T1")))
        XCTAssertNil(stream.currentDialog)
        XCTAssertFalse(stream.isBlocked)
        XCTAssertEqual(seen.count, 3) // 처음 붙을 때(nil) · 뜸 · 닫힘
        XCTAssertNil(seen.last!)
    }

    func testLeavingATabWithADialogKeepsItsSessionAndComingBackReusesIt() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        var seen: [PageDialog?] = []
        stream.onDialog = { seen.append($0) }
        try await stream.show(target: "T1")
        _ = stream.handle(dialogEvent("S-T1"))
        try await stream.show(target: "T2")
        // 떼지 않고 screencast 만 멈춘다 — 떼면 그 대화상자는 아무도 닫지 못한다
        XCTAssertTrue(t.methods("Target.detachFromTarget").isEmpty)
        XCTAssertEqual(t.methods("Page.stopScreencast").map { $0["sessionId"] as? String }, ["S-T1"])
        XCTAssertNil(stream.currentDialog)
        XCTAssertNil(seen.last!)
        XCTAssertEqual(seen.count, 4) // 처음(nil) · 뜸 · 떠날 때 바로 걷음(nil) · T2 를 보기 시작(nil)

        try await stream.show(target: "T1")
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 2) // T1·T2 한 번씩, 돌아올 때는 다시 붙지 않는다
        XCTAssertEqual(t.methods("Page.enable").count, 2)
        XCTAssertEqual(stream.currentDialog?.message, "발송할까요?")
        XCTAssertEqual(seen.last??.targetId, "T1")
        let kept1 = try XCTUnwrap(stream.currentDialog?.id)
        // T2 는 대화상자가 없으니 떼었다
        XCTAssertEqual(t.methods("Target.detachFromTarget").map { ($0["params"] as? [String: Any])?["sessionId"] as? String }, ["S-T2"])

        // 답은 사람이 본 대화상자의 탭으로만: 보는 탭이 T2 로 바뀐 뒤 T1 의 답은 T1 의 남겨 둔 연결로, 대화상자 없는 T2 에는 보내지 않는다
        try await stream.show(target: "T2")
        await stream.answerDialog(target: "T2", dialogId: kept1, accept: true)
        XCTAssertTrue(t.methods("Page.handleJavaScriptDialog").isEmpty)
        await stream.answerDialog(target: "T1", dialogId: kept1, accept: false)
        XCTAssertEqual(t.methods("Page.handleJavaScriptDialog").map { $0["sessionId"] as? String }, ["S-T1"])
        // 칸이 잠깐 가려져도(그림만 멈춤) 연결은 그대로 둔다
        XCTAssertTrue(stream.hasPendingDialogs)
        let stops = t.methods("Page.stopScreencast").count
        stream.suspendFrames()
        XCTAssertEqual(t.methods("Page.stopScreencast").count, stops + 1)
        XCTAssertEqual(t.methods("Target.detachFromTarget").count, 1)
        stream.resumeFrames()
        XCTAssertEqual(t.methods("Page.startScreencast").last?["sessionId"] as? String, "S-T2")
        // 남겨 둔 탭의 대화상자가 다른 쪽에서 닫히면 그 연결을 뗀다
        XCTAssertTrue(stream.handle(closedEvent("S-T1")))
        await until { t.methods("Target.detachFromTarget").count == 2 }
        XCTAssertEqual(t.methods("Target.detachFromTarget").last.flatMap { ($0["params"] as? [String: Any])?["sessionId"] as? String }, "S-T1")
    }

    func testADialogOpeningWhileLeavingTheTabKeepsItsSession() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "T1")
        // 떠나며 screencast 를 멈추는 사이에 대화상자 알림이 온다
        t.beforeReply = { method, session in
            if method == "Page.stopScreencast", session == "S-T1" { _ = stream.handle(self.dialogEvent("S-T1")) }
        }
        try await stream.show(target: "T2")
        XCTAssertTrue(t.methods("Target.detachFromTarget").isEmpty) // 떼지 않고 남겨 둔다
        t.beforeReply = nil
        try await stream.show(target: "T1")
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 2) // 돌아올 때 그 연결을 다시 쓴다
        XCTAssertEqual(stream.currentDialog?.targetId, "T1")
    }

    func testComingBackWhileTheTabIsStillBeingLeftReusesItsSession() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "T1")
        // T1 을 떠나며 screencast 를 멈추는 사이 대화상자가 뜨고, 멈춤의 답이 오기 전에 T1 으로 돌아온다
        let back = DispatchSemaphore(value: 0)
        t.beforeReply = { method, session in
            guard method == "Page.stopScreencast", session == "S-T1" else { return }
            t.beforeReply = nil
            _ = stream.handle(self.dialogEvent("S-T1"))
            Task { try? await stream.show(target: "T1"); back.signal() }
            XCTAssertEqual(back.wait(timeout: .now() + 2), .success)
        }
        try await stream.show(target: "T2")
        await until { t.methods("Target.detachFromTarget").count == 1 }
        // 대화상자를 가진 연결을 그대로 다시 쓴다: T1 에 새로 붙지 않고 S-T1 을 떼지 않는다(늦게 붙은 T2 만 뗀다)
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 2)
        XCTAssertEqual(t.methods("Target.detachFromTarget").map { ($0["params"] as? [String: Any])?["sessionId"] as? String }, ["S-T2"])
        XCTAssertEqual(stream.currentDialog?.targetId, "T1")
        XCTAssertEqual(t.methods("Page.startScreencast").last?["sessionId"] as? String, "S-T1")
        await stream.answerDialog(target: "T1", dialogId: try XCTUnwrap(stream.currentDialog?.id), accept: true)
        XCTAssertEqual(t.methods("Page.handleJavaScriptDialog").map { $0["sessionId"] as? String }, ["S-T1"])
    }

    func testComingBackBeforeATabFinishedEnablingAttachesAgain() async throws {
        let t = AutoTransport()
        t.uniqueSessions = true
        t.silent = ["T1"]
        let stream = ScreencastStream(client: CDPClient(transport: t), enableTimeout: 0.3, probeInterval: 60)
        let first = Task { try? await stream.show(target: "T1") }
        await until { !t.methods("Page.enable").isEmpty }
        // 켜는 중에 떠났다가, 떼기가 끝나기 전에 돌아온다: 그 연결은 응답하는지 모르니 다시 쓰지 않고 새로 붙어 잰다
        let back = DispatchSemaphore(value: 0)
        t.beforeReply = { method, session in
            guard method == "Page.stopScreencast", session == "S-T1" else { return }
            t.beforeReply = nil
            Task { try? await stream.show(target: "T1"); back.signal() }
            XCTAssertEqual(back.wait(timeout: .now() + 3), .success)
        }
        try await stream.show(target: "T2")
        await first.value
        XCTAssertEqual(t.methods("Target.attachToTarget").filter { ($0["params"] as? [String: Any])?["targetId"] as? String == "T1" }.count, 2)
        XCTAssertEqual(stream.currentTarget, "T1")
        XCTAssertTrue(stream.isUnresponsive) // 새 연결이 응답 없음을 잰다
        await until { t.methods("Target.detachFromTarget").count == 2 }
        XCTAssertEqual(Set(t.methods("Target.detachFromTarget").compactMap { ($0["params"] as? [String: Any])?["sessionId"] as? String }), ["S-T1", "S-T2"])
    }

    func testAReusedSessionIsNotDetachedWhileThePreviousOneIsStillBeingLeft() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "A")
        // A → B 로 떠나며 A 를 멈추는 사이: C 를 거쳐 다시 A 로 온다. A 로 오는 show 가 C 를 떼는 동안 A 의 멈춤이 끝난다
        let done = DispatchSemaphore(value: 0)
        t.beforeReply = { method, session in
            guard method == "Page.stopScreencast", session == "S-A" else { return }
            t.beforeReply = { method, session in
                guard method == "Page.stopScreencast", session == "S-C" else { return }
                t.beforeReply = nil
                // C 를 멈추는 중(A 로 오는 show 가 기다림): 여기서 A 의 첫 멈춤의 답이 가도록 놓아준다
                done.signal()
                Thread.sleep(forTimeInterval: 0.2)
            }
            Task {
                try? await stream.show(target: "C")
                try? await stream.show(target: "A")
            }
            _ = done.wait(timeout: .now() + 3)
        }
        try await stream.show(target: "B")
        await until { stream.currentTarget == "A" && t.methods("Page.startScreencast").last?["sessionId"] as? String == "S-A" }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(stream.currentTarget, "A")
        XCTAssertFalse(t.methods("Target.detachFromTarget").contains { ($0["params"] as? [String: Any])?["sessionId"] as? String == "S-A" })
        XCTAssertEqual(t.methods("Target.attachToTarget").filter { ($0["params"] as? [String: Any])?["targetId"] as? String == "A" }.count, 1)
    }

    func testComingBackWhileAKeptSessionIsBeingDetachedReusesIt() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "T1")
        _ = stream.handle(dialogEvent("S-T1"))
        try await stream.show(target: "T2")
        // 남겨 둔 T1 의 대화상자가 닫혀 떼려고 멈추는 사이: 새 대화상자가 뜨고, 그 답이 오기 전에 T1 으로 돌아온다
        let back = DispatchSemaphore(value: 0)
        t.beforeReply = { method, session in
            guard method == "Page.stopScreencast", session == "S-T1" else { return }
            t.beforeReply = nil
            _ = stream.handle(self.dialogEvent("S-T1", message: "또?"))
            Task { try? await stream.show(target: "T1"); back.signal() }
            XCTAssertEqual(back.wait(timeout: .now() + 2), .success)
        }
        XCTAssertTrue(stream.handle(closedEvent("S-T1")))
        await until { stream.currentTarget == "T1" && stream.currentDialog?.message == "또?" }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 2) // T1 에 다시 붙지 않는다
        XCTAssertFalse(t.methods("Target.detachFromTarget").contains { ($0["params"] as? [String: Any])?["sessionId"] as? String == "S-T1" })
        XCTAssertEqual(stream.currentDialog?.message, "또?")
    }

    func testANewDialogRightAfterAKeptOneClosesKeepsTheSession() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "T1")
        _ = stream.handle(dialogEvent("S-T1"))
        try await stream.show(target: "T2")
        // 남겨 둔 T1 의 대화상자가 닫히자마자 페이지가 또 띄운다(떼려고 screencast 를 멈추는 사이)
        t.beforeReply = { method, session in
            if method == "Page.stopScreencast", session == "S-T1" { _ = stream.handle(self.dialogEvent("S-T1", message: "또?")) }
        }
        XCTAssertTrue(stream.handle(closedEvent("S-T1")))
        await until { t.methods("Page.stopScreencast").filter { $0["sessionId"] as? String == "S-T1" }.count >= 2 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(t.methods("Target.detachFromTarget").contains { ($0["params"] as? [String: Any])?["sessionId"] as? String == "S-T1" })
        t.beforeReply = nil
        try await stream.show(target: "T1")
        XCTAssertEqual(stream.currentDialog?.message, "또?")
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 2)
    }

    func testDialogIdsDoNotRepeatAcrossStreams() async throws {
        var ids: [Int] = []
        for _ in 0..<2 {
            let stream = ScreencastStream(client: CDPClient(transport: AutoTransport()))
            try await stream.show(target: "T1")
            _ = stream.handle(dialogEvent("S-T1"))
            ids.append(try XCTUnwrap(stream.currentDialog?.id))
        }
        XCTAssertNotEqual(ids[0], ids[1])
    }

    func testAClosedTabForgetsItsDialogAndKeptSession() async throws {
        let t = AutoTransport()
        let stream = ScreencastStream(client: CDPClient(transport: t))
        try await stream.show(target: "T1")
        _ = stream.handle(dialogEvent("S-T1"))
        try await stream.show(target: "T2") // T1 의 연결은 남겨 둔다
        XCTAssertTrue(stream.hasPendingDialogs)
        // 칩으로 T1 을 닫았다: 대화상자 닫힘 알림 없이 사라진다
        XCTAssertFalse(stream.handle(CDPEvent(method: "Target.detachedFromTarget", params: ["sessionId": "S-T1", "targetId": "T1"], sessionId: nil)))
        XCTAssertFalse(stream.handle(CDPEvent(method: "Target.targetDestroyed", params: ["targetId": "T1"], sessionId: nil)))
        XCTAssertFalse(stream.hasPendingDialogs)
        XCTAssertFalse(stream.handle(dialogEvent("S-T1"))) // 잊은 연결
        // 보는 탭이 닫혀도 카드를 걷는다
        var seen: [PageDialog?] = []
        stream.onDialog = { seen.append($0) }
        _ = stream.handle(dialogEvent("S-T2"))
        _ = stream.handle(CDPEvent(method: "Target.targetDestroyed", params: ["targetId": "T2"], sessionId: nil))
        XCTAssertNil(stream.currentDialog)
        XCTAssertEqual(seen.count, 2)
        XCTAssertNil(seen.last!)
    }

    func testAHungTabIsShownAsUnresponsiveWithoutRetryingAndRecovers() async throws {
        let t = AutoTransport()
        t.silent = ["T1"]
        let stream = ScreencastStream(client: CDPClient(transport: t), enableTimeout: 0.05)
        var flags: [Bool] = []
        stream.onUnresponsive = { _, hung in flags.append(hung) }
        try await stream.show(target: "T1") // 실패로 끝나지 않는다
        XCTAssertEqual(stream.currentTarget, "T1")
        XCTAssertTrue(stream.isUnresponsive)
        XCTAssertEqual(flags, [true])
        XCTAssertEqual(t.methods("Page.startScreencast").count, 1) // 브라우저가 주는 그림은 받는다
        try await stream.show(target: "T1") // 같은 탭: 다시 붙지 않는다
        XCTAssertEqual(t.methods("Target.attachToTarget").count, 1)

        // 새로고침: 대화상자가 취소로 닫히고 렌더러가 풀린다
        t.silent = []
        await stream.reload(target: "T2") // 카드의 탭이 보는 탭이 아니면 아무것도 하지 않는다
        XCTAssertTrue(t.methods("Page.reload").isEmpty)
        await stream.reload(target: "T1")
        XCTAssertEqual(t.methods("Page.reload").first?["sessionId"] as? String, "S-T1")
        XCTAssertFalse(stream.isUnresponsive)
        XCTAssertEqual(flags, [true, false])
    }

    func testAnUnresponsiveTabThatRecoversWithoutNavigatingIsNoticedByProbing() async throws {
        let t = AutoTransport()
        t.silent = ["T1"]
        let stream = ScreencastStream(client: CDPClient(transport: t), enableTimeout: 0.05, probeInterval: 0.05)
        var flags: [Bool] = []
        stream.onUnresponsive = { _, hung in flags.append(hung) }
        try await stream.show(target: "T1")
        XCTAssertTrue(stream.isUnresponsive)
        await until { t.methods("Page.enable").count >= 3 } // 막혀 있는 동안 다시 묻는다
        XCTAssertTrue(stream.isUnresponsive)
        t.silent = [] // 오래 돌던 스크립트가 끝났다(이동 없음)
        await until { !stream.isUnresponsive }
        XCTAssertFalse(stream.isUnresponsive)
        XCTAssertEqual(flags, [true, false])
        // 풀리면 그만 묻는다
        let asked = t.methods("Page.enable").count
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(t.methods("Page.enable").count, asked)
    }

    func testAPageEventFromAnUnresponsiveTabMeansItAnswersAgain() async throws {
        let t = AutoTransport()
        t.silent = ["T1"]
        let stream = ScreencastStream(client: CDPClient(transport: t), enableTimeout: 0.05)
        var flags: [Bool] = []
        stream.onUnresponsive = { _, hung in flags.append(hung) }
        try await stream.show(target: "T1")
        // screencast 알림은 브라우저가 보낸다(렌더러가 막혀도 온다): 풀린 것이 아니다
        XCTAssertFalse(stream.handle(CDPEvent(method: "Page.screencastVisibilityChanged", params: ["visible": true], sessionId: "S-T1")))
        XCTAssertTrue(stream.isUnresponsive)
        XCTAssertTrue(stream.isBlocked)
        XCTAssertFalse(stream.handle(CDPEvent(method: "Page.frameStartedLoading", params: [:], sessionId: "S-T1")))
        XCTAssertFalse(stream.isUnresponsive)
        XCTAssertEqual(flags, [true, false])
        // 다른 탭으로 옮기면 그 탭 기준으로 다시 정한다
        t.silent = ["T1"]
        try await stream.show(target: "T2")
        XCTAssertFalse(stream.isUnresponsive)
    }
}

final class ScreencastChoiceTests: XCTestCase {
    func testChoosesWantedThenCurrentThenFirst() {
        XCTAssertEqual(ScreencastStream.choose(wanted: "B", current: "A", open: ["A", "B"]), "B")
        // 기록된 탭이 이미 닫힘 → 보던 탭 유지(떼었다 붙이지 않음)
        XCTAssertEqual(ScreencastStream.choose(wanted: "GONE", current: "A", open: ["A", "B"]), "A")
        // 막 띄워 기록이 없음 → 첫 페이지
        XCTAssertEqual(ScreencastStream.choose(wanted: nil, current: nil, open: ["A", "B"]), "A")
        XCTAssertNil(ScreencastStream.choose(wanted: "X", current: nil, open: []))
    }

    func testStopDuringAttachDetachesTheLateSession() async throws {
        let t = FakeTransport()
        let client = CDPClient(transport: t)
        let stream = ScreencastStream(client: client)
        let showing = Task { try await stream.show(target: "T1") }
        await t.waitSent(1) // attachToTarget 보냄
        await stream.stop() // 응답 전에 멈춤(세대가 바뀜)
        t.reply(t.sent[0]["id"] as! Int, ["sessionId": "LATE"])
        try await showing.value
        await t.waitSent(2)
        // 늦게 온 연결은 설치하지 않고 뗀다: screencast 를 시작하지 않는다
        let methods = t.sent.map { $0["method"] as? String }
        XCTAssertFalse(methods.contains("Page.startScreencast"))
        XCTAssertTrue(methods.contains("Page.stopScreencast"))
        XCTAssertNil(stream.currentTarget)
    }
}

final class ViewportTests: XCTestCase {
    func testLetterboxAndMapping() {
        // 1280×800 페이지를 1000×1000 칸에: 가로에 맞춰 1000×625, 위아래 여백 187.5
        let v = ViewportTransform(bounds: CGSize(width: 1000, height: 1000), viewport: CGSize(width: 1280, height: 800))
        XCTAssertEqual(v.imageRect, CGRect(x: 0, y: 187.5, width: 1000, height: 625))
        XCTAssertNil(v.cssPoint(CGPoint(x: 500, y: 100))) // 여백
        XCTAssertEqual(v.cssPoint(CGPoint(x: 500, y: 500)), CGPoint(x: 640, y: 400)) // 가운데
        XCTAssertEqual(v.cssPoint(CGPoint(x: 0, y: 187.5)), CGPoint(x: 0, y: 0))
    }

    func testEmptySizes() {
        XCTAssertEqual(ViewportTransform(bounds: .zero, viewport: CGSize(width: 10, height: 10)).imageRect, .zero)
        XCTAssertNil(ViewportTransform(bounds: CGSize(width: 10, height: 10), viewport: .zero).cssPoint(.zero))
    }

    func testLatestFrameQueueKeepsOnlyTheNewest() {
        var q = LatestFrameQueue<Int>()
        XCTAssertEqual(q.offer(1), 1) // 바로 처리
        XCTAssertNil(q.offer(2))
        XCTAssertNil(q.offer(3)) // 2 는 버림
        XCTAssertEqual(q.dropped, 1)
        XCTAssertEqual(q.finish(), 3)
        XCTAssertNil(q.finish())
        XCTAssertFalse(q.busy)
        XCTAssertEqual(q.offer(4), 4)
    }
}

final class AbxStatusTests: XCTestCase {
    func testDecodesAbxStatusJSON() throws {
        // abx `status --json` 의 실제 모양
        let json = """
        {"session":"ad-1","running":true,"headless":true,"cdpUrl":"ws://127.0.0.1:5000/devtools/browser/x","control":"switching",
         "handoff":"log in please","tabs":[{"id":"t1","targetId":"AB","url":"https://a","title":"A","active":false},
         {"id":"t2","targetId":"CD","url":"https://b","title":"B","active":true}]}
        """
        let s = try AbxStatus.decode(Data(json.utf8))
        XCTAssertEqual(s.control, .switching)
        XCTAssertEqual(s.activeTab?.targetId, "CD")
        let idle = try AbxStatus.decode(Data(#"{"session":"x","running":false,"headless":null,"cdpUrl":null,"control":"idle","handoff":null,"tabs":[]}"#.utf8))
        XCTAssertNil(idle.activeTab)
        XCTAssertNil(idle.headless)
    }

    func testSessionEnvironment() {
        let s = AbxSession(name: "ad-1", socketDir: "/tmp/s", stateDir: "/tmp/st", profileDir: "/tmp/p")
        XCTAssertEqual(s.environment["ABX_STATE_DIR"], "/tmp/st")
        XCTAssertEqual(s.environment["ABX_SESSION"], "ad-1")
    }
}

final class BrowserInputTests: XCTestCase {
    func testMouseAndDrag() {
        let down = BrowserInput.mouse(.pressed, at: CGPoint(x: 10, y: 20), button: .left, clickCount: 2, modifiers: .shift)
        XCTAssertEqual(down["type"] as? String, "mousePressed")
        XCTAssertEqual(down["buttons"] as? Int, 1)
        XCTAssertEqual(down["clickCount"] as? Int, 2)
        XCTAssertEqual(down["modifiers"] as? Int, 8)
        let drag = BrowserInput.mouse(.moved, at: .zero, button: .left)
        XCTAssertEqual(drag["buttons"] as? Int, 1) // 누른 채 움직임
        XCTAssertEqual(BrowserInput.mouse(.released, at: .zero, button: .left)["buttons"] as? Int, 0)
    }

    func testWheelFlipsSignAndScalesLines() {
        // 트랙패드(정밀)로 내용을 위로 올림(+) = 아래로 스크롤 → CDP delta 는 −
        let precise = BrowserInput.wheel(at: .zero, scrollingDeltaX: 0, scrollingDeltaY: 12, precise: true)
        XCTAssertEqual(precise["deltaY"] as? CGFloat, -12)
        let lines = BrowserInput.wheel(at: .zero, scrollingDeltaX: 0, scrollingDeltaY: -1, precise: false)
        XCTAssertEqual(lines["deltaY"] as? CGFloat, 40)
    }

    func testEditingSelectors() {
        let enter = BrowserInput.command(selector: "insertNewline:")!
        XCTAssertEqual(enter.key, BrowserInput.enter)
        XCTAssertEqual(enter.commands, []) // 폼 제출은 DOM 키로
        let word = BrowserInput.command(selector: "deleteWordBackward:")!
        XCTAssertEqual(word.key, BrowserInput.backspace)
        XCTAssertEqual(word.modifiers, .alt)
        XCTAssertEqual(word.commands, ["deleteWordBackward"])
        let select = BrowserInput.command(selector: "moveWordLeftAndModifySelection:")!
        XCTAssertEqual(select.key, BrowserInput.left)
        XCTAssertEqual(select.modifiers, [.alt, .shift])
        XCTAssertEqual(select.commands, ["moveWordLeftAndModifySelection"])
        XCTAssertNil(BrowserInput.command(selector: "noSuchCommand:"))
        // 페이지·스크롤 키는 Chrome 편집 명령 이름이 달라 키 동작에만 맡긴다
        XCTAssertEqual(BrowserInput.command(selector: "pageUpAndModifySelection:")?.commands, [])
        XCTAssertEqual(BrowserInput.command(selector: "pageUpAndModifySelection:")?.modifiers, .shift)
    }

    func testPressAndCharacters() {
        let events = BrowserInput.press(BrowserInput.enter)
        XCTAssertEqual(events.map { $0["type"] as? String }, ["keyDown", "keyUp"])
        XCTAssertEqual(events[0]["text"] as? String, "\r")
        XCTAssertEqual(BrowserInput.press(BrowserInput.left)[0]["type"] as? String, "rawKeyDown")
        let a = BrowserInput.character("a")!
        XCTAssertEqual(a[0]["text"] as? String, "a")
        XCTAssertEqual(a[0]["windowsVirtualKeyCode"] as? Int, 65)
        XCTAssertNil(BrowserInput.character("한")) // 입력기 글자는 insertText
        // Shift+A: 글자는 "A", Shift 는 그대로, 자리(code)는 KeyA
        let shiftA = BrowserInput.character("A", keyCode: 0, modifiers: .shift)!
        XCTAssertEqual(shiftA[0]["key"] as? String, "A")
        XCTAssertEqual(shiftA[0]["code"] as? String, "KeyA")
        XCTAssertEqual(shiftA[0]["modifiers"] as? Int, 8)
        // 기호: Shift+/ = "?" 는 Slash 자리, VK 191
        let question = BrowserInput.character("?", keyCode: 44, modifiers: .shift)!
        XCTAssertEqual(question[0]["code"] as? String, "Slash")
        XCTAssertEqual(question[0]["windowsVirtualKeyCode"] as? Int, 191)
        XCTAssertNil(BrowserInput.character("ab"))
        let all = BrowserInput.shortcut("selectAll")!
        XCTAssertEqual(all[0]["commands"] as? [String], ["selectAll"])
        XCTAssertEqual(all[0]["modifiers"] as? Int, 4)
    }
}

final class AbxStateReaderTests: XCTestCase {
    private var dir: URL!
    private var session: AbxSession!

    override func setUpWithError() throws {
        // 소켓 경로 한도 때문에 짧은 임시 경로
        dir = URL(fileURLWithPath: "/tmp/abxr-" + UUID().uuidString.prefix(6))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("state"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("profile"), withIntermediateDirectories: true)
        session = AbxSession(name: "s1", socketDir: dir.path, stateDir: dir.appendingPathComponent("state").path,
                             profileDir: dir.appendingPathComponent("profile").path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ name: String, _ text: String, state: Bool = false) throws {
        try text.write(to: (state ? dir.appendingPathComponent("state") : dir).appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// 연결을 받는 유닉스 소켓(엔진 대신)
    private func listen(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        Darwin.listen(fd, 4)
        return fd
    }

    func testNothingRunning() {
        let s = AbxStateReader().status(session)
        XCTAssertFalse(s.running)
        XCTAssertNil(s.cdpUrl)
        XCTAssertEqual(s.control, .idle)
        XCTAssertEqual(s.tabs, [])
    }

    func testRunningWithCdpTabsAndAgentLock() throws {
        let server = listen(dir.appendingPathComponent("s1.sock").path)
        defer { close(server) }
        try write("s1.launch.json", #"{"headed":false,"profileDir":"\#(dir.appendingPathComponent("profile").path)"}"#)
        try "5123\n/devtools/browser/abc\n".write(to: dir.appendingPathComponent("profile/DevToolsActivePort"), atomically: true, encoding: .utf8)
        try write("s1.tabs.json", #"[{"id":"t1","targetId":"T","url":"https://a","title":"A","active":true}]"#, state: true)
        try write("s1.lock.sock", "")
        try write("s1.lock.pid", "\(getpid())")
        let s = AbxStateReader().status(session)
        XCTAssertTrue(s.running)
        XCTAssertEqual(s.headless, true)
        XCTAssertEqual(s.cdpUrl, "ws://127.0.0.1:5123/devtools/browser/abc")
        XCTAssertEqual(s.activeTab?.targetId, "T")
        XCTAssertEqual(s.control, .agent)
    }

    func testRestingBrowserAndLastUse() throws {
        try write("s1.rest.json", #"{"at":1700000000000,"tabs":[{"id":"t1"},{"id":"t2"}],"owners":{}}"#, state: true)
        let s = AbxStateReader().status(session)
        XCTAssertFalse(s.running)
        XCTAssertEqual(s.resting, AbxStatus.Resting(at: 1_700_000_000_000, tabs: 2))
        // 돌고 있으면 남은 기록은 쉬는 중이 아니다
        let server = listen(dir.appendingPathComponent("s1.sock").path)
        defer { close(server) }
        XCTAssertNil(AbxStateReader().status(session).resting)

        XCTAssertNil(AbxStateReader().lastUsed(session))
        try write("s1.launch.json", "{}")
        let old = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: dir.appendingPathComponent("s1.launch.json").path)
        XCTAssertEqual(AbxStateReader().lastUsed(session)!.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        try write("s1.used", "1", state: true) // 엔진을 부를 때마다 abx 가 쓴다
        XCTAssertLessThan(Date().timeIntervalSince(AbxStateReader().lastUsed(session)!), 5)
        // 상태 폴더에 못 쓰는 샌드박스: 소켓 폴더의 .used 도 사용으로 본다
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: (session.stateDir as NSString).appendingPathComponent("s1.used"))
        XCTAssertEqual(AbxStateReader().lastUsed(session)!.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        try write("s1.used", "1")
        XCTAssertLessThan(Date().timeIntervalSince(AbxStateReader().lastUsed(session)!), 5)
    }

    func testStaleFilesAreNotLife() throws {
        try write("s1.sock", "") // 서버 없이 남은 소켓 자리
        try write("s1.lock.sock", "")
        try write("s1.lock.pid", "999999") // 죽은 pid
        let s = AbxStateReader().status(session)
        XCTAssertFalse(s.running)
        XCTAssertEqual(s.control, .idle)
    }

    func testHandoffAndSwitching() throws {
        try write("s1.handoff", "로그인해 주세요", state: true)
        XCTAssertEqual(AbxStateReader().status(session).control, .user)
        XCTAssertEqual(AbxStateReader().status(session).handoff, "로그인해 주세요")
        try write("s1.writer", #"{"pid":\#(getpid()),"token":"x"}"#, state: true) // 아직 동작 중인 writer
        XCTAssertEqual(AbxStateReader().status(session).control, .switching)
    }
}

final class AbxWriterLeaseTests: XCTestCase {
    func testOneHolderAtATimeAndStaleReclaim() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lease-" + UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let first = try XCTUnwrap(AbxWriterLease.acquire(stateDir: dir, session: "s", wait: 0))
        XCTAssertNil(AbxWriterLease.acquire(stateDir: dir, session: "s", wait: 0.1)) // 잡혀 있음
        // abx 가 읽는 모양: {"pid":…,"token":…}
        let data = try XCTUnwrap(FileManager.default.contents(atPath: dir + "/s.writer"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((json["pid"] as? NSNumber)?.int32Value, getpid())
        first.release()
        let second = try XCTUnwrap(AbxWriterLease.acquire(stateDir: dir, session: "s", wait: 0))
        XCTAssertFalse(try String(contentsOfFile: dir + "/s.writer", encoding: .utf8).contains("view"))
        second.release()
        // 그림 크기만 맞추려는 것은 abx 가 기다리는 명령으로 세지 않게 표시한다
        let view = try XCTUnwrap(AbxWriterLease.acquire(stateDir: dir, session: "s", wait: 0, forView: true))
        let marked = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/s.writer"))) as? [String: Any])
        XCTAssertEqual(marked["for"] as? String, "view")
        XCTAssertNotNil(marked["token"])
        view.release()
        // 죽은 주인의 자리는 되찾는다
        try #"{"pid":999999,"token":"dead"}"#.write(toFile: dir + "/s.writer", atomically: true, encoding: .utf8)
        let third = try XCTUnwrap(AbxWriterLease.acquire(stateDir: dir, session: "s", wait: 0))
        third.release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/s.writer"))
    }
}

final class AbxRunnerSkillTests: XCTestCase {
    /// 가짜 abx: `skill` 을 알면 스킬을, 모르면(예전 판) 브라우저를 띄우는 흉내 — 단 ABX_AUTOSTART=0 이면 띄우지 않고 실패
    func fakeAbx(knowsSkill: Bool) throws -> (AbxRunner, launched: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let launched = dir.appendingPathComponent("launched").path
        let script = dir.appendingPathComponent("abx")
        try """
            #!/bin/sh
            if [ "$1" = skill ] && [ \(knowsSkill ? 1 : 0) = 1 ]; then printf -- '---\\nname: abx\\n---\\n# abx'; exit 0; fi
            [ "$ABX_AUTOSTART" = 0 ] && { echo "error: browser is not running"; exit 1; }
            touch "\(launched)"; exit 1
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (AbxRunner(executable: script), launched)
    }

    func testSkillFromNewAbx() throws {
        let (runner, _) = try fakeAbx(knowsSkill: true)
        XCTAssertEqual(try runner.skill(), "---\nname: abx\n---\n# abx")
    }

    func testOldAbxIsAskedWithoutStartingABrowser() throws {
        let (runner, launched) = try fakeAbx(knowsSkill: false)
        XCTAssertNil(try runner.skill())
        XCTAssertFalse(FileManager.default.fileExists(atPath: launched))
    }
}

final class BrowserInstallerTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// 가짜 브라우저 zip: --user-data-dir 에 DevToolsActivePort 를 쓰고 기다리는(떠 있는) 스크립트
    func fakeRelease(writesPort: Bool = true) throws -> BrowserRelease {
        let src = dir.appendingPathComponent("src/browser/bin")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let script = src.appendingPathComponent("chrome")
        try """
            #!/bin/sh
            for a in "$@"; do case "$a" in --user-data-dir=*) d="${a#--user-data-dir=}";; esac; done
            \(writesPort ? "mkdir -p \"$d\"; printf '9222\\n/devtools/browser/x\\n' > \"$d/DevToolsActivePort\"" : "exit 3")
            exec sleep 30
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let zip = dir.appendingPathComponent("browser.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", src.deletingLastPathComponent().path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        return BrowserRelease(version: "1.2.3", url: zip, sha256: try BrowserInstaller.sha256(of: zip), executable: "browser/bin/chrome")
    }

    func testInstallsVerifiesAndMarks() async throws {
        let installer = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: try fakeRelease())
        XCTAssertEqual(installer.state(), .missing)
        try await installer.install()
        XCTAssertEqual(installer.state(), .installed)
        let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: installer.versionDir.appendingPathComponent("abx-browser.json"))) as? [String: String]
        XCTAssertEqual(marker?["executable"], "browser/bin/chrome")
        XCTAssertEqual(marker?["version"], "1.2.3")
        // 임시 파일이 남지 않는다(abx 가 보는 폴더에는 버전 폴더와 잠금 파일만)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installer.dir.path).sorted(), [".install.lock", "1.2.3"])
    }

    func testWrongHashOrBrokenBrowserLeavesNothing() async throws {
        var release = try fakeRelease()
        release.sha256 = String(repeating: "0", count: 64)
        let installer = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: release)
        do { try await installer.install(); XCTFail("hash") } catch let error as BrowserInstaller.InstallError {
            guard case .checksum = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installer.dir.path), [".install.lock"])

        try FileManager.default.removeItem(at: dir.appendingPathComponent("src"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("browser.zip"))
        let broken = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: try fakeRelease(writesPort: false))
        do { try await broken.install(); XCTFail("launch") } catch let error as BrowserInstaller.InstallError {
            guard case .launch = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(broken.state(), .missing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: broken.dir.path), [".install.lock"])
    }

    func testASecondInstallerWaitsItsTurn() async throws {
        let installer = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: try fakeRelease())
        try FileManager.default.createDirectory(at: installer.dir, withIntermediateDirectories: true)
        // 다른 앱이 받는 중(잠금을 쥐고 있음)
        let held = open(installer.dir.appendingPathComponent(".install.lock").path, O_CREAT | O_RDWR, 0o600)
        XCTAssertEqual(flock(held, LOCK_EX), 0)
        do { try await installer.install(); XCTFail("busy") } catch let error as BrowserInstaller.InstallError {
            XCTAssertEqual(error, .busy)
        }
        close(held)
        try await installer.install()
        XCTAssertEqual(installer.state(), .installed)
    }

    func testReplacesABrokenUnverifiedCopy() async throws {
        let installer = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: try fakeRelease())
        let bin = installer.executableURL
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bin.path, contents: Data("#!/bin/sh\nexit 1\n".utf8), attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(installer.state(), .unverified)
        try await installer.install()
        XCTAssertEqual(installer.state(), .installed)
        XCTAssertNotEqual(try String(contentsOf: bin, encoding: .utf8), "#!/bin/sh\nexit 1\n")
    }

    func testAdoptsAnUnverifiedCopyByLaunchingIt() async throws {
        let release = try fakeRelease()
        let installer = BrowserInstaller(dir: dir.appendingPathComponent("browsers"), release: release)
        // 손수 푼 것(표식 없음)
        let bin = installer.executableURL
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: dir.appendingPathComponent("src/browser/bin/chrome"), to: bin)
        XCTAssertEqual(installer.state(), .unverified)
        try await installer.install()
        XCTAssertEqual(installer.state(), .installed)
    }
}

final class ChromeImportTests: XCTestCase {
    var root: URL!
    let key = ChromeImport.deriveKey(password: Data("test-password".utf8))
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Chrome 처럼 암호화(판 24 형식이면 SHA-256(host) 머리 붙임)
    func encrypt(_ value: String, host: String, hashed: Bool = true) -> Data {
        var plain = Data(value.utf8)
        if hashed { plain = Data(SHA256.hash(data: Data(host.utf8))) + plain }
        return Data("v10".utf8) + ChromeImport.aes(plain, key: key, operation: CCOperation(kCCEncrypt))!
    }

    /// 1970 초 → Chrome 시각(1601 부터 마이크로초)
    func chromeTime(_ seconds: Double) -> Int64 { Int64((seconds + 11_644_473_600) * 1_000_000) }

    /// file: 지금 Chrome 은 "Network/Cookies", 96 이전(또는 옮기고 남은 옛 파일)은 "Cookies"
    @discardableResult
    func makeProfile(_ name: String, file: String = "Network/Cookies",
                     rows: [(host: String, name: String, value: Data, plain: String, expires: Double?, partition: String)]) throws -> URL {
        let dir = root.appendingPathComponent(name)
        let dbFile = dir.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: dbFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbFile.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE cookies(creation_utc INTEGER, host_key TEXT, top_frame_site_key TEXT, name TEXT, value TEXT,
              encrypted_value BLOB, path TEXT, expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER,
              last_access_utc INTEGER, has_expires INTEGER, is_persistent INTEGER, priority INTEGER, samesite INTEGER)
            """, nil, nil, nil), SQLITE_OK)
        for row in rows {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO cookies VALUES(0,?,?,?,?,?,'/',?,1,1,0,?,?,1,1)", -1, &st, nil)
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(st, 1, row.host, -1, transient)
            sqlite3_bind_text(st, 2, row.partition, -1, transient)
            sqlite3_bind_text(st, 3, row.name, -1, transient)
            sqlite3_bind_text(st, 4, row.plain, -1, transient)
            _ = row.value.withUnsafeBytes { sqlite3_bind_blob(st, 5, $0.baseAddress, Int32(row.value.count), transient) }
            sqlite3_bind_int64(st, 6, row.expires.map(chromeTime) ?? 0)
            sqlite3_bind_int(st, 7, row.expires == nil ? 0 : 1)
            sqlite3_bind_int(st, 8, row.expires == nil ? 0 : 1)
            XCTAssertEqual(sqlite3_step(st), SQLITE_DONE)
            sqlite3_finalize(st)
        }
        return dir
    }

    func testProfilesSitesAndDecryption() throws {
        let later = Date().timeIntervalSince1970 + 86_400
        let profile = try makeProfile("Default", rows: [
            (".charancha.com", "SESSION", encrypt("abc", host: ".charancha.com"), "", later, ""),
            ("stg.charancha.com", "csrf", encrypt("x1", host: "stg.charancha.com", hashed: false), "", nil, ""), // 예전 형식·세션 쿠키
            (".naver.com", "NID", encrypt("n", host: ".naver.com"), "", later, ""),
            (".naver.com", "old", encrypt("gone", host: ".naver.com"), "", Date().timeIntervalSince1970 - 10, ""), // 만료
            (".ads.example.co.kr", "p", encrypt("p", host: ".ads.example.co.kr"), "", later, "https://news.com"), // 분할
            ("localhost", "plain", Data(), "visible", later, ""),
        ])
        _ = try makeProfile("Profile 1", rows: [])
        try #"{"profile":{"info_cache":{"Default":{"name":"회사"},"Profile 1":{"name":"개인"}}}}"#
            .write(to: root.appendingPathComponent("Local State"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ChromeImport.profiles(root: root).map(\.name), ["회사", "개인"])

        let sites = try ChromeImport.sites(profile: profile)
        XCTAssertEqual(sites.map(\.id), ["charancha.com", "localhost", "naver.com"]) // 만료·분할은 세지 않는다
        XCTAssertEqual(sites.first?.count, 2)

        let picked = try ChromeImport.cookies(profile: profile, sites: ["charancha.com", "localhost"], key: key)
        XCTAssertEqual(picked.skipped, 0)
        let byName = Dictionary(uniqueKeysWithValues: picked.cookies.map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys), ["SESSION", "csrf", "plain"]) // 고르지 않은 naver 는 없다
        XCTAssertEqual(byName["SESSION"]?.value, "abc")
        XCTAssertEqual(byName["csrf"]?.value, "x1")
        XCTAssertNil(byName["csrf"]?.expires)
        XCTAssertEqual(byName["SESSION"]?.expires ?? 0, later, accuracy: 1)
        XCTAssertEqual(byName["plain"]?.value, "visible")

        // 키가 틀리면 풀지 못한 것으로 센다(엉뚱한 값을 넣지 않는다)
        let wrong = try ChromeImport.cookies(profile: profile, sites: ["naver.com"], key: ChromeImport.deriveKey(password: Data("x".utf8)))
        XCTAssertEqual(wrong.cookies, [])
        XCTAssertEqual(wrong.skipped, 1)
    }

    /// Chrome 96 이 옮기고 남긴 옛 `Cookies` 가 있어도 지금 쓰는 `Network/Cookies` 를 읽는다(옛 파일엔 지금 로그인이 없다)
    func testPrefersNetworkCookiesOverStaleFile() throws {
        let far = Date().timeIntervalSince1970 + 86_400
        try makeProfile("Default", file: "Cookies", rows: [(".naver.com", "NNB", encrypt("old", host: ".naver.com"), "", far, "")])
        let profile = try makeProfile("Default", rows: [(".naver.com", "NID_AUT", encrypt("now", host: ".naver.com"), "", far, "")])
        XCTAssertEqual(ChromeImport.profiles(root: root).map(\.id), ["Default"])
        let got = try ChromeImport.cookies(profile: profile, sites: ["naver.com"], key: key)
        XCTAssertEqual(got.cookies.map(\.name), ["NID_AUT"])
        // 옛 위치만 있으면(96 이전) 그것을 읽는다
        let old = try makeProfile("Profile 1", file: "Cookies", rows: [(".naver.com", "NNB", encrypt("old", host: ".naver.com"), "", far, "")])
        XCTAssertEqual(try ChromeImport.cookies(profile: old, sites: ["naver.com"], key: key).cookies.map(\.name), ["NNB"])
    }

    func testSiteKeysAndCDPParams() {
        // 도메인 쿠키가 정한 경계로 묶는다(공용 접미사를 짐작하지 않음)
        let groups = ChromeImport.SiteGroups([".charancha.com", "stg.charancha.com", "www.charancha.com", "shop.co.nz", "bank.co.nz",
                                              ".example.co.kr", "a.b.example.co.kr", "127.0.0.1", "localhost"])
        XCTAssertEqual(groups.key("stg.charancha.com"), "charancha.com")
        XCTAssertEqual(groups.key(".charancha.com"), "charancha.com")
        XCTAssertEqual(groups.key("a.b.example.co.kr"), "example.co.kr")
        XCTAssertEqual(groups.key("shop.co.nz"), "shop.co.nz") // 서로 다른 사이트는 합치지 않는다
        XCTAssertEqual(groups.key("bank.co.nz"), "bank.co.nz")
        XCTAssertEqual(groups.key("127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(groups.key("localhost"), "localhost")
        // 세션 쿠키는 템플릿용으로만 기간을 준다
        let now = Date(timeIntervalSince1970: 1_000)
        let kept = ChromeImport.keepingSessions([.init(host: "a", name: "s", value: "1", path: "/", expires: nil, secure: false, httpOnly: false, sameSite: nil),
                                                 .init(host: "a", name: "p", value: "2", path: "/", expires: 5_000, secure: false, httpOnly: false, sameSite: nil)],
                                                for: 100, now: now)
        XCTAssertEqual(kept.map(\.expires), [1_100, 5_000])
        // HTTPS 에서 만든(Secure 속성은 없는) 호스트 전용 쿠키는 HTTPS 출처로, 출처 정보를 함께 넘긴다
        let fromHTTPS = ChromeImport.cdpCookies([.init(host: "x.com", name: "c", value: "1", path: "/", expires: nil, secure: false,
                                                       httpOnly: false, sameSite: nil, sourceScheme: "Secure", sourcePort: 443)])
        XCTAssertEqual(fromHTTPS[0]["url"] as? String, "https://x.com/")
        XCTAssertEqual(fromHTTPS[0]["sourceScheme"] as? String, "Secure")
        XCTAssertEqual(fromHTTPS[0]["sourcePort"] as? Int, 443)
        let params = ChromeImport.cdpCookies([
            .init(host: ".naver.com", name: "a", value: "1", path: "/", expires: 2_000_000_000, secure: true, httpOnly: true, sameSite: "Lax"),
            .init(host: "stg.charancha.com", name: "b", value: "2", path: "/app", expires: nil, secure: false, httpOnly: false, sameSite: nil),
        ])
        XCTAssertEqual(params[0]["domain"] as? String, ".naver.com")
        XCTAssertNil(params[0]["url"])
        XCTAssertEqual(params[0]["expires"] as? Double, 2_000_000_000)
        XCTAssertEqual(params[0]["sameSite"] as? String, "Lax")
        XCTAssertEqual(params[1]["url"] as? String, "http://stg.charancha.com/app") // 호스트 전용: 하위 도메인으로 퍼지지 않게
        XCTAssertNil(params[1]["domain"])
        XCTAssertNil(params[1]["expires"])
    }
}

final class BrowserViewOptionsTests: XCTestCase {
    func testScreencastCapsBySharpness() {
        XCTAssertEqual(BrowserViewOptions().screencast, ScreencastSettings(quality: 85, maxWidth: 2560, maxHeight: 1600))
        XCTAssertEqual(BrowserViewOptions(sharpness: .standard).screencast, ScreencastSettings(quality: 75, maxWidth: 1440, maxHeight: 900))
        XCTAssertEqual(BrowserViewOptions(sharpness: .max).screencast.maxWidth, 3840)
    }

    func testPageSizeKeepsDesktopWidthAndPaneRatio() {
        let plain = BrowserViewOptions()
        XCTAssertEqual(plain.pageSize(for: CGSize(width: 1937, height: 1083)), CGSize(width: 1937, height: 1083))
        XCTAssertEqual(plain.pageSize(for: CGSize(width: 600, height: 400)), CGSize(width: 600, height: 400))
        XCTAssertEqual(plain.pageSize(for: CGSize(width: 100, height: 50)), CGSize(width: 320, height: 240))
        let desktop = BrowserViewOptions(keepDesktop: true)
        // 좁은 칸: 폭 1024 로, 칸 비율 그대로(그림은 칸에 꼭 맞게 줄어든다)
        XCTAssertEqual(desktop.pageSize(for: CGSize(width: 512, height: 400)), CGSize(width: 1024, height: 800))
        XCTAssertEqual(desktop.pageSize(for: CGSize(width: 1400, height: 900)), CGSize(width: 1400, height: 900))
        // 해상도를 정하면 칸 크기와 상관없이 그 크기(데스크톱 유지보다 앞선다)
        let fixed = BrowserViewOptions(resolution: .r1920x1080, keepDesktop: true)
        XCTAssertEqual(fixed.pageSize(for: CGSize(width: 512, height: 400)), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(fixed.pageSize(for: CGSize(width: 2400, height: 1400)), CGSize(width: 1920, height: 1080))
    }

    func testUnknownValuesFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(BrowserViewOptions.self, from: Data(#"{"sharpness":"ultra","resolution":"8k","keepDesktop":true}"#.utf8))
        XCTAssertEqual(decoded, BrowserViewOptions(sharpness: .sharp, resolution: .fit, keepDesktop: true))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(BrowserViewOptions.load(from: url), BrowserViewOptions())
        try BrowserViewOptions(sharpness: .max).data()!.write(to: url)
        XCTAssertEqual(BrowserViewOptions.load(from: url).sharpness, .max)
    }
}

final class BrowserRestTests: XCTestCase {
    private func status(running: Bool = true, control: AbxStatus.Control = .idle) -> AbxStatus {
        AbxStatus(session: "s", running: running, headless: true, cdpUrl: nil, control: control, handoff: nil, tabs: [])
    }

    func testRestsOnlyAnUnusedUnseenIdleBrowser() {
        let now = Date()
        let used = now.addingTimeInterval(-31 * 60)
        let limit = BrowserViewOptions.IdleRest.m30.seconds
        XCTAssertTrue(BrowserViewOptions.shouldRest(status(), lastUsed: used, now: now, limit: limit, shown: false))
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(), lastUsed: now.addingTimeInterval(-60), now: now, limit: limit, shown: false))
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(), lastUsed: used, now: now, limit: limit, shown: true), "on screen")
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(control: .agent), lastUsed: used, now: now, limit: limit, shown: false))
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(control: .user), lastUsed: used, now: now, limit: limit, shown: false), "handed to the user")
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(running: false), lastUsed: used, now: now, limit: limit, shown: false))
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(), lastUsed: nil, now: now, limit: limit, shown: false))
        XCTAssertFalse(BrowserViewOptions.shouldRest(status(), lastUsed: used, now: now, limit: BrowserViewOptions.IdleRest.never.seconds, shown: false))
    }

    func testIdleRestDefaultsToThirtyMinutes() throws {
        XCTAssertEqual(BrowserViewOptions().idleRest, .m30)
        let old = try JSONDecoder().decode(BrowserViewOptions.self, from: Data(#"{"sharpness":"sharp","resolution":"fit"}"#.utf8))
        XCTAssertEqual(old.idleRest, .m30)
        let unknown = try JSONDecoder().decode(BrowserViewOptions.self, from: Data(#"{"idleRest":"m5"}"#.utf8))
        XCTAssertEqual(unknown.idleRest, .m30)
        var o = BrowserViewOptions(); o.idleRest = .never
        XCTAssertEqual(try JSONDecoder().decode(BrowserViewOptions.self, from: o.data()!).idleRest, .never)
    }
}
