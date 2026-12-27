import Foundation
import XCTest
@testable import SessionCore

/// 서브에이전트가 작업 공간 없이 abx 를 쓰는 것만 거절한다
final class AbxHookGuardTests: XCTestCase {
    func denied(_ command: String, agent: String? = "a1", environment: [String: String] = [:]) -> Bool {
        AbxHookGuard.denyReason(command: command, agentId: agent, environment: environment) != nil
    }

    func testDeniesPageCommandsWithoutSpace() {
        for command in [
            "abx open https://example.com", "abx view", "abx view --full", "abx query \"로그인\"", "abx do 'click @e1'",
            "abx read price -C 2", "abx look @e3", "abx device \"iPhone 16\"", "abx screenshot /tmp/a.png", "abx eval '1+1'",
            "abx get text @e5", "abx done", "abx done --keep t2", "abx handoff \"로그인해 주세요\"", "abx resume",
            "abx tab new https://example.com", "abx tab new --label web https://example.com",
            "abx --browser b2 open https://example.com", "abx open --device 'iPhone 16' https://x.dev",
        ] {
            XCTAssertTrue(denied(command), command)
        }
    }

    func testPassesScopedAndNonPageCommands() {
        for command in [
            "abx", "abx help", "abx status --json", "abx skill", "abx doctor", "abx space", "abx space --new \"결제 확인\"",
            "abx browser new other --with-logins", "abx browser", "abx tab", "abx tab close t3", "abx tab t2", "abx up --headless",
            "abx done --help", "abx device list --json", "abx handoff --all \"로그인\"",
            "abx open --space s2 https://example.com", "abx view --tab t3", "abx --space s2 do 'click @e1'",
            "abx done --space s2 --keep t4", "abx tab new --space s2 https://example.com", "abx view --space=s2",
            "abx something-new", "abx view $SCOPE",
        ] {
            XCTAssertFalse(denied(command), command)
        }
    }

    /// 메인(agent_id 없음)은 언제나 통과
    func testMainAgentPasses() {
        XCTAssertFalse(denied("abx open https://example.com", agent: nil))
        XCTAssertFalse(denied("abx done", agent: ""))
    }

    func testFindsCallsInCompoundShell() {
        for command in [
            "cd /tmp && abx view", "true; abx view", "false || abx view", "echo hi | abx eval --stdin", "sleep 1 & abx view",
            "echo start\nabx view\n", "abx space --new x && abx open https://example.com", "abx view --tab t1 && abx view",
            "FOO=1 abx view", "env abx view", "env -u HOME FOO=1 abx view", "timeout 30 abx view", "time abx view",
            "nohup abx view > out.txt 2>&1", "command abx view", "rtk proxy abx view", "2>/dev/null abx view",
            "/usr/local/bin/abx view", "~/bin/abx view", "\"$HOME/bin/abx\" view", "'/Apps/Agent Deck.app/Contents/Helpers/abx' view",
            "\"abx\" view", "abx \\\n  view", "if abx view; then echo ok; fi", "for i in 1 2; do abx view; done",
            "(cd /tmp && abx view)", "{ abx view; }", "OUT=$(abx read price)", "echo \"$(abx view)\"",
            "echo ${x:-y} \u{60}abx view\u{60}", "diff <(abx read a) b.txt", "cat <<EOF > a.txt\ntext\nEOF\nabx view",
            "abx view # --tab t1", "export ABX_SPACE=s2; unset ABX_SPACE; abx view", "ABX_SPACE= abx view",
        ] {
            XCTAssertTrue(denied(command), command)
        }
        XCTAssertTrue(denied("env -u ABX_SPACE abx view", environment: ["ABX_SPACE": "s9"]))
    }

    func testAbxSpaceInCommandOrEnvironmentPasses() {
        for command in [
            "ABX_SPACE=s2 abx view", "env ABX_SPACE=s2 abx view", "export ABX_SPACE=s2; abx view && abx do 'click @e1'",
            "export ABX_SPACE=s2\nabx view", "ABX_SPACE=s2; abx view", "export FOO=1 ABX_SPACE=\"$S\"\nabx view",
            "export ABX_SPACE=$(abx space --new x | head -1); abx view", "export ABX_SPACE=s2; X=$(abx read a)",
        ] {
            XCTAssertFalse(denied(command), command)
        }
        XCTAssertFalse(denied("abx view", environment: ["ABX_SPACE": "s3"]))
        XCTAssertTrue(denied("abx view", environment: ["ABX_SPACE": ""]))
    }

