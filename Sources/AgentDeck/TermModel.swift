import AppKit
import BrowserCore
import Combine
import Foundation
import SessionCore
import TermLayout
import TermWire

/// 왼쪽 목록 한 줄(화면 하나)
struct PaneRow: Identifiable, Equatable {
    var pane: PaneInfo
    /// 이 화면에서 도는 Claude 세션(hook 기록의 tty 로 찾음)
    var session: SessionRecord?
    /// 탭·목록·분할 테두리가 함께 쓰는 이름(TermModel.name 규칙)
    var name: String
    /// 지금 작업 폴더(claude 가 돌면 claude 의, 아니면 셸의). 작업 트리로 옮겨 가면 따라간다.
    var cwd: String
    var git: GitLocation?
    /// claude 를 띄웠던 실행 인자(세션 지정 인자 뺀 것). 되살릴 때 같은 옵션으로 띄운다.
    var claudeArgs: [String]? = nil
    var codex: CodexSession?
    var codexArgs: [String]?
    var codexHome: String?
    var dormantCodex = false
    var dormantCodexSessionId: String?
    /// 작업 상태와 그 상태가 된 시각(hook 기록)
    var status: WorkStatus = .none
    var statusAt: Date?
    /// 상태 번호(hook 이 상태를 적을 때마다 오름, 예전 기록엔 없음) — 같은 초의 상태 변화를 구분한다
    var statusSeq: Int?
    /// 이 claude 가 띄운 하위 에이전트 중 작업 트리를 특정하지 못한 것(목록에서 이 줄 아래에 보인다)
    var agents: [SubagentActivity] = []
    /// 데몬이 꺼져 사라진 화면(탭을 열면 되살린다)
    var dormant = false

    var id: String { pane.id }
    var isCodex: Bool { codex != nil || pane.foreground == "codex" || dormantCodex || codexArgs != nil }
    var agentColor: NSColor { isCodex ? TermAppearance.codexColor : isClaude ? TermAppearance.claudeColor : TermAppearance.textDim }
    var statusSessionId: String? { codex.map { "codex:" + $0.id } ?? session?.sessionId }
    var isClaude: Bool { session != nil || pane.foreground == "claude" || dormantClaude }
    /// 꺼진 화면에서 claude 가 돌고 있었는지
    var dormantClaude = false
    static let shellNames = PaneKind.shellNames
    /// 앞에 셸만 떠 있는지("zsh (kiro-cli-term)" 처럼 감싼 셸도 셸로 본다). claude 가 짝지어졌으면 셸이 아니다.
    var isShell: Bool {
        guard session == nil, !isCodex, let name = pane.foreground?.split(separator: " ").first else { return false }
        return Self.shellNames.contains(String(name))
    }
    /// 목록에 보일 프로그램 이름
    var program: String {
        if isCodex { return "codex" }
        if isClaude { return "claude" }
        return pane.foreground.flatMap { $0.split(separator: " ").first.map(String.init) } ?? "셸"
    }

    var title: String { name }

    /// 이름을 바꿀 때 쓰는 열쇠: claude 세션이면 세션에, 아니면 화면에 붙인다
    var nameKey: String {
        if let id = codex?.id ?? dormantCodexSessionId { return "codex:" + id }
        return session.map { SessionNames.sessionKey($0.sessionId) } ?? SessionNames.paneKey(pane.id)
    }

    var folder: String { (cwd as NSString).lastPathComponent }

    /// 권한·승인·샌드박스를 건너뛰는 옵션으로 띄웠으면 그 설명(목록 ⚠·탭 풍선 도움말)
    var launchWarning: String? {
        isCodex ? codexArgs.flatMap(LaunchDanger.codex) : claudeArgs.flatMap(LaunchDanger.claude)
    }
}

/// 목록의 작업 트리 칸(git 이 아니면 폴더 하나)
struct WorktreeSection: Identifiable, Equatable {
    var path: String
    var name: String
    var branch: String?
    var isMain: Bool
    var isClaude: Bool
    var rows: [PaneRow]
    /// 이 작업 트리에서 일하는 하위 에이전트(다른 폴더의 claude 가 띄운 것)
    var agents: [SubagentActivity] = []

    var id: String { path }
}

/// 목록의 폴더 묶음(git 저장소면 저장소 단위로, 작업 트리를 아래에 펼친다)
struct FolderGroup: Identifiable, Equatable {
    var path: String
    var isGit: Bool
    var sections: [WorktreeSection]

    var id: String { path }
    var name: String {
        path == NSHomeDirectory() ? "~" : (path as NSString).lastPathComponent
    }
    var branch: String? { sections.first { $0.isMain }?.branch }
}

final class TermModel: ObservableObject {
    @Published var rows: [PaneRow] = []
    @Published var groups: [FolderGroup] = []
    /// 목록에 보이는 하위 에이전트 전부(하위 에이전트 칸의 머리 상태 "작업 중·완료"와 ⇧⌘A 가 쓴다. 보여 주기만 하며 알림과 상관없다).
    /// 사이드바가 이미 훑은 것을 그대로 쓴다 — 칸이 따로 훑지 않는다.
    private(set) var agentActivities: [SubagentActivity] = []
    /// 하위 에이전트 목록을 한 번이라도 받았나(받기 전에는 칸 머리에 상태를 적지 않는다 — 방금 켜서 모르는 것을 "완료"로 적지 않게)
    private var agentsKnown = false
    /// 작업 중으로 본 하위 에이전트 칸(끝나면 닫는다 — AgentPaneAutoClose)
    private var agentPanesSeenRunning: Set<String> = []
    /// 일을 마친 하위 에이전트 칸이 닫히기까지 기다리는 시간(마지막 글을 잠깐 보이게)
    static let agentPaneCloseDelay: TimeInterval = 3
    @Published private(set) var workspace = Workspace() {
        // 화면이 없어지면(닫기·셸이 끝남·목록에서 빠짐) 그 브라우저도 정리한다. 꺼진 화면(dormant)은 남아 있으니 그대로.
        didSet {
            for id in Set(oldValue.allPanes).subtracting(workspace.allPanes) where !LocalPane.isLocal(id) { stopBrowser(of: id) }
        }
    }
    @Published var connected = false {
        didSet { if !connected { scratch.connectionLost() } } // 작은 터미널 뷰도 세션 화면들처럼 버린다
    }
    @Published var daemonFootprint: UInt64 = 0
    @Published var appFootprint: UInt64 = 0
    @Published var lastError: String?
    /// 브라우저가 떠 있거나 넘김·done 이 남은 화면의 모든 브라우저(기본 먼저) — 🌐·spaces 목록·알림
    @Published private(set) var paneBrowsers: [String: [BrowserOverview.Browser]] = [:]
    let browserStore = BrowserStatusStore()
    let browserWindows = BrowserWindows()
    /// 에이전트가 브라우저를 쓰면 작은 창 자동으로 열고, 결과 없이 끝나면 닫는다(세션마다 상태, ToolWindowsController 가 화면 쪽을 단다)
    let browserAuto = BrowserAutoController()
    /// 이미 알린 브라우저 넘김(알림 묶음 이름 `BrowserRequest.notificationId` → 넘김 글)
    private var browserNotified: [String: String] = [:]
    /// 쉬게 하는 중인 abx 세션 이름(abx rest 가 도는 동안 다시 부르지 않게)
    private var browserResting: Set<String> = []
    private var browserPrimed = false
    /// Claude Code hook 연결 상태(세션 짝짓기·이름·되살리기·상태 표시의 바탕)
    @Published var hookState: HookState = .unknown
    @Published var codexHookState: HookState = .unknown
    /// 브라우저(abx) 스킬이 Claude Code·Codex 에 있는가(없으면 에이전트가 abx 를 모른다)
    @Published var browserSkillState: BrowserSkillState = .unknown
    /// 이 앱이 넣은 abx 스킬이 어딘가에 있다(메뉴 "브라우저 스킬 연결 해제…")
    @Published var browserSkillRemovable = false
    /// 에이전트 전용 브라우저(Chrome for Testing) 준비 상태
    @Published var browserChrome: BrowserChromeState = .unknown
    /// 떠 있는 데몬이 화면에 브라우저를 넣는 판인가(앱만 새로 바꾸면 예전 데몬이 남는다)
    @Published private(set) var daemonHasBrowser = true
    /// 데몬이 칸 환경에 `agentdeck` 명령(AGENTDECK_PANE_ID·PATH)을 넣는 버전인가(예전 데몬은 안 넣는다 — 데몬을 다시 띄워야 한다)
    @Published private(set) var daemonHasCli = true
    @Published var notice: String?
    /// 예전 데몬(예전 데이터 폴더 ClaudeSessions)에 붙어 있다. 그 데몬이 끝나면(재시작·재부팅) 새 위치로 옮긴다.
    @Published private(set) var legacyDaemon = DataLocation.mode == .legacy
    /// "지금 옮기기" 중(그동안 다시 붙지 않는다)
    @Published private(set) var relocating = false
    /// 데몬 연결 단계(붙는 중·실패와 다시 시도 시각·예전 방식으로 떠 세션 유지가 제한됨). 붙기는 메인 스레드 밖에서 한다.
    @Published private(set) var link = DaemonLink()
    /// 지난 데이터 옮기기에서 못 옮긴 항목(상태 줄 알림, 다음 실행 때 다시)
    @Published private(set) var migrationPending: [DataLocation.Migration.Failure] = DataLocation.migrationPending

    enum HookState: Equatable {
        case unknown
        case ok
        /// 연결 안 됨(또는 앱을 옮겨 경로가 바뀜)
        case missing
        /// 이 앱 hook 이 있지만 예전 것(상태 표시 이벤트가 빠짐, 앱을 옮김, 예전 이름 ClaudeTermDaemon·ClaudeSessions)
        case update
        case error(String)
    }

    var attentionCycle = AttentionCycle()
    var paneRecent: [String: Date] = [:]

    let client = DaemonClient()
    /// 작은 터미널 창의 임시 셸(세션 목록·탭에는 들어가지 않는다 — 데몬 목록을 읽을 때 떼어 낸다, `apply`)
    private(set) lazy var scratch = ScratchTerminals(model: self)
    /// 데몬에 떠 있는 임시 셸(화면 ID → 정보). 앱을 다시 켜도 주인이 있으면 이어 쓴다.
    private(set) var scratchPanes: [String: PaneInfo] = [:]
    /// 끝내라고 보냈지만 아직 목록에 남은 임시 셸(같은 신호를 되풀이하지 않게)
    private var scratchKilled: Set<String> = []
    /// 임시 셸 목록이 바뀜(앞에서 도는 프로그램 등) — 작은 터미널 버튼의 점
    var onScratchChanged: (() -> Void)?
    /// 편집기 문서(편집기 화면은 데몬과 상관없이 앱 안에만 있다)
    let editors = EditorManager()
    /// 오른쪽 터미널이 붙을 곳(TerminalHostController)
    weak var host: TerminalHostController?
    private var timer: Timer?
    /// 연결 실패 뒤 한 번만 도는 다시 시도 타이머(붙으면 없앤다)
    private var retryTimer: Timer?
    /// 붙는 중에 연 새 화면(붙으면 연다, 실패하면 버린다)
    private var whenConnected: [() -> Void] = []
    private var titles: [String: (path: String, cursor: TranscriptCursor)] = [:]
    /// 세션별 첫 질문(찾으면 고정). 못 찾았으면 그때 파일 크기를 적어 두고 커질 때만 다시 본다.
    private var firstPrompts: [String: (prompt: String?, size: UInt64)] = [:]
    let names = SessionNames()
    /// spaces 의 접기·보이는 순서(탭 순서와 따로)
    let spaces = SpacesStore()
    /// 새로 띄우는 claude·codex 의 기본 옵션(설정 창 ⌘,)
    let launch = LaunchSettings()
    /// 도크 아래 상태 줄의 "설정" 버튼 → 앱 메뉴 "설정…"(perform "settings")과 같은 동작. AppDelegate 가 연결한다.
    var openSettings: () -> Void = {}
    /// 화면 ↔ 세션 짝짓기·작업 상태 읽기(SessionCore — `agentdeck` 명령도 같은 것을 쓴다)
    private let stateReader = PaneStateReader()
    private var codexScanner: CodexScanner { stateReader.codexScanner }
    /// 하위 에이전트 훑기(worker 전용). 10초에 한 번만.
    private let agentScanner = AgentActivityScanner()
    /// 설정 → 연결의 `agentdeck` 스킬·터미널 링크
    let orchestration = OrchestrationConnection()
    /// 되살린 시각(그 직후 잠깐은 세션 정보를 지키려고)
    private var revivedAt: [String: Date] = [:]
    /// 세션 다시 시작(/exit → 같은 셸에서 이어 열기). 다시 시작하는 동안은 되살리기 정보의 세션을 지킨다.
    private lazy var restarter = SessionRestarter(
        input: { [weak self] id, bytes in self?.client.input(id, bytes) },
        refresh: { [weak self] in self?.client.list() },
        report: { [weak self] message in
            self?.notice = message
            if AgentDeckEnv.isOn("DEBUG") { print("restart-notice \(message)"); fflush(stdout) }
        })
    /// 만들라고 보냈지만 아직 목록에 안 나타난 화면(그 사이 온 목록 때문에 배치에서 빠지지 않게)
    private var awaiting: [String: Date] = [:]
    /// 만들기를 보냈는데 이만큼 지나도 데몬 목록에 안 나타나면 실패로 본다(연결이 끊겼거나 데몬이 만들지 못함)
    static let createTimeout: TimeInterval = 15
    /// 되살리기에 실패한 시각(바로 다시 시도해 같은 실패를 되풀이하지 않게)
    private var reviveFailedAt: [String: Date] = [:]
    /// 닫으라고 보냈지만 아직 목록에 남은 화면(새 탭으로 다시 붙지 않게)
    private var closing: Set<String> = []
    /// 데몬 목록을 한 번이라도 받았는지(받기 전엔 저장된 배치를 맞춰 볼 수 없다)
    private var reconciled = false

