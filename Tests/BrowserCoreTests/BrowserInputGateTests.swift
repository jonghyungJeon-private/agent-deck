import XCTest
@testable import BrowserCore

/// 사람 입력은 보는 탭이면서 내가 쥔 탭에만 간다. 옮기기 전에 떠나는 탭을 정리한다
final class BrowserInputGateTests: XCTestCase {
    private typealias Tab = BrowserOverview.TabRef
    private let a = Tab(targetId: "A"), b = Tab(targetId: "B")
    private var control: [String: AbxStatus.Control] = [:]
    private var log: [String] = []

    private func gate() -> BrowserInputGate {
        control = ["A": .user, "B": .user]
        log = []
        return BrowserInputGate(control: { [unowned self] in control[$0.targetId] }, post: { [unowned self] tab, method, params in
            let what = params["type"] as? String ?? params["text"] as? String ?? ""
            log.append("\(tab.targetId) \(method.dropFirst(6)) \(what)")
        })
    }

    private func mouse(_ kind: BrowserInput.MouseKind, _ button: BrowserInput.Button = .left, x: CGFloat = 5) -> [String: Any] {
        BrowserInput.mouse(kind, at: CGPoint(x: x, y: 7), button: button)
    }
    private let click = "Input.dispatchMouseEvent", ime = "Input.imeSetComposition"

    func testLeavingATabCleansItUpFirst() {
        for next in [b, nil] { // 다른 탭·모두 보기
            let gate = gate()
            gate.look(at: a)
            gate.send(click, mouse(.pressed), to: "A")
            gate.send(ime, ["text": "하"], to: "A")
            gate.look(at: next)
            // 늦게 온 떼기·끌기와 옛 탭을 보며 친 글은 어디로도 가지 않는다
            XCTAssertFalse(gate.send(click, mouse(.released), to: "A"))
            XCTAssertFalse(gate.send("Input.insertText", ["text": "한"], to: "A"))
            XCTAssertFalse(gate.send(click, mouse(.released), to: "B"))
            XCTAssertFalse(gate.send(click, mouse(.moved), to: "B"))
            XCTAssertEqual(log, ["A dispatchMouseEvent mousePressed", "A imeSetComposition 하",
                                 "A dispatchMouseEvent mouseReleased", "A imeSetComposition "])
        }
    }

    /// 에이전트의 탭으로 옮겨도 정리는 내 탭에서 끝나고, 에이전트의 탭에는 아무것도 가지 않는다
    func testNothingReachesATabTheUserDoesNotHold() {
        let gate = gate()
        control["B"] = .agent
        gate.look(at: a)
        gate.send(ime, ["text": "하"], to: "A")
        gate.look(at: b)
        XCTAssertFalse(gate.send("Input.dispatchKeyEvent", [:], to: "B"))
        gate.look(at: nil)
        XCTAssertEqual(log, ["A imeSetComposition 하", "A imeSetComposition "])
        XCTAssertFalse(gate.send("Input.dispatchKeyEvent", [:], to: "B"))
    }

    /// 돌려주기: 넘기기 전에 정리한다. 이미 넘어간 탭(에이전트가 가져감)에는 정리도 보내지 않는다
    func testGivingBack() {
        let gate = gate()
        gate.look(at: a)
        gate.send(click, mouse(.pressed), to: "A")
        gate.release()
        control["A"] = .agent
        gate.look(at: a)
        gate.release()
        XCTAssertEqual(log, ["A dispatchMouseEvent mousePressed", "A dispatchMouseEvent mouseReleased"])
        control["A"] = .user
        gate.send(click, mouse(.pressed), to: "A")
        control["A"] = .agent
        gate.look(at: a)
        control["A"] = .user
        gate.look(at: b)
        XCTAssertEqual(log.count, 3)
    }

    /// 누른 사이 잠깐 "넘기는 중"으로 읽혔다: 다시 내 차례가 되면 뗀다
    func testInterruptedPressIsReleasedWhenControlReturns() {
        let gate = gate()
        gate.look(at: a)
        gate.send(click, mouse(.pressed), to: "A")
        control["A"] = .switching
        gate.look(at: a)
        XCTAssertFalse(gate.send(click, mouse(.released), to: "A"))
        control["A"] = .user
        gate.look(at: a)
        gate.look(at: a)
        XCTAssertEqual(log, ["A dispatchMouseEvent mousePressed", "A dispatchMouseEvent mouseReleased"])
    }

    func testFinishedInputNeedsNoCleanup() {
        let gate = gate()
        gate.look(at: a)
        gate.send(click, mouse(.pressed), to: "A")
        gate.send(click, mouse(.moved), to: "A")
        gate.send(click, mouse(.released), to: "A")
        gate.send(ime, ["text": "하"], to: "A")
        gate.send("Input.insertText", ["text": "하"], to: "A")
        gate.send(click, mouse(.moved, .none), to: "A")
        gate.send(click, BrowserInput.wheel(at: .zero, scrollingDeltaX: 0, scrollingDeltaY: 1, precise: true), to: "A")
        XCTAssertEqual(log.count, 7)
        gate.look(at: b)
        XCTAssertEqual(log.count, 7)
    }

    /// 실제 연결 위에서: 떠나는 탭의 정리가 그 탭의 연결로, 그 연결을 멈추기 전에 나간다
    func testOrderOnTheWire() async throws {
        let transport = AutoTransport()
        let client = CDPClient(transport: transport)
        let streams = ["A": ScreencastStream(client: client), "B": ScreencastStream(client: client)]
        for (target, stream) in streams { try await stream.show(target: target) }
        let gate = BrowserInputGate(control: { $0.targetId == "A" ? .user : .agent }, post: { streams[$0.targetId]?.post($1, $2) })
        gate.look(at: a)
        gate.send(click, mouse(.pressed, x: 3), to: "A")
        gate.send(click, mouse(.moved, x: 9), to: "A")
        gate.send(ime, ["text": "하"], to: "A")
        gate.look(at: b)
        streams["A"]?.suspendFrames()
        gate.send(click, mouse(.released), to: "B")
        gate.send("Input.insertText", ["text": "한"], to: "B")
        let sent = transport.sent
        let inputs = sent.filter { ($0["method"] as? String)?.hasPrefix("Input.") == true }
        XCTAssertEqual(inputs.map { $0["sessionId"] as? String }, Array(repeating: "S-A", count: 5))
        let release = try XCTUnwrap(inputs[3]["params"] as? [String: Any])
        XCTAssertEqual(release["type"] as? String, "mouseReleased")
        XCTAssertEqual(release["x"] as? Double, 9)
        XCTAssertEqual((inputs[4]["params"] as? [String: Any])?["text"] as? String, "")
        XCTAssertEqual(sent.last?["method"] as? String, "Page.stopScreencast")
    }
}
