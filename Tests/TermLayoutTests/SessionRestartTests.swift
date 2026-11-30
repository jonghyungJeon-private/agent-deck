import Foundation
import TermLayout
import XCTest

final class SessionRestartTests: XCTestCase {
    private let claude = PaneRecipe(cwd: "/tmp", sessionId: "s1", claudeArgs: ["--dangerously-skip-permissions", "--model", "opus"])

    func testRestingSessionWithConversationResumesWithKeptOptions() {
        let decision = SessionRestart.decide(.init(activity: .resting, recipe: claude, conversationExists: true))
        XCTAssertEqual(decision, .ready(command: "claude --resume s1 --dangerously-skip-permissions --model opus"))
    }

    func testCodexResumesWithItsHome() {
        let codex = PaneRecipe(cwd: "/tmp", codexSessionId: "c1", codexArgs: ["--search"], codexHome: "/Users/me/.codex")
        XCTAssertEqual(SessionRestart.decide(.init(activity: .resting, recipe: codex, conversationExists: true)),
                       .ready(command: "CODEX_HOME=/Users/me/.codex codex resume c1 --search"))
    }

    func testBusyUnknownAndUnresumableSessionsAreSkipped() {
        XCTAssertEqual(SessionRestart.decide(.init(activity: .busy("작업 중"), recipe: claude, conversationExists: true)),
                       .skip(reason: "작업 중"))
        XCTAssertEqual(SessionRestart.decide(.init(activity: .unknown, recipe: claude, conversationExists: true)),
                       .skip(reason: "상태를 아직 모름"))
        XCTAssertEqual(SessionRestart.decide(.init(activity: .resting, recipe: PaneRecipe(cwd: "/tmp"), conversationExists: true)),
                       .skip(reason: "이어 열 세션 정보가 없음"))
        XCTAssertEqual(SessionRestart.decide(.init(activity: .resting, recipe: nil, conversationExists: true)),
                       .skip(reason: "이어 열 세션 정보가 없음"))
        XCTAssertEqual(SessionRestart.decide(.init(activity: .resting, recipe: claude, conversationExists: false)),
                       .skip(reason: "대화가 없어 이어 열 수 없음"))
    }

    /// 입력창을 비운 뒤 /exit 와 Enter 를 따로(간격을 두고) 보낸다 — 한 번에 보내면 붙여넣기로 받아 실행되지 않는다
    func testExitKeystrokesClearInputThenTypeExitAndEnterSeparately() {
        let keys = SessionRestart.exitKeystrokes
        XCTAssertEqual(keys.prefix(SessionRestart.clearPresses).map(\.bytes), Array(repeating: [0x15], count: SessionRestart.clearPresses))
        XCTAssertEqual(keys.suffix(2).map(\.bytes), [Array("/exit".utf8), [0x0D]])
        XCTAssertTrue(keys.allSatisfy { $0.delay > 0 })
        XCTAssertGreaterThanOrEqual(keys.last!.delay, 0.3)
    }

    func testStepsThroughExitAndRelaunch() {
        let start = Date(timeIntervalSince1970: 1000)
        let exiting = SessionRestart.Phase.exiting(since: start)
        XCTAssertEqual(SessionRestart.step(exiting, now: start.addingTimeInterval(1), paneAlive: true, programGone: false, agentBack: false), .wait)
        XCTAssertEqual(SessionRestart.step(exiting, now: start.addingTimeInterval(2), paneAlive: true, programGone: true, agentBack: false), .relaunch)
        XCTAssertEqual(SessionRestart.step(exiting, now: start.addingTimeInterval(SessionRestart.exitTimeout + 1), paneAlive: true,
                                           programGone: false, agentBack: false), .failed("끝나지 않음"))
        XCTAssertEqual(SessionRestart.step(exiting, now: start, paneAlive: false, programGone: true, agentBack: false), .failed("화면이 닫힘"))

        let relaunching = SessionRestart.Phase.relaunching(since: start)
        XCTAssertEqual(SessionRestart.step(relaunching, now: start.addingTimeInterval(3), paneAlive: true, programGone: true, agentBack: false), .wait)
        XCTAssertEqual(SessionRestart.step(relaunching, now: start.addingTimeInterval(3), paneAlive: true, programGone: false, agentBack: true), .finished)
        // 오래 걸려도 명령은 이미 넣었으니 끝난 것으로 본다
        XCTAssertEqual(SessionRestart.step(relaunching, now: start.addingTimeInterval(SessionRestart.relaunchTimeout + 1), paneAlive: true,
                                           programGone: true, agentBack: false), .finished)
    }
}