    private static var layoutURL: URL { TermPaths.home.appendingPathComponent("layout.json") }

    enum BrowserSkillState: Equatable {
        /// 아직 모름, 또는 abx 가 없어 넣을 스킬이 없다
        case unknown
        case ok
        /// 없는 곳(이름: "Claude Code"·"Codex") — 처음 넣기는 사용자가 누를 때만
        case missing([String])
        /// 이 앱이 넣은 것을 지금 abx 판으로 저절로 바꾸지 못했다(이유)
        case updateFailed(String)
    }

    enum BrowserChromeState: Equatable {
        case unknown
        case ready
        /// 받아야 한다(받기 전에는 엔진이 찾는 설치된 Chrome 을 쓴다)
        case missing
        /// 받는 중(퍼센트)·확인 중(100)
        case installing(Int)
        case failed(String)
    }

    /// 목록에서 고른 줄 = 지금 탭의 포커스 화면
    var selectedId: String? { workspace.selectedTab?.focused }

    private var daemonPath: String {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(HookInstaller.daemonExecutable).path
    }
    /// hook 은 데몬 실행 파일이 맡는다(AppKit 을 띄우지 않아 가볍다)
    private var hookInstaller: HookInstaller { .claude(daemonPath: daemonPath) }
    private var codexHookInstaller: HookInstaller { .codex(daemonPath: daemonPath) }

    func connectCodexHooks() {
        do {
            _ = try codexHookInstaller.install()
            notice = "Codex 상태 연결을 추가했습니다. Codex의 /hooks에서 AgentDeckDaemon hook을 검토·신뢰한 뒤 사용하세요(갱신했으면 다시 신뢰하세요)."
        } catch { notice = "Codex 연결 실패: \(error.localizedDescription)" }
        checkHooks()
    }

    /// 메뉴 "Claude Code 연결 해제…": 무엇을 빼는지 보여 주고 확인받은 뒤 이 앱의 hook 만 뺀다
    func disconnectHooks() {
        disconnect(hookInstaller, label: "Claude Code", effect: "새로 시작하는 claude 세션의 이름·되살리기·작업 상태·알림이 동작하지 않습니다.")
    }

    func disconnectCodexHooks() {
        disconnect(codexHookInstaller, label: "Codex", effect: "Codex 세션의 권한 요청·질문 대기·완료 상태와 알림이 더 이상 오지 않습니다.")
    }

    private func disconnect(_ installer: HookInstaller, label: String, effect: String) {
        let file = (installer.settingsURL.path as NSString).abbreviatingWithTildeInPath
        let alert = NSAlert()
        alert.messageText = "\(label) 연결을 해제할까요?"
        alert.informativeText = """
            \(file)에서 이 앱이 넣은 hook(AgentDeckDaemon, 예전 이름 포함 \(installer.eventNames.count)개 이벤트)만 뺍니다. \
            다른 hook·설정은 그대로이고, 바꾸기 전에 백업을 남깁니다.

            \(effect) 이미 열린 세션은 계속 실행되고, 언제든 다시 연결할 수 있습니다.
            """
        alert.addButton(withTitle: "연결 해제")
        alert.addButton(withTitle: "취소")
        guard AppAlert.run(alert) == .alertFirstButtonReturn else { return }
        do {
            let result = try installer.uninstall()
            notice = result.removed == 0 ? "\(label): 뺄 hook이 없습니다."
                : "\(label) 연결을 해제했습니다(hook \(result.removed)개)."
                    + (result.backup.map { "\n이전 설정 백업: \(($0.path as NSString).abbreviatingWithTildeInPath)" } ?? "")
        } catch {
            notice = "\(label) 연결을 해제하지 못했습니다: \(error.localizedDescription)"
        }
        checkHooks()
    }

    func checkHooks() {
        let installer = hookInstaller
        let codexInstaller = codexHookInstaller
        worker.async { [weak self] in
            let state: HookState
            do {
                switch try installer.status() {
                case .installed: state = .ok
                case .outdated: state = .update
                case .notInstalled: state = .missing
                }
            } catch {
                state = .error(error.localizedDescription)
            }
            let codexState: HookState
            do {
                switch try codexInstaller.status() {
                case .installed: codexState = .ok
                case .outdated: codexState = .update
                case .notInstalled: codexState = .missing
                }
            } catch { codexState = .error(error.localizedDescription) }
            DispatchQueue.main.async { self?.hookState = state; self?.codexHookState = codexState }
        }
    }

    private var helpersURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers") }
    /// 브라우저 스킬 확인·넣기·빼기를 차례로(abx 를 기다리는 동안 세션 목록 worker 를 막지 않게, 넣기·빼기가 엇갈리지 않게)
    private let skillQueue = DispatchQueue(label: "AgentDeck.browser-skill", qos: .utility)

    private static func skillInstallers() -> [(label: String, installer: SkillInstaller)] {
        [("Claude Code", .claude(name: "abx")), ("Codex", .codex(name: "abx"))]
    }

    /// 브라우저 스킬 상태: abx 가 알려 주는 스킬(`abx skill`)과 두 곳에 놓인 것을 비교한다(skillQueue 에서).
    /// 이 앱이 넣은 것이 지금 abx 와 다르면(앱 업데이트로 abx 가 바뀜) 묻지 않고 바꾼다 — 실행되는 abx 와 에이전트가 읽는 사용법이
    /// 어긋나지 않게. 처음 넣기는 사용자 설정 폴더에 새로 쓰는 일이라 누를 때만, 직접 둔 스킬은 늘 그대로.
    func checkBrowserSkill() {
        let helpers = helpersURL
        skillQueue.async { [weak self] in
            var state = BrowserSkillState.unknown
            var updated: [String] = []
            if let content = (try? AbxRunner.locate(bundleHelpers: helpers)?.skill()) ?? nil {
                var failure: String?
                for (label, installer) in Self.skillInstallers() where installer.status(content: content) == .outdated {
                    do {
                        try installer.install(content: content)
                        updated.append(label)
                    } catch {
                        failure = "\(label): \(error.localizedDescription)"
                    }
                }
                let missing = Self.skillInstallers().filter { $0.installer.status(content: content) == .notInstalled }.map(\.label)
                state = failure.map { .updateFailed($0) } ?? (missing.isEmpty ? .ok : .missing(missing))
            }
            let removable = Self.skillInstallers().contains { $0.installer.ours }
            let chrome: BrowserChromeState = BrowserInstaller(dir: BrowserBinding.browsersDir()).state() == .installed ? .ready : .missing
            DispatchQueue.main.async {
                self?.browserSkillState = state
                self?.browserSkillRemovable = removable
                if !updated.isEmpty {
                    self?.notice = "abx 스킬을 지금 abx 버전으로 바꿨습니다(\(updated.joined(separator: "·"))). 새로 시작하는 claude·codex 세션부터 적용됩니다."
                }
                // 받는 중·실패 표시는 받기가 끝날 때 바꾼다
                if let self, ![.unknown, .ready, .missing].contains(self.browserChrome) { return }
                self?.browserChrome = chrome
            }
        }
    }

