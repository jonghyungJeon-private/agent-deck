import AppKit
import Foundation
import SessionCore
import TermLayout

/// "세션 다시 시작": claude·codex 를 /exit 로 끝내고 같은 셸에 `claude --resume …`(codex 는 `codex resume …`)을 넣는다.
/// 무엇을·언제는 TermLayout.SessionRestart 가 정하고, 여기서는 키를 보내고 목록이 올 때마다 다음 단계로 넘긴다.
final class SessionRestarter {
    private struct Run {
        var command: String
        var phase: SessionRestart.Phase
        /// 끝낸 claude 프로세스(같은 PID 를 다른 프로세스가 받은 경우를 거르려고 시작 시각도). codex 는 목록에서 사라지는 것으로 본다.
        var pid: Int32?
        var pidStartedAt: Double
        var name: String
        var batch: Int
    }

    private struct Batch {
        var total: Int
        var done: [String] = []
        var failed: [String] = []
    }

    private var runs: [String: Run] = [:]
    private var batches: [Int: Batch] = [:]
    private var nextBatch = 0
    private var poll: Timer?
    private let input: (String, [UInt8]) -> Void
    private let refresh: () -> Void
    private let report: (String) -> Void

    /// - input: 화면에 키 보내기, refresh: 목록 다시 받기, report: 끝났을 때 상태 줄 알림
    init(input: @escaping (String, [UInt8]) -> Void, refresh: @escaping () -> Void, report: @escaping (String) -> Void) {
        self.input = input
        self.refresh = refresh
        self.report = report
    }

    /// 다시 시작하는 중인 화면(그동안 되살리기 정보의 세션을 지운다고 보지 않는다)
    func isRestarting(_ id: String) -> Bool { runs[id] != nil }

    static func candidate(_ row: PaneRow) -> SessionRestart.Candidate {
        let activity: SessionRestart.Candidate.Activity
        switch row.status {
        case .idle, .done, .error: activity = .resting
        case .working, .waiting, .orchestrating: activity = .busy(row.status.label ?? "작업 중")
        case .none, .unknown, .codexUnknown: activity = .unknown
        }
        let recipe = PaneRecipe(cwd: row.cwd, sessionId: row.session?.sessionId, claudeArgs: row.claudeArgs,
                                codexSessionId: row.codex?.id, codexArgs: row.codexArgs, codexHome: row.codexHome)
        let exists: Bool
        if let id = recipe.codexSessionId {
            exists = CodexSessions(home: URL(fileURLWithPath: recipe.codexHome ?? CodexSessions.defaultHome.path)).session(id) != nil
        } else if let id = recipe.sessionId {
            exists = (row.session?.transcriptPath).map { FileManager.default.fileExists(atPath: $0) } == true
                || TranscriptReader.locate(sessionId: id) != nil
        } else {
            exists = false
        }
        return .init(activity: activity, recipe: recipe, conversationExists: exists)
    }

    /// 고른 화면들을 끝내기 시작한다(이미 다시 시작하는 중인 것은 뺀다)
    func start(_ targets: [(row: PaneRow, command: String)]) {
        let fresh = targets.filter { runs[$0.row.id] == nil }
        guard !fresh.isEmpty else { return }
        let batch = nextBatch
        nextBatch += 1
        batches[batch] = Batch(total: fresh.count)
        let now = Date()
        for target in fresh {
            let id = target.row.id
            runs[id] = Run(command: target.command, phase: .exiting(since: now),
                           pid: target.row.codex == nil ? target.row.session?.pid : nil,
                           pidStartedAt: target.row.session?.pidStartedAt ?? 0,
                           name: target.row.title, batch: batch)
            type(SessionRestart.exitKeystrokes, into: id)
        }
        startPolling()
    }

    /// 목록을 받을 때마다(TermModel.show) 다음 단계로
    func update(_ rows: [PaneRow]) {
        guard !runs.isEmpty else { return }
        let now = Date()
        for (id, run) in runs {
            let row = rows.first { $0.id == id && !$0.dormant }
            let claudeAlive = run.pid.map { ProcessUtil.isAlive(pid: $0, startedAt: run.pidStartedAt) } ?? false
            let gone = row.map { $0.isShell && !claudeAlive } ?? false
            let back = row.map { $0.session != nil || $0.codex != nil } ?? false
            switch SessionRestart.step(run.phase, now: now, paneAlive: row != nil, programGone: gone, agentBack: back) {
            case .wait:
                break
            case .relaunch:
                runs[id]?.phase = .relaunching(since: now)
                input(id, Array((run.command + "\r").utf8))
            case .finished:
                finish(id, failure: nil)
            case .failed(let reason):
                finish(id, failure: reason)
            }
        }
    }

    private func finish(_ id: String, failure: String?) {
        guard let run = runs.removeValue(forKey: id), var batch = batches[run.batch] else { return }
        if let failure { batch.failed.append("\(run.name)(\(failure))") } else { batch.done.append(run.name) }
        batches[run.batch] = batch
        if batch.done.count + batch.failed.count == batch.total {
            batches[run.batch] = nil
            var parts: [String] = []
            if !batch.done.isEmpty {
                parts.append(batch.total == 1 && batch.failed.isEmpty
                    ? "\(batch.done[0]) 세션을 다시 시작했습니다."
                    : "세션 \(batch.done.count)개를 다시 시작했습니다.")
            }
            if !batch.failed.isEmpty { parts.append("다시 시작하지 못함: " + batch.failed.joined(separator: ", ")) }
            report(parts.joined(separator: " "))
        }
        if runs.isEmpty { stopPolling() }
    }

    private func type(_ keys: [SessionRestart.Keystroke], into id: String) {
        var at: TimeInterval = 0
        for key in keys {
            at += key.delay
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in
                guard let self, case .exiting = self.runs[id]?.phase else { return }
                self.input(id, key.bytes)
            }
        }
    }

    /// 다시 시작하는 동안은 2초 갱신보다 자주 목록을 받는다(끝나자마자 명령을 넣으려고)
    private func startPolling() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func stopPolling() {
        poll?.invalidate()
        poll = nil
    }
}