    /// 다른 명령의 인자·따옴표 안·주석·문서 본문의 "abx open" 은 호출이 아니다
    func testMentionsAreNotCalls() {
        for command in [
            "echo abx open https://example.com", "echo \"abx open\"", "echo 'run: abx view; abx done'",
            "grep -rn \"abx open\" README.md", "rg 'abx (open|view)' docs | head", "git commit -m \"abx view 고침\"",
            "git commit -m \"$(cat <<'EOF'\nabx open 을 고침\n\nabx view ) 따옴표 ' 하나\nEOF\n)\"",
            "cat > doc.md <<EOF\nabx open https://example.com\nEOF", "cat <<-'END'\n\tabx view\n\tEND\necho done",
            "# abx open https://example.com\nls", "which abx", "command -v abx", "ls ~/x/abx", "cd packages/abx && npm test",
            "args=(abx view); echo ${args[@]}", "echo a\\;abx view", "printf '%s\\n' abx view",
            "python3 - <<'PY'\nprint(\"abx view\")\nPY",
        ] {
            XCTAssertFalse(denied(command), command)
        }
    }

    /// 읽을 수 없는 글은 통과
    func testUnreadablePasses() {
        XCTAssertFalse(denied("abx view 'unterminated"))
        XCTAssertFalse(denied("echo $(abx view"))
        XCTAssertFalse(denied(String(repeating: "$(", count: 100) + "abx view" + String(repeating: ")", count: 100)))
        XCTAssertFalse(denied("abx view; " + String(repeating: "x", count: AbxHookGuard.maxLength)))
    }

    func input(_ fields: [String: Any]) throws -> Data {
        var body: [String: Any] = ["session_id": "3f2b1c9e-0000-4000-8000-000000000001", "hook_event_name": "PreToolUse",
                                   "tool_name": "Bash", "tool_input": ["command": "abx view"], "cwd": "/tmp"]
        body.merge(fields) { _, new in new }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// PreToolUse 는 기록·잠금 없이 답하고, 거절할 때만 문서의 형식으로 낸다
    func testHookOutput() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        func respond(_ data: Data) throws -> Data? {
            try HookHandler.respond(input: data, environment: [:],
                                    context: { XCTFail("PreToolUse 는 프로세스를 조사하지 않는다"); return .current() },
                                    store: { XCTFail("PreToolUse 는 기록을 열지 않는다"); return SessionStore(dir: dir) })
        }
        let output = try XCTUnwrap(try respond(input(["agent_id": "a1", "agent_type": "general-purpose"])))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let specific = try XCTUnwrap(object["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(specific["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(specific["permissionDecision"] as? String, "deny")
        let reason = try XCTUnwrap(specific["permissionDecisionReason"] as? String)
        XCTAssertTrue(reason.contains("abx space --new") && reason.contains("--space sN"), reason)

        XCTAssertNil(try respond(input([:])), "메인")
        XCTAssertNil(try respond(input(["agent_id": "a1", "tool_input": ["command": "ls"]])))
        XCTAssertNil(try respond(input(["agent_id": "a1", "tool_input": ["file_path": "/tmp/abx"]])))

        // 빠른 길에서 읽지 못한 PreToolUse 도 기록·잠금을 건드리지 않는다
        try HookHandler.handle(input: input(["tool_input": ["command": 1]]),
                               context: HookHandler.Context(claudePid: getpid(), claudeProcess: nil, claudeArgs: [], environment: [:]),
                               store: SessionStore(dir: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    /// PreToolUse 항목은 matcher Bash 로 넣고 사용자의 PreToolUse hook 은 그대로. PreToolUse 없는 예전 설정은 갱신 대상.
    func testInstallerAddsUpdatesAndRemovesPreToolUse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json")
        let installer = HookInstaller.claude(daemonPath: "/A/AgentDeckDaemon", settingsURL: settings)
        let user: [String: Any] = ["matcher": "Bash", "hooks": [["type": "command", "command": "~/.claude/scripts/cq hook"]]]
        let previous = HookInstaller(settingsURL: settings, executablePath: "/A/AgentDeckDaemon",
                                     events: HookInstaller.events.filter { $0 != "PreToolUse" })
        try JSONSerialization.data(withJSONObject: ["hooks": ["PreToolUse": [user]]]).write(to: settings)
        try previous.install()
        XCTAssertEqual(try installer.status(), .outdated, "예전 판이 넣은 것만 있으면 갱신 대상")

        func groups() throws -> [[String: Any]] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
            return (object["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
        }
        try installer.install()
        try installer.install()
        XCTAssertEqual(try installer.status(), .installed)
        XCTAssertEqual(try groups().count, 2)
        XCTAssertEqual(try groups()[0] as NSDictionary, user as NSDictionary)
        XCTAssertEqual(try groups()[1]["matcher"] as? String, "Bash")
        XCTAssertEqual((try groups()[1]["hooks"] as? [[String: Any]])?.first?["command"] as? String, installer.command)

        try installer.uninstall()
        XCTAssertEqual(try groups() as NSArray, [user] as NSArray)

        // Codex 쪽 hook 에는 matcher 를 붙이지 않는다
        XCTAssertTrue(HookInstaller.codex(daemonPath: "/A/AgentDeckDaemon", hooksURL: settings).matchers.isEmpty)
    }
}