    /// 사이드바 "브라우저 연결하기": 없는 곳에 넣고, 이 앱이 넣은 예전 것은 바꾼다(직접 둔 것은 그대로).
    /// chrome: 전용 브라우저도 받는다(설정 창의 스킬 줄은 스킬만 넣는다).
    func connectBrowserSkill(chrome: Bool = true) {
        let helpers = helpersURL
        skillQueue.async { [weak self] in
            var message: String?
            do {
                guard let runner = AbxRunner.locate(bundleHelpers: helpers), let content = try runner.skill() else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "abx를 찾지 못했습니다"])
                }
                var done: [String] = []
                for (label, installer) in Self.skillInstallers()
                where ![.userManaged, .installed].contains(installer.status(content: content)) {
                    try installer.install(content: content)
                    done.append("\(label) (\((installer.skillDir.path as NSString).abbreviatingWithTildeInPath))")
                }
                if !done.isEmpty {
                    message = "브라우저 스킬을 연결했습니다: " + done.joined(separator: ", ")
                        + ". 새로 시작하는 claude·codex 세션부터 abx로 브라우저를 씁니다."
                }
            } catch {
                message = "브라우저 스킬을 연결하지 못했습니다: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                if let message { self?.notice = message }
                self?.checkBrowserSkill()
                if chrome { self?.installBrowserChrome() }
            }
        }
    }

    private var chromeTask: Task<Void, Never>?

    /// 에이전트 전용 브라우저(Chrome for Testing)를 받는다(사용자가 "브라우저 연결하기"를 누를 때만). 이미 있으면 아무것도 안 한다.
    func installBrowserChrome() {
        guard chromeTask == nil else { return }
        let installer = BrowserInstaller(dir: BrowserBinding.browsersDir())
        guard installer.state() != .installed else {
            browserChrome = .ready
            return
        }
        browserChrome = .installing(0)
        // 받기·확인은 메인 밖에서, 상태는 메인에서만 바꾼다
        let report = MainThreadSink { [weak self] (state: BrowserChromeState) in
            guard let self else { return }
            if case .installing = state {
                if state != self.browserChrome { self.browserChrome = state } // 같은 퍼센트는 다시 알리지 않는다
                return
            }
            self.chromeTask = nil
            self.browserChrome = state
            if state == .ready {
                self.notice = "에이전트 전용 브라우저(Chrome for Testing \(installer.release.version))를 받았습니다. 새로 띄우는 브라우저부터 씁니다."
            }
        }
        chromeTask = Task.detached(priority: .utility) {
            do {
                try await installer.install { report.send(.installing(min(99, Int($0 * 100)))) }
                report.send(.ready)
            } catch {
                report.send(.failed(error.localizedDescription))
            }
        }
    }

    /// 메뉴 "브라우저 스킬 연결 해제…": 이 앱이 넣은 abx 스킬만 뺀다(직접 둔 것은 그대로)
    func disconnectBrowserSkill() {
        let paths = Self.skillInstallers().filter { $0.installer.ours }
            .map { ($0.installer.skillDir.path as NSString).abbreviatingWithTildeInPath }
        guard !paths.isEmpty else {
            notice = "브라우저 스킬: 이 앱이 넣은 것이 없습니다(직접 둔 스킬은 건드리지 않습니다)."
            return
        }
        let alert = NSAlert()
        alert.messageText = "브라우저 스킬 연결을 해제할까요?"
        alert.informativeText = """
            이 앱이 넣은 abx 스킬 폴더를 지웁니다:
            \(paths.joined(separator: "\n"))

            새로 시작하는 claude·codex 세션은 abx를 모르게 됩니다. 직접 둔 스킬은 그대로이고, 언제든 다시 연결할 수 있습니다.
            """
        alert.addButton(withTitle: "연결 해제")
        alert.addButton(withTitle: "취소")
        guard AppAlert.run(alert) == .alertFirstButtonReturn else { return }
        // 진행 중인 넣기가 있으면 그 뒤에(나중에 고른 것이 남는다)
        skillQueue.async { [weak self] in
            var message = "브라우저 스킬 연결을 해제했습니다."
            do {
                for (_, installer) in Self.skillInstallers() { try installer.uninstall() }
            } catch {
                message = "브라우저 스킬 연결을 해제하지 못했습니다: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self?.notice = message
                self?.checkBrowserSkill()
            }
        }
    }

    /// ~/.claude/settings.json 에 hook 을 넣는다(사용자가 누를 때만). 예전 이름(ClaudeTermDaemon·ClaudeSessions) hook 은 같이 뺀다.
    func connectHooks() {
        do {
            let backup = try hookInstaller.install()
            notice = "Claude Code에 연결했습니다. 새로 시작하는 claude 세션부터 적용됩니다."
                + (backup.map { "\n이전 설정 백업: \(($0.path as NSString).abbreviatingWithTildeInPath)" } ?? "")
        } catch {
            notice = "연결하지 못했습니다: \(error.localizedDescription)"
        }
        checkHooks()
    }

    let notifier = Notifier()
    /// 새 버전 알림(6시간마다 확인, 상태 줄 + 버전마다 한 번 macOS 알림)
    let updates = UpdateNotifier()
    /// 상태 줄의 Claude·Codex 요금제 사용량(2초 갱신에 얹음)
    let usage = UsageStore()
    /// 알림을 보낸 상태(세션별 "세션#상태 번호", 번호 없는 예전 기록은 "상태@시각") — 같은 상태로 두 번 보내지 않는다
    private var notified: [String: String] = [:]
    private var notifyPrimed = false

    func start() {
        checkHooks()
        checkBrowserSkill()
        editors.onTitleChange = { [weak self] in
            self?.pinDirtyPreviews() // 고치면(●) 미리보기가 아니다
            self?.host?.refreshTitles()
        }
        notifier.onOpen = { [weak self] pane in
            // 브라우저 넘김 알림은 그 화면의 브라우저에서 그 작업을 크게
            if let request = BrowserRequest.parse(notificationId: pane) { self?.openBrowser(owner: request.pane, choice: request.choice) }
            else { self?.focus(pane: pane) }
        }
        browserStore.panes = { [weak self] in
            (self?.rows ?? []).filter { !$0.dormant }.map(\.id)
        }
        browserStore.onChange = { [weak self] states in self?.browserChanged(states) }
        browserAuto.discovered = { [weak self] in self?.browserStore.snapshotHadPanes ?? false }
        browserAuto.sessionResting = { [weak self] id in
            switch self?.realRows.first(where: { $0.id == id })?.status {
            case .done, .idle: return true
            default: return false
            }
        }
        browserAuto.rest = { [weak self] id, seconds in self?.restEnded(id, unusedFor: seconds) }
        browserStore.start()
        // 쓰지 않는 브라우저 쉬게 하기(설정 → 브라우저): 1분마다 본다(시험: AGENTDECK_IDLE_REST_SECONDS 면 그 시간·5초마다)
        Timer.scheduledTimer(withTimeInterval: Self.idleRestOverride == nil ? 60 : 5, repeats: true) { [weak self] _ in self?.restIdleBrowsers() }
        notifier.start()
        // 새 버전: 알림 권한을 묻고 난 뒤에 확인을 시작한다(켜자마자 보낼 알림이 권한 전에 버려지지 않게)
        notifier.onUpdate = { [weak self] in self?.updates.presentUpdate() }
        notifier.onInstallUpdate = { [weak self] in self?.installUpdate() }
        updates.onInstall = { [weak self] in self?.installUpdate() }
        updates.onNewVersion = { [weak self] release in
            guard let self else { return }
            self.notifier.postUpdate(tag: UpdateNotifier.display(release.tag), current: self.updates.current,
                                     canInstall: self.updates.canSelfUpdate)
        }
        updates.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.markSeen() }
        // 별도 브라우저 창에서 세션 창으로 돌아옴
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil,
                                               queue: .main) { [weak self] note in
            if let self, note.object as? NSWindow === self.host?.view.window { self.markSeen() }
        }
        if let data = try? Data(contentsOf: Self.layoutURL),
           let saved = try? JSONDecoder().decode(Workspace.self, from: data) {
            workspace = saved
        }
        names.onChange = { [weak self] in self?.client.list() }
        client.onState = { [weak self] state in self?.apply(state) }
        // 임시 셸의 출력·종료는 작은 터미널 창으로, 나머지는 세션 화면으로
        client.onOutput = { [weak self] id, bytes, replay in
            if ScratchPane.isScratch(id) { self?.scratch.receive(id: id, bytes: bytes, replay: replay) }
            else { self?.host?.receive(id: id, bytes: bytes, replay: replay) }
        }
        client.onExited = { [weak self] id in
            if ScratchPane.isScratch(id) { self?.scratch.exited(id: id) } else { self?.host?.paneExited(id) }
        }
        client.onError = { [weak self] message in self?.lastError = message }
        client.onDisconnect = { [weak self] in
            self?.connected = false
            self?.link.disconnected()
            self?.host?.render()
        }
        if let error = DataLocation.migrationError { lastError = "예전 데이터를 새 위치로 옮기지 못했습니다(다음에 켤 때 다시 시도): \(error)" }
        reconnect()
        usage.refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        watchRequests()
    }

    // MARK: - `agentdeck` 명령의 요청(칸 배치·이름·그 칸으로 가기)

    /// 요청 파일 폴더(`term/requests`, SessionCore.AppRequestQueue — 왜 파일인지는 거기 주석)
    private let requests = AppRequestQueue()
    private var requestApplier = AppRequestApplier()
    private var requestSource: DispatchSourceFileSystemObject?

    /// 폴더에 파일이 생기면 바로 목록을 다시 받아 처리한다(2초 갱신을 기다리지 않게). 못 열면 2초 갱신이 처리한다.
    private func watchRequests() {
        requests.ensureDirectory()
        let fd = open(requests.dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.client.list() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        requestSource = source
    }

    /// 남겨진 요청을 처리한다(목록을 받을 때마다 — 칸이 데몬 목록에 나타난 것만). 배치 규칙은 SessionCore.AppRequestApplier(시험 가능한 순수 부분).
    /// - place: 새 칸을 부른 칸의 탭에 붙이고(앞서 앱이 새 탭으로 붙였으면 거기서 옮긴다) 이름을 직접 바꾼 이름으로 둔다.
    ///   부른 칸이 어느 탭에도 없으면 붙이지 않는다(`reconcile` 이 새 탭으로 붙인다).
    /// - focus: 그 칸이 있는 탭으로 가서 포커스하고 앱을 앞으로 가져온다.
    /// 처리한 파일은 지운다. 오래된(AppRequestQueue.ttl)·이상한 요청은 읽을 때 버려진다.
    private func applyRequests(to next: inout Workspace, live: Set<String>) -> (changed: Bool, activate: Bool) {
        let result = requestApplier.apply(requests.pending(), to: &next, live: live)
        for (pane, name) in result.names where names.userTitle(SessionNames.paneKey(pane)) != name {
            names.setUserTitle(SessionNames.paneKey(pane), name)
        }
        for item in result.done { requests.remove(item) }
        return (result.changed, result.activate)
    }

    /// 데몬에 붙는다(없으면 띄운다). 메인 스레드 밖에서 하고 끝나면 화면을 붙인다. 붙는 중이거나 실패 뒤 기다리는 동안은 넘어간다.
    /// force: 사용자가 새 화면을 열 때처럼 기다리던 간격을 건너뛴다.
    func reconnect(force: Bool = false) {
        guard !relocating, !client.isConnected else { return }
        if link.isConnected { link.disconnected() } // 끊김 알림보다 먼저 왔다
        guard link.canAttempt(now: Date(), force: force) else { return }
        // 붙어 있던 예전 데몬이 끝났다(그 화면들도 함께) → 이제 옮길 수 있다
        if DataLocation.mode == .legacy, !DataLocation.daemonAlive(termDir: TermPaths.home) {
            relocate()
        }
        link.begin(now: Date(), force: force)
        retryTimer?.invalidate()
        retryTimer = nil
        connected = false
        host?.render() // 터미널 자리에 "세션 데몬 연결 중…"
        // 예전 데몬에 붙는 동안은 새 데몬을 띄우지 않는다(같은 폴더에 데몬 둘)
        client.connect(launch: DataLocation.mode != .legacy) { [weak self] result in self?.finishConnect(result) }
    }

    private func finishConnect(_ result: DaemonConnector.Result) {
        guard link.isConnecting else { return } // 그사이 지금 옮기기 등으로 끊었다
        let delay = link.finish(result, now: Date())
        switch result {
        case .connected(_, let route):
            connected = true
            if route == .existingDirect {
                DataLocation.log("이미 돌던 데몬이 launchd 작업이 아님(예전 방식으로 뜸) — 앱을 강제 종료하면 세션이 함께 끝날 수 있음")
            }
            // 다시 붙었으면 배치가 그대로여도 화면을 새로 만들어 붙인다(끊길 때 화면을 모두 버렸으므로)
            reconciled = false
            client.list()
            // 화면은 목록을 받은 뒤(show) 그린다 — 맞춰 보기 전에 저장된 배치로 붙지 않게
            let pending = whenConnected
            whenConnected = []
            pending.forEach { $0() }
        case .failed(let message):
            connected = false
            whenConnected = []
            DataLocation.log("데몬에 연결하지 못함(\(link.failures)번째): \(message) — \(Int(delay ?? 0))초 뒤 다시 시도")
            if let delay {
                let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                    self?.retryTimer = nil
                    self?.reconnect()
                }
                RunLoop.main.add(timer, forMode: .common)
                retryTimer = timer
            }
            host?.render()
        }
    }

    /// 터미널 자리·목록에 보이는 연결 상태(붙어 있으면 nil)
    var connectionStatusText: String? {
        if connected { return nil }
        if relocating { return "새 위치로 옮기는 중…" }
        switch link.phase {
        case .failed: return "세션 데몬에 연결하지 못했습니다 — 잠시 뒤 다시 시도합니다"
        default: return "세션 데몬 연결 중…"
        }
    }

    // MARK: - 예전 데몬 → 새 위치

    /// 상태 줄 "지금 옮기기…": 예전 데몬을 끄고(열린 셸·claude·codex 가 멈춤) 데이터를 새 위치로 옮긴 뒤 새 데몬을 띄운다.
    /// 화면은 "꺼짐"으로 남고 탭을 열면 claude·codex 는 같은 대화로 되살아난다(데몬이 바뀐 것과 같은 길).
    func moveToNewLocation() {
        guard DataLocation.mode == .legacy, !relocating else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "지금 새 위치로 옮길까요?"
        alert.informativeText = """
            예전 데몬을 끄고 데이터(세션 기록·탭 배치·이름·spaces·설정)를 \
            ~/Library/Application Support/\(DataLocation.folderName)으로 옮깁니다.

            지금 실행 중인 셸·claude·codex가 모두 멈춥니다(셸에서 실행 중이던 작업도 끝납니다). \
            세션은 "꺼짐"으로 남고, 탭을 열면 claude·codex는 같은 대화로 되살아납니다(--resume).

            옮기지 않아도 앱을 다시 켤 때 예전 데몬이 끝나 있으면(재부팅 등) 자동으로 옮깁니다.
            """
        alert.addButton(withTitle: "옮기기")
        alert.addButton(withTitle: "취소")
        guard AppAlert.run(alert) == .alertFirstButtonReturn else { return }
        relocating = true
        host?.rememberEditorCursors()
        saveLayoutNow()
        // 끄는 동안 오는 목록(화면이 하나씩 끝남)으로 배치에서 화면이 빠지지 않게 먼저 끊는다
        client.disconnect()
        link.reset()
        whenConnected = []
        retryTimer?.invalidate()
        retryTimer = nil
        connected = false
        host?.render()
        let legacyTerm = TermPaths.home
        DataLocation.log("지금 옮기기: 예전 데몬을 끈다")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let stopped = DataLocation.stopDaemon(termDir: legacyTerm)
            usleep(1_000_000) // 끝나며 도는 hook(SessionEnd 등)이 예전 폴더에 다 적게
            DispatchQueue.main.async {
                guard let self else { return }
                self.relocating = false
                if stopped {
                    self.relocate()
                } else {
                    DataLocation.log("예전 데몬을 끄지 못해 옮기지 않음")
                    self.lastError = "예전 데몬을 끄지 못해 옮기지 않았습니다. 앱을 다시 켜 보세요."
                }
                self.reconnect()
            }
        }
    }

    /// 예전 데몬이 끝났을 때: 위치를 다시 정하고(데몬이 없으면 옮긴다) 그 뒤로는 새 위치에 저장한다.
    /// 메모리에 있는 배치·이름·spaces 는 그대로 이어지고, 저장 경로만 바뀐다(옮긴 파일과 같은 내용).
    private func relocate() {
        saveLayoutNow() // 미뤄 둔 배치 저장을 옮기기 전 위치에 마저 쓴다
        DataLocation.prepareForApp()
        legacyDaemon = DataLocation.mode == .legacy
        migrationPending = DataLocation.migrationPending
        if let error = DataLocation.migrationError { lastError = "예전 데이터를 새 위치로 옮기지 못했습니다(다음에 켤 때 다시 시도): \(error)" }
        saveLayoutNow()
    }

    private func tick() {
        appFootprint = Memory.footprint()
        usage.refresh()
        if client.isConnected { client.list() } else { reconnect() }
    }

    // MARK: - 데몬 목록 → 목록·배치

    /// 기록 읽기·대화 제목 읽기·폴더 확인은 파일을 읽으므로 메인 스레드 밖에서 한다(입력·화면 그리기가 끊기지 않게).
    private let worker = DispatchQueue(label: "AgentDeck.rows", qos: .utility)

    private func apply(_ state: DaemonState) {
        daemonHasBrowser = state.supports(DaemonState.browserFeature)
        daemonHasCli = state.supports(DaemonState.cliFeature)
        daemonFootprint = state.footprint
        appFootprint = Memory.footprint()
        let seen = seenDone
        #if DEBUG
        let fakeStates = debugFakeStates
        #endif
        let dormant = workspace.allPanes.filter { workspace.dormant.contains($0) }.compactMap { id in
            workspace.recipes[id].map { (id, $0) }
        }
        // 임시 셸(작은 터미널)은 여기서 떼어 낸다 — 이 아래의 목록·탭 맞추기·알림·배지·상태 추적·되살리기에는 보통 화면만 들어간다
        let (regularPanes, scratchInfos) = ScratchPane.split(state.panes) { $0.id }
        worker.async { [weak self] in
            guard let self else { return }
            var newRows = self.makeRows(regularPanes, seen: seen) + dormant.map { self.dormantRow(id: $0.0, recipe: $0.1) }
            let agents = self.scanAgents(newRows)
            newRows = Self.applyCodexOrchestration(newRows, agents: agents)
            // 시험용 덧씌움(`fake-session-states`)은 보이는 목록·묶음에만 — 알림·Dock 배지·"봤음"·되살리기 정보는 진짜 줄(newRows)로만 만든다
            var displayRows = newRows
            #if DEBUG
            displayRows = Self.applyDebugFakeStates(newRows, fake: fakeStates)
            #endif
            let newGroups = Self.makeGroups(displayRows, agents: agents)
            DispatchQueue.main.async {
                self.show(newRows, display: displayRows, newGroups, daemonPid: state.pid, instance: state.instance)
                self.updateScratch(scratchInfos, liveOwners: Set(newRows.map(\.id)))
            }
        }
    }

    /// 임시 셸 목록을 받아 둔다. 주인 화면이 없어진(닫힌) 임시 셸은 끝낸다.
    private func updateScratch(_ panes: [PaneInfo], liveOwners: Set<String>) {
        let orphans = ScratchPane.orphans(panes.map(\.id), liveOwners: liveOwners)
        for id in orphans where !scratchKilled.contains(id) {
            scratchKilled.insert(id)
            client.kill(id)
        }
        scratchKilled.formIntersection(panes.map(\.id))
        let next = Dictionary(panes.filter { !orphans.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        scratchPanes = next
        scratch.stateChanged()
        onScratchChanged?() // 작은 터미널 버튼의 점·제목의 폴더(2초마다, 가볍다)
    }

    /// worker 에서만 부른다(titles 도 worker 에서만 쓴다)
    private func makeRows(_ panes: [PaneInfo], seen: [String: WorkStateRules.Seen] = [:]) -> [PaneRow] {
        // 화면 ↔ 세션 짝짓기(화면 ID → 부모 프로세스 계보 → tty)·작업 폴더·작업 상태는 PaneStateReader 가 읽는다.
        let readings = stateReader.read(panes, seen: seen, transcriptFallback: { [unowned self] id in self.titles[id]?.path })
        return readings.map { reading -> PaneRow in
            let pane = reading.pane
            let session = reading.session
            let cwd = reading.cwd
            var row = PaneRow(pane: pane, session: session, name: name(pane: pane, session: session, cwd: cwd),
                              cwd: cwd, git: GitWorktrees.locate(cwd),
                              claudeArgs: session.flatMap { ProcessUtil.arguments($0.pid) }.map(PaneRecipe.keptArgs))
            if let match = reading.codex {
                row.codex = match.session
                row.codexArgs = CodexArguments.keptArgs(match.args)
                row.codexHome = match.home.path
                if let codex = match.session {
                    row.name = PaneNaming.codexName(userTitle: names.userTitle("codex:" + codex.id),
                                                    paneUserTitle: names.userTitle(SessionNames.paneKey(pane.id)),
                                                    title: codex.title, folder: (cwd as NSString).lastPathComponent)
                    row.status = WorkStatus(state: reading.state, message: reading.message)
                    if row.status == .unknown { row.status = .codexUnknown }
                    row.statusAt = reading.at
                    row.statusSeq = reading.seq
                } else { row.status = .codexUnknown }
            } else if session != nil {
                row.status = WorkStatus(state: reading.state, message: reading.message, background: reading.background)
                row.statusAt = reading.at
                row.statusSeq = reading.seq
            } else {
                row.status = row.isClaude ? .unknown : .none
            }
            return row
        }
    }

    /// 실행 중인 claude 의 하위 에이전트를 10초에 한 번 훑는다(worker 에서)
    private func scanAgents(_ rows: [PaneRow]) -> [SubagentActivity] {
        let live = rows.filter { !$0.dormant }
        let targets = live.map { AgentScanTarget(paneId: $0.id, session: $0.session, codex: $0.codex, codexHome: $0.codexHome) }
        let git = Dictionary(live.map { ($0.id, $0.git) }, uniquingKeysWith: { first, _ in first })
        return agentScanner.scan(targets, worktrees: { id in
            (git[id] ?? nil).map { GitWorktrees.list($0).filter { !$0.isMain }.map(\.path) } ?? []
        }, codexReader: stateReader.codexScanner.reader)
    }

    #if DEBUG
    /// 시험 전용(`fake-session-states`): 화면 ID → 보여 줄 종류·상태. 메모리에만 있고 아무것도 저장하지 않으며(되살리기 정보는 session·codex 에서만 만든다),
    /// 진짜 claude·codex 를 띄우지 않는다. 디버그 빌드에서만 컴파일된다.
    var debugFakeStates: [String: (kind: SessionKind, status: WorkStatus)] = [:]

    static func applyDebugFakeStates(_ rows: [PaneRow], fake: [String: (kind: SessionKind, status: WorkStatus)]) -> [PaneRow] {
        guard !fake.isEmpty else { return rows }
        return rows.map { row in
            guard !row.dormant, let entry = fake[row.id] else { return row }
            var row = row
            row.dormantClaude = entry.kind == .claude
            row.dormantCodex = entry.kind == .codex
            row.status = entry.status
            row.statusAt = Date()
            return row
        }
    }
    #endif

    /// 폴더(저장소)별로 묶는다. 처음 나온 순서를 지키고, 저장소는 작업 트리 목록을 함께 보여 준다.
    /// 하위 에이전트는 일하는 작업 트리 아래에, 작업 트리를 모르면 띄운 claude 줄 아래에 붙인다.
    static func makeGroups(_ rows: [PaneRow], agents: [SubagentActivity] = []) -> [FolderGroup] {
        let rows = rows.map { row -> PaneRow in
            var row = row
            row.agents = agents.filter { $0.paneId == row.id && $0.worktreePath == nil }
            return row
        }
        var order: [String] = []
        var byKey: [String: [PaneRow]] = [:]
        var locations: [String: GitLocation] = [:]
        for row in rows {
            let key = row.git?.repoRoot ?? (row.cwd as NSString).standardizingPath
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(row)
            if let git = row.git, locations[key] == nil { locations[key] = git }
        }
        return order.map { key in
            let members = byKey[key] ?? []
            guard let location = locations[key] else {
                return FolderGroup(path: key, isGit: false, sections: [
                    WorktreeSection(path: key, name: (key as NSString).lastPathComponent, branch: nil, isMain: true,
                                    isClaude: false, rows: members),
                ])
            }
            let worktrees = GitWorktrees.list(location)
            let known = Set(worktrees.map(\.path))
            let sections = worktrees.map { tree in
                WorktreeSection(path: tree.path, name: tree.name, branch: tree.branch, isMain: tree.isMain,
                                isClaude: tree.isClaude, rows: members.filter {
                                    let root = $0.git?.worktreeRoot ?? key
                                    return root == tree.path || (tree.isMain && !known.contains(root))
                                }, agents: tree.isMain ? [] : agents.filter { $0.worktreePath == tree.path })
            }
            return FolderGroup(path: key, isGit: true, sections: sections)
        }
    }

    /// newRows = 진짜 줄(알림·배지·되살리기 정보), displayRows = 보이는 줄(시험용 덧씌움이 없으면 같다)
    private func show(_ newRows: [PaneRow], display displayRows: [PaneRow], _ newGroups: [FolderGroup], daemonPid: Int32, instance: String?) {
        let statusChanged = realRows.map(\.status) != newRows.map(\.status) || realRows.map(\.id) != newRows.map(\.id)
        realRows = newRows
        if statusChanged { browserAuto.sessionsChanged() } // 턴이 끝났거나 다시 시작했다(끝나면 끄기)
        restarter.update(newRows)
        if displayRows != rows {
            rows = displayRows
            host?.refreshTitles()
        }
        // 세션 목록을 처음 받음: 브라우저 상태를 한 번 더 내보내게 해서 자동 열기의 "처음 본 것" 기준을 이 목록으로 잡는다
        if !browserAuto.isPrimed, connected, newRows.contains(where: { !$0.dormant }) { browserStore.publishNext() }
        notifyAttention(newRows)
        markSeen()
        updateDockBadge()
        if newGroups != groups { groups = newGroups }
        let activities = newGroups.flatMap { group in group.sections.flatMap { $0.agents + $0.rows.flatMap(\.agents) } }
        if activities != agentActivities || !agentsKnown {
            agentActivities = activities
            agentsKnown = true
            if !workspace.agentPanes.isEmpty {
                host?.refreshTitles()
                closeFinishedAgentPanes()
            }
        }
        let live = newRows.filter { !$0.dormant }.map(\.id)
        if live.contains(where: { reviveFailedAt[$0] != nil }) { lastError = nil } // 다시 시도해 되살아났다
        live.forEach { awaiting[$0] = nil; reviveFailedAt[$0] = nil }
        let failed = awaiting.filter { Date().timeIntervalSince($0.value) > Self.createTimeout }.map(\.key)
        failed.forEach { awaiting[$0] = nil }
        closing.formIntersection(live)
        var next = workspace
        // 만들지 못한 화면: 되살리던 것은 다시 "꺼짐"으로(탭을 다시 열면 재시도), 새로 만들던 것은 뺀다
        for id in failed where next.allPanes.contains(id) {
            if next.recipes[id] != nil {
                next.dormant.insert(id)
                reviveFailedAt[id] = Date()
                lastError = "세션을 되살리지 못했습니다. 잠시 뒤 탭을 다시 열면 다시 시도합니다."
            } else {
                next.forget(pane: id)
                lastError = "새 세션을 만들지 못했습니다."
            }
        }
        let requested = applyRequests(to: &next, live: Set(live))
        var changed = next.reconcile(live: live, keep: Set(awaiting.keys), ignore: closing,
                                     daemonPid: daemonPid, daemonInstance: instance) || !failed.isEmpty || requested.changed
        // 되살리기 정보: 지금 폴더, claude 세션, 실행 옵션
        for row in newRows where !row.dormant && next.allPanes.contains(row.id) {
            var recipe = PaneRecipe(cwd: row.cwd, sessionId: row.session?.sessionId, claudeArgs: row.claudeArgs,
                                    codexSessionId: row.codex?.id, codexArgs: row.codexArgs, codexHome: row.codexHome)
            // 되살린 직후 claude 가 아직 안 떴으면(세션 기록 전) 원래 세션을 지우지 않는다
            if recipe.sessionId == nil, recipe.codexSessionId == nil, let old = next.recipes[row.id],
               old.sessionId != nil || old.codexSessionId != nil,
               (row.isCodex && old.codexSessionId != nil) || revivedAt[row.id].map({ Date().timeIntervalSince($0) < 60 }) == true
               || restarter.isRestarting(row.id) {
                recipe.sessionId = old.sessionId
                recipe.claudeArgs = old.claudeArgs
                recipe.codexSessionId = old.codexSessionId
                recipe.codexArgs = old.codexArgs
                recipe.codexHome = old.codexHome
            }
            if row.session != nil || row.codex != nil { revivedAt[row.id] = nil }
            if next.recipes[row.id] != recipe {
                next.recipes[row.id] = recipe
                changed = true
            }
        }
        let first = !reconciled
        reconciled = true
        let newlyDormant = next.dormant != workspace.dormant
        if changed || first { setWorkspace(next, render: true) }
        applyCollapsePolicy()
        if requested.activate, !AgentDeckEnv.isOn("NO_ACTIVATE") {
            NSApp.activate(ignoringOtherApps: true)
            (NSApp.windows.first { $0.canBecomeMain && $0.isVisible } ?? NSApp.windows.first)?.makeKeyAndOrderFront(nil)
        }
        if newlyDormant { client.list() } // 꺼진 화면을 목록에 바로 보이게
    }

    /// 덧씌우지 않은 진짜 목록(`rows` 는 보이는 목록 — 시험용 덧씌움이 없으면 같다). 알림·배지·"봤음" 판단은 이것으로.
    private var realRows: [PaneRow] = []

    /// 화면에서 확인한 "완료"의 시각(세션별). 이보다 늦은 완료만 "완료"로, 아니면 "쉬는 중"으로 보인다.
    /// 앱을 켤 때 `term/seen.json` 에서 읽어 이어 간다(`agentdeck` 명령과 앱의 완료·쉬는 중 표시가 같게).
    private var seenDone: [String: WorkStateRules.Seen] = SeenStore.load()

    /// Codex: 부모가 턴을 마쳤는데 하위 에이전트(spawn)가 아직 일하면 "오케스트레이션 중"(하위 훑기 10초 주기의 결과로)
    static func applyCodexOrchestration(_ rows: [PaneRow], agents: [SubagentActivity]) -> [PaneRow] {
        rows.map { row in
            guard let codex = row.codex, !row.dormant else { return row }
            switch row.status {
            case .done, .idle, .orchestrating: break
            default: return row
            }
            let running = AgentActivityScanner.runningCodexChildren(of: codex.id, in: agents)
            var row = row
            if running > 0 { row.status = .orchestrating(agents: running, shells: 0) }
            return row
        }
    }

    /// 꺼진 화면 대화 파일에서 읽은 제목(세션당 한 번만 읽는다 — 매번 읽으면 2초마다 최대 16MB 를 읽게 된다). worker 전용.
    private var dormantTitles: [String: String?] = [:]

    /// 사람이 지금 보고 있는 세션 칸: 앱이 앞에 있고 세션 창이 주 창(별도 브라우저 창을 보고 있지 않음)이며 보이고,
    /// 포커스 칸의 세션 칸이 지금 탭에 보일 때(Workspace.watchedSessionPane)
    var watchedSessionId: String? {
        guard NSApp.isActive, let window = host?.view.window, window.isMainWindow, window.isVisible, !window.isMiniaturized
        else { return nil }
        return workspace.watchedSessionPane
    }

    /// 지금 보고 있는 화면의 "완료"는 확인한 것으로 친다(watchedSessionId)
    func markSeen() {
        guard let id = watchedSessionId, let row = realRows.first(where: { $0.id == id }), row.status == .done,
              let sid = row.statusSessionId, let at = row.statusAt,
              !WorkStateRules.isSeen(seenDone[sid], seq: row.statusSeq, at: at)
        else { return }
        seenDone[sid] = WorkStateRules.Seen(seq: row.statusSeq, at: at)
        SeenStore.save(seenDone) // `agentdeck` 명령이 같은 "쉬는 중" 판단을 하도록(읽기만 한다)
        notifier.clear(paneId: id)
        client.list() // 바로 "쉬는 중"으로 다시 그린다
    }

    /// 입력 대기·완료·오류로 바뀐 화면을 알린다. 지금 보고 있는 화면은 알리지 않는다.
    /// 앱을 켠 직후의 첫 목록은 지금 상태로 기억만 하고 알리지 않는다(켤 때마다 알림이 쏟아지지 않게).
    private func notifyAttention(_ rows: [PaneRow]) {
        for row in rows where !row.dormant {
            guard let sid = row.statusSessionId, let at = row.statusAt, row.status.needsAttention else { continue }
            // 시각만 보면(초 단위 저장) 같은 초에 입력 대기 → 완료가 이어질 때 완료 알림이 빠진다 → 상태 번호로
            let key = WorkStateRules.notificationKey(sessionId: sid, seq: row.statusSeq, state: row.status.debugName, at: at)
            guard notified[sid] != key else { continue }
            notified[sid] = key
            guard notifyPrimed else { continue }
            let watching = row.id == watchedSessionId
            guard !watching, let label = row.status.label else { continue }
            if AgentDeckEnv.isOn("DEBUG") { // 시험: 알림을 끈 채(NO_NOTIFY) 무엇을 알렸을지 찍는다
                print("notify \(label) · \(row.name) pane=\(row.id.prefix(4)) key=\(key)")
                fflush(stdout)
            }
            notifier.post(title: "\(label) · \(row.name)", body: row.status.detail ?? row.cwd,
                          paneId: row.id, key: key)
        }
        notifyPrimed = true
    }

    /// Dock 아이콘에 확인이 필요한 화면 수
    private func updateDockBadge() {
        // 터미널이 기다리는 화면과 브라우저가 기다리는 화면을 합쳐 한 번씩만 센다
        let waiting = Set(realRows.filter { !$0.dormant && $0.status.needsAttention }.map(\.id))
            .union(paneBrowsers.compactMap { BrowserIndicator($0.value)?.needsAttention == true ? $0.key : nil })
        let count = waiting.count
        let label = count > 0 ? "\(count)" : nil
        if NSApp.dockTile.badgeLabel != label {
            NSApp.dockTile.badgeLabel = label
            if AgentDeckEnv.isOn("DEBUG") { print("dock-badge \(label ?? "-")"); fflush(stdout) }
        }
    }

    /// 꺼진 화면의 목록 줄(worker 에서)
    private func dormantRow(id: String, recipe: PaneRecipe) -> PaneRow {
        let pane = PaneInfo(id: id, title: "", cwd: recipe.cwd, pid: 0, tty: nil, foreground: nil, cols: 0, rows: 0,
                            bufferedBytes: 0, createdAt: Date(timeIntervalSince1970: 0))
        var name = (recipe.cwd as NSString).lastPathComponent
        if let sid = recipe.codexSessionId {
            let reader = codexScanner.reader(URL(fileURLWithPath: recipe.codexHome ?? CodexSessions.defaultHome.path))
            name = names.userTitle("codex:" + sid) ?? reader.session(sid).map {
                $0.title.isEmpty ? name : SessionNaming.preview(of: $0.title)
            } ?? name
        } else if let sid = recipe.sessionId {
            if let titled = names.userTitle(SessionNames.sessionKey(sid)) ?? names.savedAutoTitle(session: sid) {
                name = titled
            } else {
                if dormantTitles[sid] == nil {
                    var title: String?
                    if let path = TranscriptReader.locate(sessionId: sid) {
                        let summary = TranscriptReader.read(path: path)
                        if let custom = summary.customTitle, !SessionNaming.isAutomatic(custom, cwd: recipe.cwd) { title = custom }
                        else { title = summary.aiTitle }
                    }
                    dormantTitles[sid] = .some(title)
                }
                if let title = dormantTitles[sid] ?? nil { name = title }
            }
        } else if let user = names.userTitle(SessionNames.paneKey(id)) {
            name = user
        }
        return PaneRow(pane: pane, session: nil, name: name, cwd: recipe.cwd, git: GitWorktrees.locate(recipe.cwd),
                       claudeArgs: recipe.claudeArgs, codexArgs: recipe.codexArgs, codexHome: recipe.codexHome,
                       dormantCodex: recipe.codexSessionId != nil, dormantCodexSessionId: recipe.codexSessionId, dormant: true, dormantClaude: recipe.sessionId != nil)
    }

    /// 꺼진 화면을 같은 자리(같은 ID)에 되살린다. 탭을 열어 화면이 보이게 될 때 부른다(한꺼번에 다 띄우지 않게).
    /// claude 세션이 있었으면 그 셸에서 `claude --resume <세션>` 을 원래 옵션으로 실행한다.
    @discardableResult
    func revive(_ ids: [String]) -> [String] {
        let targets = ids.filter { id in
            workspace.dormant.contains(id) && (reviveFailedAt[id].map { Date().timeIntervalSince($0) > 30 } ?? true)
        }
        guard !targets.isEmpty, client.isConnected else { return [] }
        let size = host?.estimatedSize(splitting: nil) ?? (cols: 120, rows: 36)
        var next = workspace
        for id in targets {
            guard let recipe = next.recipes[id] else { continue }
            // 대화를 한 번도 안 한 세션은 대화 파일이 없어 이어 열 수 없다 → 셸만
            // 시험용: AGENTDECK_RESUME_PREFIX="echo" 면 실제 claude 대신 명령만 찍는다(대화 파일 확인도 건너뜀)
            let testPrefix = AgentDeckEnv.value("RESUME_PREFIX")
            let codexExists = recipe.codexSessionId.flatMap { sid in
                CodexSessions(home: URL(fileURLWithPath: recipe.codexHome ?? CodexSessions.defaultHome.path)).session(sid)
            } != nil
            let resumable = testPrefix != nil || codexExists || (recipe.sessionId.map { TranscriptReader.locate(sessionId: $0) != nil } ?? false)
            let command = recipe.resumeCommand.map { (testPrefix.map { $0 + " " } ?? "") + $0 + "\n" }
            let cwd = FileManager.default.fileExists(atPath: recipe.cwd) ? recipe.cwd : NSHomeDirectory()
            awaiting[id] = Date()
            revivedAt[id] = Date()
            client.create(CreateRequest(id: id, cwd: cwd, cols: size.cols, rows: size.rows,
                                        input: resumable ? command : nil))
            next.dormant.remove(id)
        }
        workspace = next // 그리는 중에 불리므로 다시 그리기는 하지 않는다
        saveLayout()
        client.list()
        return targets
    }

    /// 화면 이름 하나로 정하기(worker 에서). 앞의 것이 있으면 그것을 쓴다:
    /// 1. 이 앱에서 직접 바꾼 이름
    /// 2. 사람이 붙인 claude 세션 이름(/rename, `claude -n`) — claudec 처럼 "<폴더>@<브랜치>" 로 기계적으로 붙인 이름은 빼고
    /// 3. claude 가 스스로 붙인 제목(ai-title)
    /// 4. 첫 질문으로 지은 제목(Orca 처럼). 짓는 동안은 첫 질문 앞부분
    /// 5. 기계적으로 붙은 이름, 그것도 없으면 폴더 이름
    private func name(pane: PaneInfo, session: SessionRecord?, cwd: String) -> String {
        let folder = (cwd as NSString).lastPathComponent
        guard let session else { return names.userTitle(SessionNames.paneKey(pane.id)) ?? folder }
        if let user = names.userTitle(SessionNames.sessionKey(session.sessionId)) { return user }
        let path = session.transcriptPath ?? TranscriptReader.locate(sessionId: session.sessionId)
        var summary = TranscriptSummary()
        if let path {
            let previous = titles[session.sessionId].flatMap { $0.path == path ? $0.cursor : nil }
            let cursor = TranscriptReader.update(path: path, cursor: previous)
            titles[session.sessionId] = (path, cursor)
            summary = cursor.summary
        }
        // 이름 정하기 순서는 SessionCore.PaneNaming(`agentdeck list` 와 같다)
        return PaneNaming.claudeName(userTitle: nil, summary: summary, sessionCwd: session.cwd, folder: folder,
                                     firstPrompt: { path.flatMap { firstPrompt(session: session.sessionId, path: $0) } },
                                     autoTitle: { names.autoTitle(session: session.sessionId, prompt: $0) })
    }

    private func firstPrompt(session id: String, path: String) -> String? {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.uint64Value ?? 0
        if let known = firstPrompts[id], known.prompt != nil || known.size == size { return known.prompt }
        // 앞 2MB 안에 질문이 없던 큰 파일(이어 하기 요약으로 시작하는 세션 등)은 다시 읽지 않는다
        if let known = firstPrompts[id], known.size >= 2 << 20 { return nil }
        let prompt = TranscriptReader.firstPrompt(path: path)
        firstPrompts[id] = (prompt, size)
        return prompt
    }

    func row(_ id: String) -> PaneRow? { rows.first { $0.id == id } }

    func tabTitle(_ tab: TabState) -> String {
        paneLabel(tab.focused)
    }

    /// 분할 테두리 제목(탭·목록과 같은 이름). 편집기는 파일 이름, 저장 안 했으면 뒤에 ●.
    /// 하위 에이전트 칸은 세션이 아니므로 부모 세션 이름을 돌려준다(탭 제목·창 제목이 칸에 포커스가 있어도 세션 것) — 칸 테두리 글은 `agentPaneHead`.
    func paneLabel(_ id: String) -> String {
        if let recipe = workspace.agentPanes[id] { return paneLabel(recipe.ownerPaneID) }
        if EditorPane.isEditor(id) {
            let name = workspace.editors[id].map { ($0.path as NSString).lastPathComponent } ?? "…"
            return editors.isDirty(id) ? name + " ●" : name
        }
        return row(id)?.title ?? "…"
    }

    /// 이름 바꾸기(빈 칸이면 자동 이름으로 돌아간다)
    func rename(pane id: String) {
        guard !LocalPane.isLocal(id), let row = row(id) else { return }
        let alert = NSAlert()
        alert.messageText = "이름 바꾸기"
        alert.informativeText = "탭·목록·분할 테두리에 함께 보입니다. 비우면 자동 이름(첫 질문으로 지은 제목)으로 돌아갑니다."
        let field = NSTextField(string: names.userTitle(row.nameKey) ?? row.name)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        names.setUserTitle(row.nameKey, field.stringValue)
        client.list() // 새 이름으로 목록을 다시 만든다
    }

    func renameFocused() {
        if let id = focusedSessionId { rename(pane: id) }
    }

    // MARK: - 배치 바꾸기

    private var saveWork: DispatchWorkItem?

    /// render: 보일 화면이 바뀌었으면 true(뷰를 새로 만든다), 포커스·비율만 바뀌었으면 false
    private func setWorkspace(_ next: Workspace, render: Bool) {
        var next = next
        next.tidyCollapsed() // 포커스가 접은 화면으로 가면 펼친다
        let before = workspace
        // 펼쳐진 화면(칩·모두 펼치기·목록에서 고름)은 상태가 바뀔 때까지 자동으로 다시 접지 않는다
        let wasCollapsed = Set(before.tabs.flatMap(\.collapsed)).subtracting(next.tabs.flatMap(\.collapsed))
        collapsePolicy.expandedByUser(wasCollapsed.filter(next.allPanes.contains).sorted())
        collapsePolicy.focusChanged(Set(before.tabs.map(\.focused)).symmetricDifference(next.tabs.map(\.focused)))
        workspace = next
        if before.selectedTab?.focused != next.selectedTab?.focused, let id = next.selectedTab?.focused {
            paneRecent[id] = Date()
            paneRecent = paneRecent.filter { next.allPanes.contains($0.key) }
        }
        if render || before.selectedTab?.visibleRoot != next.selectedTab?.visibleRoot
            || before.tabs.count != next.tabs.count {
            host?.render()
        } else {
            host?.focusChanged()
        }
        saveLayout()
        markSeen() // 탭·화면을 옮겨 "완료"를 보게 됐으면 확인 처리
    }

    /// 앱을 끌 때: 미뤄 둔 배치 저장을 바로 쓴다
    func saveLayoutNow() {
        saveWork?.cancel()
        saveWork = nil
        if let data = try? JSONEncoder().encode(workspace) { try? data.write(to: Self.layoutURL, options: .atomic) }
    }

    /// 끌어서 비율을 바꾸는 동안 매번 쓰지 않게 잠시 모았다 쓴다
    private func saveLayout() {
        saveWork?.cancel()
        let data = try? JSONEncoder().encode(workspace)
        let work = DispatchWorkItem { [url = Self.layoutURL] in try? data?.write(to: url, options: .atomic) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func updateSelectedTab(render: Bool = false, _ change: (inout TabState) -> Void) {
        guard let index = workspace.selectedIndex else { return }
        var next = workspace
        change(&next.tabs[index])
        setWorkspace(next, render: render)
    }

    /// 목록에서 고르거나 화면을 눌렀을 때: 그 화면이 있는 탭으로 가서 포커스
    func focus(pane id: String, fromClick: Bool = false) {
        guard let index = workspace.tabIndex(containing: id) else { return }
        var next = workspace
        next.selected = next.tabs[index].id
        if next.tabs[index].focused != id {
            next.tabs[index].focused = id
            // 크게 보던 중 다른 화면을 고르면 크게 보기를 푼다
            if !fromClick { next.tabs[index].zoomed = false }
        }
        guard next != workspace else { return }
        setWorkspace(next, render: false)
    }

    /// 새 화면. command 가 있으면 셸이 뜬 뒤 입력한다. split 이 있으면 지금 화면을 나눠 넣고, 없으면 새 탭.
    func newPane(cwd: String? = nil, command: String? = nil, split axis: SplitAxis? = nil) {
        if !client.isConnected {
            // 붙은 뒤에 연다(예전 데몬이 끝났으면 옮기고 새 데몬을 띄운다 — 몇 초 걸릴 수 있어 기다리지 않는다)
            whenConnected.append { [weak self] in self?.newPane(cwd: cwd, command: command, split: axis) }
            reconnect(force: true)
            return
        }
        let cwd = cwd ?? focusedCwd ?? NSHomeDirectory()
        let size = host?.estimatedSize(splitting: axis) ?? (cols: 120, rows: 36)
        let id = UUID().uuidString
        awaiting[id] = Date()
        client.create(CreateRequest(id: id, cwd: cwd, cols: size.cols, rows: size.rows,
                                    input: command.map { $0 + "\n" }))
        var next = workspace
        if let axis, let index = next.selectedIndex {
            var tab = next.tabs[index]
            tab.root = tab.root.splitting(tab.focused, with: id, axis: axis)
            tab.focused = id
            tab.zoomed = false
            next.tabs[index] = tab
        } else {
            let tab = TabState(root: .pane(id), focused: id)
            let at = next.selectedIndex.map { $0 + 1 } ?? next.tabs.count
            next.tabs.insert(tab, at: at)
            next.selected = tab.id
        }
        setWorkspace(next, render: true)
        client.list()
    }

    /// "지금 업데이트"(업데이트 창·알림 단추): 새 탭에서 설치 명령(`UpdateCheck.selfUpdateCommand`)을 돌린다.
    /// 그 셸은 데몬이 붙잡으므로 설치 스크립트가 이 앱을 꺼도 이어지고, 다 되면 새 앱이 열리고 탭이 닫힌다(실패하면 탭에 이유가 남는다).
    /// 앱이 꺼질 때 저장 안 한 편집기를 물으면 설치가 막히므로 먼저 묻는다(취소하면 하지 않는다).
    func installUpdate() {
        guard updates.canSelfUpdate else {
            updates.presentUpdate()
            return
        }
        guard editors.confirmClose(editors.dirtyDocuments) else { return }
        let command = UpdateCheck.selfUpdateCommand(gh: UpdateCheck.ghPath())
        if AgentDeckEnv.isOn("DEBUG") { print("update-install \(command)"); fflush(stdout) }
        newPane(cwd: NSHomeDirectory(), command: command)
    }

    /// claude·codex 를 새 탭에서 설정 창의 기본 옵션으로 띄운다.
    /// 되살리기(`revive`)는 여기를 거치지 않고 처음 실행한 인자(PaneRecipe)를 그대로 쓴다.
    func newAgent(_ kind: AgentKind, cwd: String) {
        newPane(cwd: cwd, command: launch.command(kind))
    }

    /// 지금 포커스된 세션 칸: 하위 에이전트 칸에 포커스가 있으면 그 부모 세션 칸(하위 칸은 세션이 아니다)
    var focusedSessionId: String? { selectedId.map(workspace.sessionPane(of:)) }

    var focusedRow: PaneRow? { focusedSessionId.flatMap(row) }

    /// 지금 화면의 폴더(편집기면 그 파일이 있는 폴더) — 새 탭·분할이 여기서 열린다
    var focusedCwd: String? {
        if let id = selectedId, let path = workspace.editors[id]?.path { return (path as NSString).deletingLastPathComponent }
        return focusedRow?.cwd
    }

    // MARK: - 브라우저

    /// 화면(에이전트 세션)의 브라우저 창을 연다(이미 열려 있으면 앞으로). 없으면 지금 화면.
    /// 브라우저는 그 화면의 claude·codex 가 `abx` 를 쓸 때 뜬다(BrowserBinding) — 창은 보기만 한다.
    /// `choice`: 크게 볼 작업·탭(넘김 알림을 눌렀을 때)
    func openBrowser(owner: String? = nil, choice: BrowserOverview.Choice? = nil) {
        guard let owner = owner ?? focusedSessionId, !LocalPane.isLocal(owner) else {
            NSSound.beep()
            return
        }
        browserWindows.open(owner: owner, title: row(owner)?.title)
        if let choice { browserWindows.pane(owner).choose(choice) }
    }

    /// 화면의 브라우저 상태(🌐·목록): 모든 브라우저를 합친 것
    func browserIndicator(_ id: String) -> BrowserIndicator? {
        paneBrowsers[id].flatMap { BrowserIndicator($0) }
    }

    private func browserChanged(_ panes: [String: [BrowserOverview.Browser]]) {
        paneBrowsers = panes
        browserAuto.browsersChanged(panes) // 에이전트 작업의 시작·끝(작은 창 자동 열기 — 🌐 버튼을 고치기 전에)
        browserWindows.onDockOwnerOrState?()
        browserWindows.retitle { [weak self] owner in self?.row(owner)?.title }
        host?.refreshTitles()
        updateDockBadge()
        // 에이전트가 넘긴 것만 알린다(내가 가져온 것은 아님). 앱을 켠 첫 상태는 기억만.
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var waiting: Set<String> = []
        for (id, browsers) in panes {
            for request in BrowserRequest.all(browsers, now: now) {
                let key = request.notificationId(pane: id)
                waiting.insert(key)
                guard browserNotified[key] != request.message else { continue }
                browserNotified[key] = request.message
                // 그 화면(모두 보기나 그 탭)을 보고 있으면 알리지 않는다
                if browserPrimed, !(browserWindows.isWatching(id) && browserWindows.pane(id).shows(request)) {
                    let title = "내 조작 필요 · \(request.place) · \(row(id)?.title ?? "")"
                    if AgentDeckEnv.isOn("DEBUG") { print("notify-browser \(title) key=\(key)"); fflush(stdout) }
                    notifier.post(title: title, body: request.message.isEmpty ? "에이전트가 브라우저 조작을 넘겼습니다" : request.message,
                                  paneId: key, key: request.message)
                }
            }
        }
        // 넘김이 풀렸다(돌려줌·사용자가 받음·탭이나 브라우저가 없어짐): 알림 센터에서도 뺀다
        for key in browserNotified.keys where !waiting.contains(key) {
            browserNotified[key] = nil
            notifier.clear(paneId: key)
        }
        browserPrimed = true
    }

    /// 쓰지 않는 브라우저를 쉬게 한다(`abx rest` — 끄고 탭은 남긴다, 다음 abx 호출·"다시 켜기"가 다시 연다).
    /// abx 를 설정한 시간만큼 쓰지 않았고, 화면에 보이지 않고, AI·사람 누구도 쥐고 있지 않을 때만.
    private static let idleRestOverride = ProcessInfo.processInfo.environment["AGENTDECK_IDLE_REST_SECONDS"].flatMap(TimeInterval.init)

    private func restIdleBrowsers() {
        guard let limit = Self.idleRestOverride ?? BrowserViewSettings.shared.options.idleRest.seconds else { return }
        let reader = AbxStateReader()
        let now = Date()
        // 꺼진(dormant) 화면도 본다: 셸이 사라져도 abx 엔진·브라우저는 따로 떠 있을 수 있다(가장 오래 안 쓴 브라우저)
        for id in Set(paneBrowsers.keys).union(rows.filter(\.dormant).map(\.id)) {
            let shown = browserWindows.isShown(id)
            // 추가 브라우저도 저마다: 하나가 쓰이는 중이어도 안 쓰는 것은 쉬게 한다
            for session in reader.sessions(.pane(id)) where !browserResting.contains(session.name) {
                guard BrowserViewOptions.shouldRest(reader.status(session), lastUsed: reader.lastUsed(session), now: now, limit: limit, shown: shown)
                else { continue }
                if Self.idleRestOverride != nil {
                    print("browser-rest \(id.prefix(4)) \(session.name) unused=\(Int(now.timeIntervalSince(reader.lastUsed(session) ?? now)))s shown=\(shown) t=\(Int(now.timeIntervalSince1970))")
                    fflush(stdout)
                }
                rest(session, unusedFor: Int(limit))
            }
        }
    }

    /// 작업이 끝난 화면의 켜진 브라우저를 모두 끈다(끝나면 끄기 — 로그인·프로필은 남는다)
    private func restEnded(_ id: String, unusedFor seconds: Int) {
        let reader = AbxStateReader()
        for session in reader.sessions(.pane(id)) where reader.status(session).running { rest(session, unusedFor: seconds) }
    }

    /// 브라우저 하나를 쉬게 한다. abx 가 writer 자리를 잡은 뒤 다시 잰다: 그사이 AI 가 쓰기 시작했으면(사용 기록·입력 잠금) 끄지 않는다
    private func rest(_ session: AbxSession, unusedFor seconds: Int) {
        guard browserResting.insert(session.name).inserted else { return }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if let runner = AbxRunner.locate(bundleHelpers: helpers) {
                _ = try? runner.run(["rest", "--if-unused-for", String(seconds)], session: session, timeout: 60)
            }
            DispatchQueue.main.async {
                self?.browserResting.remove(session.name)
                self?.browserStore.refreshSoon()
            }
        }
    }

    /// 화면이 없어지면 그 브라우저도 끈다(프로필은 남긴다 — 같은 화면을 되살리면 로그인 그대로). 창·알림도 정리.
    /// 상태를 아직 못 읽었을 수도 있어(막 띄움) 엔진 소켓·실행 기록이 있으면 끈다. 여러 번 불려도 된다.
    private func stopBrowser(of id: String) {
        browserWindows.close(owner: id)
        browserAuto.forget(id)
        for key in browserNotified.keys where key.hasPrefix("browser:" + id + "|") {
            browserNotified[key] = nil
            notifier.clear(paneId: key)
        }
        // 추가 브라우저도 함께(목록·프로필은 남는다)
        let sessions = AbxStateReader().sessions(.pane(id)).reversed().filter { session in
            let socket = (session.socketDir as NSString).appendingPathComponent(session.name + ".sock")
            // 쉬는 브라우저(꺼져 있음)도 남긴 탭 기록을 지운다 — 같은 화면을 되살렸을 때 옛 탭이 다시 열리지 않게
            let rested = (session.stateDir as NSString).appendingPathComponent(session.name + ".rest.json")
            return FileManager.default.fileExists(atPath: socket) || FileManager.default.fileExists(atPath: rested)
        }
        guard !sessions.isEmpty else { return }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        DispatchQueue.global(qos: .utility).async {
            guard let runner = AbxRunner.locate(bundleHelpers: helpers) else { return }
            for session in sessions { _ = try? runner.run(["down"], session: session, timeout: 15) }
        }
    }

    // MARK: - 편집기

    /// 파일 열기(files 도구 두 번 클릭·Enter·메뉴). 이미 열려 있으면 그 화면으로 간다.
    /// 아니면 지금 탭 바로 뒤 새 탭에(split 이 있으면 지금 화면을 나눠) 연다.
    func openFile(_ path: String, split axis: SplitAxis? = nil) {
        let path = (path as NSString).standardizingPath
        if let existing = workspace.editorPane(path: path) {
            focus(pane: existing)
            host?.focusPane()
            return
        }
        let id = EditorPane.newId()
        var next = workspace
        next.editors[id] = EditorRecipe(path: path)
        if let axis, let index = next.selectedIndex {
            var tab = next.tabs[index]
            tab.root = tab.root.splitting(tab.focused, with: id, axis: axis)
            tab.focused = id
            tab.zoomed = false
            next.tabs[index] = tab
        } else {
            let tab = TabState(root: .pane(id), focused: id)
            let at = next.selectedIndex.map { $0 + 1 } ?? next.tabs.count
            next.tabs.insert(tab, at: at)
            next.selected = tab.id
        }
        setWorkspace(next, render: true)
    }

    // MARK: 파일 트리에서 열기(배치 규칙은 TermLayout `Workspace.openPreview`·`openStacked`·`openGrid`)

    /// 두 번 클릭·Enter: 지금 화면 옆 미리보기 화면에(이미 열렸으면 그 화면으로)
    func openFromTree(_ path: String) {
        pinDirtyPreviews()
        var next = workspace
        let result = next.openPreview(path: (path as NSString).standardizingPath, newId: EditorPane.newId)
        applyOpen(next, result)
    }

    /// 여러 파일을 한꺼번에: 4개까지는 지금 화면 옆 칸에 위아래로, 더 많으면 물어보고 새 탭에 격자로(12개까지)
    func openFromTree(paths: [String]) {
        let paths = paths.map { ($0 as NSString).standardizingPath }
        guard paths.count > 1 else {
            if let path = paths.first { openFromTree(path) }
            return
        }
        pinDirtyPreviews()
        var next = workspace
        let result: FileOpenResult
        if paths.count <= Workspace.maxStackedFiles {
            result = next.openStacked(paths: paths, newId: EditorPane.newId)
        } else {
            let alert = NSAlert()
            alert.messageText = "\(paths.count)개 파일을 새 탭에 열까요?"
            alert.informativeText = paths.count > Workspace.maxGridFiles
                ? "한 탭에 \(Workspace.maxGridFiles)개까지 나눠 엽니다. 앞의 \(Workspace.maxGridFiles)개만 열립니다."
                : "새 탭 하나에 나눠 엽니다."
            alert.addButton(withTitle: "새 탭에 열기")
            alert.addButton(withTitle: "취소")
            guard AppAlert.run(alert) == .alertFirstButtonReturn else { return }
            result = next.openGrid(paths: paths, newId: EditorPane.newId)
        }
        applyOpen(next, result)
    }

    private func applyOpen(_ next: Workspace, _ result: FileOpenResult) {
        guard next != workspace else { return }
        setWorkspace(next, render: true) // 뷰를 먼저 떼고
        result.closed.forEach(editors.remove) // 바꿔 쓴 미리보기 문서를 닫는다
        host?.focusPane()
    }

    /// 미리보기를 보통 화면으로(제목 두 번 누르기·"고정")
    func pin(editor id: String) {
        var next = workspace
        guard next.pin(editor: id) else { return }
        setWorkspace(next, render: false)
        host?.refreshTitles()
    }

    /// 고친 미리보기는 고정한다(다음 파일이 그 자리를 덮지 않게)
    private func pinDirtyPreviews() {
        var next = workspace
        var changed = false
        for (id, recipe) in workspace.editors where recipe.isPreview && editors.isDirty(id) {
            changed = next.pin(editor: id) || changed
        }
        if changed { setWorkspace(next, render: false) }
    }

    /// ⌘S: 지금 화면이 편집기면 저장
    @discardableResult
    func saveFocused() -> Bool {
        guard let id = selectedId, EditorPane.isEditor(id), let document = editors.documents[id] else { return false }
        return document.save()
    }

    var focusedIsEditor: Bool { selectedId.map(EditorPane.isEditor) ?? false }

    /// 편집기 커서를 배치 파일에 기억한다(다시 켜도 그 자리로). 그리기 중에 불릴 수 있어 다음 차례에.
    func rememberEditorCursor(_ id: String, _ cursor: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.workspace.editors[id] != nil, self.workspace.editors[id]?.cursor != cursor else { return }
            self.workspace.editors[id]?.cursor = cursor
            self.saveLayout()
        }
    }

    /// 편집기 화면 닫기: 저장 안 한 내용이 있으면 저장 / 저장 안 함 / 취소를 묻는다
    private func closeEditor(_ id: String, confirm: Bool) {
        if confirm, let document = editors.documents[id], !editors.confirmClose([document]) { return }
        var next = workspace
        next.forget(pane: id)
        setWorkspace(next, render: true) // 뷰를 먼저 떼고
        editors.remove(id)               // 문서를 닫는다
    }

    /// 앱을 끄기 전: 저장 안 한 편집기가 있으면 묻는다. 꺼도 되면 true.
    func confirmQuit() -> Bool {
        editors.confirmClose(editors.dirtyDocuments)
    }

    // MARK: - 하위 에이전트 칸

    /// 하위 에이전트 줄을 눌렀을 때(claude 만 — Codex 는 기록 파일이 없어 사이드바가 마지막 메시지를 펼친다):
    /// 그 에이전트의 기록을 읽기 전용 칸으로 연다. 배치 규칙은 TermLayout `Workspace.openAgentPane`.
    func openAgentPane(_ agent: SubagentActivity) {
        guard let path = agent.transcriptPath else { return }
        openAgentPane(AgentPaneRecipe(transcriptPath: path, description: agent.description, agentType: agent.agentType,
                                      ownerPaneID: agent.paneId))
    }

    func openAgentPane(_ recipe: AgentPaneRecipe) {
        var next = workspace
        next.openAgentPane(recipe)
        setWorkspace(next, render: true)
        host?.focusPane()
        closeFinishedAgentPanes() // 지금 작업 중인 에이전트면 "봤음"으로 적어 둔다(끝나면 닫히게)
    }

    /// 작업 중으로 본 하위 에이전트가 끝났으면 잠깐 뒤 그 칸을 닫는다(그 사이 다시 일을 시작했으면 두고).
    /// 이미 끝난 에이전트를 열어 둔 칸은 닫지 않는다. 목록을 아직 못 받았으면 아무것도 안 한다.
    private func closeFinishedAgentPanes() {
        guard agentsKnown else { return }
        var running: [String: Bool] = [:]
        for agent in agentActivities {
            guard let path = agent.transcriptPath else { continue }
            running[path] = (running[path] ?? false) || agent.isRunning
        }
        let step = AgentPaneAutoClose.step(recipes: workspace.agentPanes.mapValues(\.transcriptPath), running: running,
                                           seenRunning: agentPanesSeenRunning)
        agentPanesSeenRunning = step.seen
        guard !step.close.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.agentPaneCloseDelay) { [weak self] in
            guard let self else { return }
            var next = self.workspace
            for id in step.close where next.agentPanes[id] != nil && self.agentPaneRunning(id) != true { next.forget(pane: id) }
            if next != self.workspace { self.setWorkspace(next, render: true) }
        }
    }

    /// 하위 에이전트 칸의 에이전트가 일하는 중인지(목록을 아직 못 받았으면 nil, 받았는데 없으면 끝난 것). 칸 머리에 보이기만 한다.
    func agentPaneRunning(_ id: String) -> Bool? {
        guard let path = workspace.agentPanes[id]?.transcriptPath, agentsKnown else { return nil }
        return agentActivities.first { $0.transcriptPath == path }?.isRunning ?? false
    }

    /// 하위 에이전트 칸 머리 글: "↳ <설명>"과 뒤에 붙일 상태("작업 중"·"완료", 모르면 nil)
    func agentPaneHead(_ id: String) -> (name: String, status: String?)? {
        guard let recipe = workspace.agentPanes[id] else { return nil }
        let status = agentPaneRunning(id).map { $0 ? "작업 중" : "완료" }
        return ("↳ " + recipe.description, status)
    }

    /// ⇧⌘A·보기 > 하위 에이전트 칸: 지금 탭에 하위 칸이 있으면 모두 닫고, 없으면 포커스된 세션의 하위 에이전트를 연다
    /// (작업 중인 것 모두 — 최대 AgentPaneChoice.maxOpen 개, 없으면 가장 최근 것 하나). 열 것이 없으면 소리만 낸다.
    func toggleAgentPanes() {
        guard let tab = workspace.selectedTab else {
            NSSound.beep()
            return
        }
        let open = workspace.agentPanes(in: tab)
        if !open.isEmpty {
            var next = workspace
            for id in open { next.forget(pane: id) }
            setWorkspace(next, render: true)
            host?.focusPane()
            return
        }
        guard let session = focusedSessionId else {
            NSSound.beep()
            return
        }
        let mine = agentActivities.filter { $0.paneId == session && $0.transcriptPath != nil }
        let picks = AgentPaneChoice.pickAll(mine.map { (running: $0.isRunning, lastActive: $0.lastActive) })
        guard !picks.isEmpty else {
            NSSound.beep()
            return
        }
        var next = workspace
        for index in picks {
            guard let path = mine[index].transcriptPath else { continue }
            next.openAgentPane(AgentPaneRecipe(transcriptPath: path, description: mine[index].description,
                                               agentType: mine[index].agentType, ownerPaneID: mine[index].paneId))
        }
        setWorkspace(next, render: true)
        host?.focusPane()
        closeFinishedAgentPanes()
    }

    /// 화면 닫기(셸·claude 종료). 셸이 아닌 프로그램이 돌고 있으면 묻는다(Ghostty 처럼).
    func close(pane id: String, confirm: Bool = true) {
        if EditorPane.isEditor(id) {
            closeEditor(id, confirm: confirm)
            return
        }
        if AgentPane.isAgentPane(id) { // 기록을 보는 칸일 뿐이다: 묻지 않고, 데몬도 건드리지 않는다(레시피도 함께 지운다)
            var next = workspace
            next.forget(pane: id)
            if next != workspace { setWorkspace(next, render: true) }
            return
        }
        let row = row(id)
        if confirm, let row, !row.isShell, !row.dormant {
            let alert = NSAlert()
            alert.messageText = "\(row.title) 세션을 닫을까요?"
            alert.informativeText = row.isClaude
                ? "이 세션의 claude가 종료됩니다. 대화는 나중에 이어 열 수 있습니다."
                : row.pane.foreground.map { "이 세션에서 \($0) 프로그램이 실행 중입니다. 닫으면 함께 종료됩니다." } ?? "이 세션에서 프로그램이 실행 중입니다. 닫으면 함께 종료됩니다."
            alert.addButton(withTitle: "닫기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        closing.insert(id)
        client.kill(id)
        if scratchPanes[ScratchPane.id(owner: id)] != nil { client.kill(ScratchPane.id(owner: id)) } // 그 세션의 작은 터미널도 함께
        var next = workspace
        next.forget(pane: id)
        setWorkspace(next, render: true)
    }

    /// 세션 다시 시작: 고른 화면의 claude·codex 를 /exit 로 끝내고 같은 셸에서 같은 대화를 같은 옵션으로 다시 연다
    /// (켜 둔 세션은 새로 설치된 버전으로 저절로 바뀌지 않는다). 일하는 중·입력 대기 중인 세션은 건너뛴다.
    /// - tabName: 탭 전체를 다시 시작할 때 그 탭 이름(묻는 글에 쓴다)
    func restartSessions(_ ids: [String], tabName: String? = nil) {
        let agents = ids.compactMap(row).filter { !$0.dormant && ($0.isClaude || $0.isCodex) }
        var ready: [(row: PaneRow, command: String)] = []
        var skipped: [String] = []
        for row in agents {
            switch SessionRestart.decide(SessionRestarter.candidate(row)) {
            case .ready(let command): ready.append((row, command))
            case .skip(let reason): skipped.append("\(row.title)(\(reason))")
            }
        }
        let alert = NSAlert()
        guard !ready.isEmpty else {
            alert.messageText = agents.isEmpty ? "다시 시작할 claude·codex 세션이 없습니다." : "지금 다시 시작할 수 있는 세션이 없습니다."
            alert.informativeText = skipped.isEmpty ? "" : "건너뜀: " + skipped.joined(separator: ", ") + "\n\n응답을 마치고 쉬는 세션만 다시 시작합니다."
            alert.addButton(withTitle: "확인")
            _ = AppAlert.run(alert)
            return
        }
        if let tabName {
            alert.messageText = "\(tabName) 탭의 세션 \(ready.count)개를 다시 시작할까요?"
        } else {
            alert.messageText = "\(ready[0].row.title) 세션을 다시 시작할까요?"
        }
        var info = "/exit로 끝낸 뒤 같은 셸에서 같은 대화를 같은 옵션으로 다시 엽니다. 새로 설치된 버전이 적용됩니다.\n입력창에 쓰다 만 글은 지워집니다."
        if tabName != nil || ready.count > 1 { info += "\n\n다시 시작: " + ready.map(\.row.title).joined(separator: ", ") }
        if !skipped.isEmpty { info += "\n건너뜀: " + skipped.joined(separator: ", ") }
        alert.informativeText = info
        alert.addButton(withTitle: "다시 시작")
        alert.addButton(withTitle: "취소")
        guard AppAlert.run(alert) == .alertFirstButtonReturn else { return }
        restarter.start(ready)
    }

    /// 고른 세션 하나(메뉴 "세션 다시 시작…")
    func restartFocused() {
        if let id = focusedSessionId { restartSessions([id]) }
    }

    /// 탭의 세션 모두(탭 오른쪽 클릭·메뉴 "탭의 세션 모두 다시 시작…")
    func restartTab(_ index: Int? = nil) {
        guard let index = index ?? workspace.selectedIndex, workspace.tabs.indices.contains(index) else { return }
        let tab = workspace.tabs[index]
        let name = row(workspace.sessionPane(of: tab.focused))?.title ?? "이"
        restartSessions(tab.root.panes, tabName: name)
    }

    /// 메뉴를 켤지: 고른 화면이 살아 있는 claude·codex 인가
    var focusedIsRestartable: Bool {
        guard let row = focusedSessionId.flatMap(row) else { return false }
        return !row.dormant && (row.isClaude || row.isCodex)
    }

    var selectedTabHasAgents: Bool {
        workspace.selectedTab?.root.panes.compactMap(row).contains { !$0.dormant && ($0.isClaude || $0.isCodex) } ?? false
    }

    func closeFocused() {
        if let id = selectedId { close(pane: id) } // 하위 에이전트 칸이면 그 칸만 닫힌다
    }

    func closeTab() {
        guard let tab = workspace.selectedTab else { return }
        // 저장 안 한 편집기를 먼저 묻는다(취소하면 아무것도 닫지 않는다)
        let documents = tab.root.panes.filter(EditorPane.isEditor).compactMap { editors.documents[$0] }
        guard editors.confirmClose(documents) else { return }
        let rows = tab.root.panes.compactMap(row)
        let busy = rows.filter { !$0.isShell }
        if !busy.isEmpty {
            let alert = NSAlert()
            alert.messageText = "탭을 닫을까요? 세션 \(tab.root.panes.filter { !AgentPane.isAgentPane($0) }.count)개가 종료됩니다."
            alert.informativeText = "실행 중: " + busy.map(\.title).joined(separator: ", ")
            alert.addButton(withTitle: "닫기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for id in tab.root.panes { close(pane: id, confirm: false) }
    }

    func selectTab(_ index: Int) {
        guard workspace.tabs.indices.contains(index) else { return }
        var next = workspace
        next.selected = next.tabs[index].id
        setWorkspace(next, render: true)
    }

    func selectTab(offset: Int) {
        guard let index = workspace.selectedIndex, !workspace.tabs.isEmpty else { return }
        let count = workspace.tabs.count
        selectTab(((index + offset) % count + count) % count)
    }

    func moveFocus(_ direction: Direction) {
        guard let tab = workspace.selectedTab, !tab.zoomed,
              let target = tab.layoutRoot.neighbor(of: tab.focused, toward: direction) else { return }
        focus(pane: target)
    }

    /// 분할 순서대로 다음/이전 화면(Ghostty goto_split previous/next)
    func cycleFocus(_ offset: Int) {
        guard let tab = workspace.selectedTab, !tab.zoomed else { return }
        let panes = tab.layoutRoot.panes // 접은 화면은 건너뛴다
        guard panes.count > 1, let index = panes.firstIndex(of: tab.focused) else { return }
        focus(pane: panes[((index + offset) % panes.count + panes.count) % panes.count])
    }

    func toggleZoom() {
        guard let tab = workspace.selectedTab, tab.layoutRoot.panes.count > 1 else { return }
        updateSelectedTab(render: true) { $0.zoomed.toggle() }
    }

    // MARK: - 화면 접기(쉬는 세션을 접어 탭 아래 칩 줄로 — TermLayout/PaneCollapse.swift)

    /// 자동 접기·알아서 펼치기 판단(세션 목록을 받을 때마다)
    private var collapsePolicy = PaneCollapsePolicy()

    private func applyCollapsePolicy() {
        collapsePolicy.autoCollapse = IdleCollapseSetting.shared.enabled
        // 아직 상태를 모르는 줄(연결 직후 unknown)·꺼진 화면은 빼서, 처음 읽힌 진짜 상태를 기준으로 바뀜을 본다
        let known = rows.filter { !$0.dormant && $0.status != .unknown && $0.status != .codexUnknown }
        let activity = Dictionary(known.map { ($0.id, $0.status.collapseActivity) }, uniquingKeysWith: { first, _ in first })
        var next = workspace
        if collapsePolicy.apply(to: &next, activity: activity) { setWorkspace(next, render: true) }
    }

    /// 화면 하나를 접는다(없으면 지금 화면). 펴진 화면이 하나뿐이면 접지 않는다.
    func collapse(pane id: String? = nil) {
        guard let id = id ?? selectedId, let index = workspace.tabIndex(containing: id) else { return }
        var next = workspace
        guard next.tabs[index].collapse(id) else { return }
        setWorkspace(next, render: true)
    }

    /// 지금 화면을 접을 수 있나(메뉴)
    var canCollapseFocused: Bool { workspace.selectedTab.map { $0.canCollapse($0.focused) } ?? false }

    /// 그 탭에서 쉬는 중인 펴진 화면(포커스 화면은 빼고 — 보고 있는 화면은 접지 않는다)
    func idlePanes(in tab: TabState) -> [String] {
        tab.layoutRoot.panes.filter { $0 != tab.focused && row($0)?.status == .idle }
    }

    /// 지금 탭의 쉬는 세션을 모두 접는다(지금 화면은 그대로)
    func collapseIdle() {
        guard let index = workspace.selectedIndex else { return }
        var next = workspace
        guard !next.tabs[index].collapse(all: Set(idlePanes(in: next.tabs[index]))).isEmpty else { return }
        setWorkspace(next, render: true)
    }

    /// 칩을 누름: 원래 자리로 펼치고 그 화면으로
    func expand(pane id: String) {
        guard let index = workspace.tabIndex(containing: id), workspace.tabs[index].isCollapsed(id) else { return }
        var next = workspace
        next.selected = next.tabs[index].id
        next.tabs[index].expand(id)
        next.tabs[index].focused = id
        next.tabs[index].zoomed = false
        setWorkspace(next, render: true)
    }

    /// 지금 탭의 접은 화면을 모두 펼친다(포커스는 그대로)
    func expandAll() {
        guard let index = workspace.selectedIndex, !workspace.tabs[index].collapsed.isEmpty else { return }
        var next = workspace
        next.tabs[index].collapsed = []
        next.tabs[index].zoomed = false
        setWorkspace(next, render: true)
    }

    func equalize() {
        updateSelectedTab { $0.root = $0.root.equalized(hiding: Set($0.collapsed)) }
    }

    func resizeSplit(_ direction: Direction) {
        updateSelectedTab { $0.root = $0.root.resizing($0.focused, toward: direction, by: 0.05, hiding: Set($0.collapsed)) }
    }

    func setRatio(path: [Bool], ratio: Double) {
        // 선의 위치(path)는 보이는 나무(접은 화면을 뺀 것) 기준 — 원래 나무의 위치로 바꿔 적용한다
        updateSelectedTab { tab in
            guard let rootPath = tab.root.path(forVisible: path, hiding: Set(tab.collapsed)) else { return }
            tab.root = tab.root.settingRatio(at: rootPath, to: ratio)
        }
    }

    // MARK: - 탭·화면 옮기기
    // 배치만 바꾼다. 데몬 화면(PTY)은 그대로라 셸·claude 가 다시 뜨지 않고, 계속 보이는 화면은 뷰도 그대로 옮겨 붙는다.

    /// 탭 줄에서 끌어 순서 바꾸기(to = 옮긴 뒤 자리). 옮긴 탭을 고른다.
    func moveTab(from: Int, to: Int) {
        guard workspace.tabs.indices.contains(from) else { return }
        move(tab: workspace.tabs[from].id, to: .tab(gap: to > from ? to + 1 : to))
    }

    /// 지금 탭을 왼쪽(-1)·오른쪽(+1)으로 한 칸
    func moveSelectedTab(by offset: Int) {
        guard let index = workspace.selectedIndex else { return }
        var next = workspace
        guard next.moveTab(from: index, to: index + offset) else { return }
        setWorkspace(next, render: false)
    }

    func move(tab id: String, to drop: PaneDrop) {
        var next = workspace
        guard next.move(tab: id, to: drop) else { return }
        setWorkspace(next, render: true)
    }

    func move(pane id: String, to drop: PaneDrop) {
        var next = workspace
        guard next.move(pane: id, to: drop) else { return }
        setWorkspace(next, render: true)
    }

    /// 지금 화면을 새 탭으로 꺼내 지금 탭 바로 뒤에 둔다(분할된 탭에서만)
    func extractPane(_ id: String? = nil) {
        guard let id = id ?? selectedId, let index = workspace.tabIndex(containing: id),
              workspace.tabs[index].root.panes.count > 1 else { return }
        move(pane: id, to: .tab(gap: index + 1))
    }

    /// 메뉴·단축키·시험 명령이 함께 쓰는 이름
    func perform(_ action: String) {
        let parts = action.split(separator: ":").map(String.init)
        switch parts.first {
        case "next-attention": nextAttention()
        case "session-switcher": host?.sessionSwitcher.show()
        case "clear-screen": host?.focusedTerminal?.clearScreen()
        case "new-tab": newPane()
        case "split-right": newPane(split: .horizontal)
        case "split-down": newPane(split: .vertical)
        case "browser": openBrowser()
        case "browser-take": browserWindows.keyPane?.takeControl()
        case "browser-give": browserWindows.keyPane?.giveBack()
        case "close": closeFocused()
        case "close-tab": closeTab()
        case "restart-session": restartFocused()
        case "restart-tab": restartTab()
        case "agent-panes-toggle": toggleAgentPanes()
        case "rename": renameFocused()
        case "save": saveFocused()
        case "relocate-data": moveToNewLocation()
        case "markdown-preview": host?.focusedEditor?.togglePreview()
        case "editor-base": host?.focusedEditor?.toggleBase()
        case "goto-declaration": host?.navigator.gotoDeclaration()
        case "find-usages": host?.navigator.findUsages()
        case "goto-symbol": host?.navigator.gotoSymbol()
        case "goto-file": host?.navigator.gotoFile()
        case "nav-back": host?.navigator.back()
        case "nav-forward": host?.navigator.forward()
        case "focus": if let direction = parts.dropFirst().first.flatMap({ Direction(rawValue: $0) }) { moveFocus(direction) }
        case "next-split": cycleFocus(1)
        case "previous-split": cycleFocus(-1)
        case "zoom": toggleZoom()
        case "collapse-pane": collapse()
        case "collapse-idle": collapseIdle()
        case "expand-all": expandAll()
        case "equalize": equalize()
        case "resize": if let direction = parts.dropFirst().first.flatMap({ Direction(rawValue: $0) }) { resizeSplit(direction) }
        case "move-tab": moveSelectedTab(by: parts.dropFirst().first == "left" ? -1 : 1)
        case "extract-pane": extractPane()
        case "next-tab": selectTab(offset: 1)
        case "previous-tab": selectTab(offset: -1)
        case "update-check": updates.checkNow()
        case "hooks-disconnect": disconnectHooks()
        case "codex-hooks-disconnect": disconnectCodexHooks()
        case "browser-skill-connect": connectBrowserSkill()
        case "browser-skill-disconnect": disconnectBrowserSkill()
        case "tab":
            if parts.count > 1, let number = Int(parts[1]) {
                var next = workspace
                if next.numberShortcut(number) {
                    setWorkspace(next, render: next.selected != workspace.selected)
                }
            }
        default: break
        }
    }
}

/// 다른 스레드에서 보낸 값을 메인 스레드의 처리기로 넘긴다(처리기는 메인에서만 불린다)
final class MainThreadSink<Value: Sendable>: @unchecked Sendable {
    private let handler: (Value) -> Void
    init(_ handler: @escaping (Value) -> Void) { self.handler = handler }
    func send(_ value: Value) { DispatchQueue.main.async { self.handler(value) } }
}
