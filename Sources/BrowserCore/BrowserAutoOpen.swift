import Foundation

/// `abx done` 이 남기는 `<stateDir>/<세션>.done.<작업 key>.json`(예전 abx 는 `<세션>.done.json`) — 에이전트가 이번 작업을 끝냈다는 신호.
/// ```
/// {"at":1793761185123,"space":"s1","kept":[…],"keptTabs":[…],"requested":["<targetId>"],"requestedTabs":["t3"],"remainingAgentTabs":1}
/// ```
/// - `requested`: 에이전트가 --keep 으로 사용자에게 남긴 탭(결과). `kept` 는 앱이 고정한 탭·가져온 사용자 탭까지 들어 있어 결정에 쓰지 않는다.
/// - `remainingAgentTabs`: 다른 작업 공간에서 아직 도는 에이전트 작업.
/// abx 는 에이전트 작업이 다시 시작되면(그리고 `abx down`·브라우저 시작 때) 이 파일을 지운다.
public struct AbxDone: Equatable, Sendable {
    /// 쓴 때(ms, abx 의 Date.now())
    public var at: Int64
    public var space: String?
    /// 사용자에게 남긴 탭의 targetId 들(첫 것을 보여 준다)
    public var requested: [String]
    public var requestedTabs: [String]
    public var remainingAgentTabs: Int

    public init(at: Int64, space: String? = nil, requested: [String] = [], requestedTabs: [String] = [], remainingAgentTabs: Int = 0) {
        self.at = at
        self.space = space
        self.requested = requested
        self.requestedTabs = requestedTabs
        self.remainingAgentTabs = remainingAgentTabs
    }

    /// 너그럽게 읽는다: `at` 이 없거나 숫자가 아니면 nil(쓸 수 없는 파일), 나머지는 빠지거나 모양이 달라도 기본값.
    /// `remainingAgentTabs` 가 빠지면 아직 남은 것으로 본다(모르는 채 창을 닫지 않게).
    public static func decode(_ data: Data) -> AbxDone? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = (json["at"] as? NSNumber).flatMap({ Int64(exactly: $0.doubleValue.rounded(.down)) }), at > 0 else { return nil }
        func strings(_ key: String) -> [String] { (json[key] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty } }
        let remaining = (json["remainingAgentTabs"] as? NSNumber).map { max(Int(truncating: $0), 0) } ?? 1
        return AbxDone(at: at, space: json["space"] as? String, requested: strings("requested"),
                       requestedTabs: strings("requestedTabs"), remainingAgentTabs: remaining)
    }
}

extension AbxStateReader {
    /// 작업 key → 그 작업의 done 파일. 예전 abx 의 `<세션>.done.json` 은 그 안의 공간(없으면 main) 것으로 친다
    public func dones(_ session: AbxSession) -> [String: AbxDone] {
        var out: [String: AbxDone] = [:]
        for (key, url) in Self.files(in: session.stateDir, prefix: "\(session.name).done.", suffix: ".json")
        where key.range(of: "^(main|s[0-9]+)$", options: .regularExpression) != nil {
            out[key] = (try? Data(contentsOf: url)).flatMap(AbxDone.decode)
        }
        let old = URL(fileURLWithPath: session.stateDir).appendingPathComponent("\(session.name).done.json")
        if let done = (try? Data(contentsOf: old)).flatMap(AbxDone.decode) {
            let key = done.space ?? AbxTask.mainKey
            if done.at > (out[key]?.at ?? 0) { out[key] = done }
        }
        return out
    }

    /// 가장 늦게 끝난 작업의 것(하나도 없거나 읽을 수 없으면 nil)
    public func done(_ session: AbxSession) -> AbxDone? {
        dones(session).values.max { $0.at < $1.at }
    }
}

/// 에이전트가 브라우저를 쓰기 시작하면 작은 창을 자동으로 열고, 확인할 것 없이 끝나면 브라우저를 끄고 화면을 닫는 규칙(순수 로직).
/// 화면(ToolWindowsController)은 이 값에 신호(제어 상태·done.json·사람의 열고 닫음·조작)를 알리고 돌려받은 결정대로 한다.
/// 상태는 세션마다 하나, 메모리에만 둔다(저장하는 것은 기존 열림 기록뿐).
public struct BrowserAutoState: Equatable, Sendable {
    /// 에이전트 작업 하나가 도는 중으로 본다(제어가 agent 가 된 뒤 idle·꺼짐으로 돌아가기 전까지)
    public var agentActive = false
    /// 앱이 지금 작업의 시작을 본 때(ms). 이보다 오래된 done.json 은 지난 작업의 것이다. 처음엔 앱을 켠 때.
    public var runStartedAt: Int64
    /// 이 앱이 자동으로 연 창(사람이 열었거나 결과를 남기면 false)
    public var autoOpened = false
    /// 이번 작업 중에 사람이 창 안을 눌렀거나 제어를 가져왔다
    public var userInteracted = false
    /// 이번 작업 중에 사람이 창을 닫았다 — 같은 작업에서는 다시 열지 않는다(다음 작업이 시작되면 거둔다)
    public var dismissedThisRun = false
    /// 이번 작업이 시작됐고 아직 "끝나면 끄기"로 정리하지 않았다
    public var runOpen = false
    /// 이번 작업이 끝났다(모두 done 이거나 브라우저가 꺼졌거나, 누르거나 고정해 두는 화면이면 턴이 끝난 지 60초) — 다음에 일하면 새 작업이다. 잠금이 풀린 것(30초 쉼)은 끝이 아니다
    public var runOver = false
    /// 끝나서 끈 때(ms). 새 작업이 시작되면 nil
    public var endedAt: Int64?
    /// 이때(ms) 화면을 닫기로 했다. 그 전에 새 작업이 시작되면 거둔다
    public var closeAt: Int64?
    /// 세션의 턴이 끝난 것을 본 때(ms)
    public var restingSince: Int64?
    /// 끝나서 저절로 닫은 화면이다 — 다음 작업 때 보던 대로 다시 연다
    public var autoClosed = false
    /// 이미 처리한 done.json 의 `at`
    public var lastDoneAt: Int64?
    /// "결과 있음" 알약을 보일 시각(ms)까지. nil = 없음
    public var badgeUntil: Int64?
    /// 여러 작업의 done 을 받을 때 작업마다 이미 처리한 `at`
    public var seenDones: [BrowserOverview.TaskRef: Int64] = [:]

    public init(launchedAt: Int64) { runStartedAt = launchedAt }

    public func badge(at now: Int64) -> Bool { badgeUntil.map { now < $0 } ?? false }
}

public enum BrowserAutoPolicy {
    /// "결과 있음" 알약을 보이는 시간
    public static let badgeDuration: Int64 = 60_000
    /// 앱이 작업 시작을 본 때를 이만큼 앞당겨 잡는다 — 상태는 최대 2초 간격으로 읽혀 시작을 늦게 보므로,
    /// 아주 짧은 작업의 done.json 이 "시작보다 오래된 것"으로 버려지지 않게(abx 는 새 작업이 시작되면 옛 파일을 지운다)
    public static let startSlop: Int64 = 3_000

    /// 결정에 필요한 지금 바깥 사정
    public struct Context: Equatable, Sendable {
        /// 설정 "에이전트가 브라우저를 쓰면 작은 창 자동으로 열기"
        public var setting: Bool
        /// 그 세션이 브라우저를 세션 창 안 작은 창으로 보는 중(별도 창이면 false)
        public var floatPresentation: Bool
        /// 그 세션의 작은 창이 열려 있다(열림 기록 기준 — 보이는 세션이 아니어도)
        public var panelOpen: Bool

        public init(setting: Bool, floatPresentation: Bool, panelOpen: Bool) {
            self.setting = setting
            self.floatPresentation = floatPresentation
            self.panelOpen = panelOpen
        }
    }

    public enum Panel: Equatable, Sendable { case keep, open }

    /// 모든 작업이 done 일 때 "끝남"을 보이고 화면을 닫기까지
    public static let closeDelay: Int64 = 5_000
    /// done 없이 턴이 끝났을 때 끄기까지(그동안 아무 작업도 브라우저를 쓰지 않아야 한다)
    public static let turnEndDelay: Int64 = 60_000

    /// 끝나면 끄기에 필요한 바깥 사정
    public struct EndContext: Equatable, Sendable {
        /// 브라우저 화면이 어딘가에(작은 창·도크·별도 창) 열려 있다
        public var open: Bool
        /// 사용자가 탭을 고정했다
        public var pinned: Bool
        /// 세션의 턴이 끝나 쉰다(완료·쉬는 중 — 입력 대기·오케스트레이션·백그라운드 일은 아님)
        public var sessionResting: Bool
        /// 설정 "에이전트가 브라우저를 쓰면 작은 창 자동으로 열기"(저절로 닫은 화면도 이것이 켜져 있을 때만 다시 연다)
        public var setting: Bool

        public init(open: Bool, pinned: Bool, sessionResting: Bool, setting: Bool = true) {
            self.open = open
            self.pinned = pinned
            self.sessionResting = sessionResting
            self.setting = setting
        }
    }

    public struct EndDecision: Equatable, Sendable {
        /// 화면을 닫는다(사용자가 닫은 것으로 기록하지 않는다)
        public var close = false
        /// 저절로 닫았던 화면을 다시 연다
        public var open = false
        /// 켜진 브라우저마다 `abx rest --if-unused-for <초>`
        public var rest: Int?
        /// 바뀐 것이 없어도 이때(ms) 다시 본다
        public var recheckAt: Int64?

        public init(close: Bool = false, open: Bool = false, rest: Int? = nil, recheckAt: Int64? = nil) {
            self.close = close
            self.open = open
            self.rest = rest
            self.recheckAt = recheckAt
        }
    }

    /// 제어 상태에서 본 에이전트 작업의 단계
    public enum RunPhase: Equatable, Sendable {
        /// 에이전트가 입력을 쥐고 있다(잠금)
        case working
        /// 아무도 쥐지 않거나 브라우저가 없다 — 작업이 끝났다
        case finished
        /// 사람에게 넘기는 중·사람이 조작 중: 작업은 이어지는 중이라 단계가 바뀌지 않는다
        case other
    }

    /// `AbxStatus`(없으면 떠 있는 브라우저 없음)에서 단계를
    public static func phase(of status: AbxStatus?) -> RunPhase {
        guard let status else { return .finished }
        switch status.control {
        case .agent: return status.running ? .working : .finished
        // 잠금이 없어도 에이전트가 넘겨 놓았거나 사람이 쥔 탭이 있으면 작업은 이어지는 중
        case .idle:
            let live = status.liveHandoffs { id in status.tabs.contains { $0.targetId == id } }
            return status.running && !live.isEmpty ? .other : .finished
        case .user, .switching: return .other
        }
    }

    /// 모든 브라우저를 합친 단계: 하나라도 일하면 working, 아니면 하나라도 사람 차례면 other
    /// 사람이 쥔 탭만 남고 그 브라우저의 작업이 모두 done 이면 끝난 것으로 본다(다음 작업이 새 시작이 되게).
    public static func phase(ofAll browsers: [BrowserOverview.Browser]) -> RunPhase {
        let phases = browsers.map { browser -> RunPhase in
            let phase = phase(of: browser.status)
            guard phase == .other, browser.status.control == .idle, !browser.dones.isEmpty,
                  browser.liveHandoffs.allSatisfy({ $0.by == .user }),
                  browser.status.tasks(at: 0).allSatisfy({ covered($0, in: browser) }) else { return phase }
            return .finished
        }
        if phases.contains(.working) { return .working }
        return phases.contains(.other) ? .other : .finished
    }

    /// 아직 끝나지 않은 작업이 있는가(모든 브라우저): 넘긴 탭(에이전트가 넘겼거나 사람이 쥠), done 을 남기지 않은 작업(main 포함).
    /// 쉰 지 오래여도 남은 작업이다 — 입력하던 폼이 있을 수 있다. 정말 끝난 것은 턴이 끝난 뒤 정리한다
    public static func stillActive(_ browsers: [BrowserOverview.Browser], now: Int64) -> Bool {
        browsers.contains { $0.status.running && (!$0.liveHandoffs.isEmpty || hasOpenTask($0, now: now)) }
    }

    /// done 을 남기지 않은 작업이 있다
    private static func hasOpenTask(_ browser: BrowserOverview.Browser, now: Int64) -> Bool {
        browser.status.tasks(at: now).contains { !covered($0, in: browser) }
    }

    /// 에이전트의 일은 모두 done 이다(사람이 쥔 탭만 남은 것까지) — 다음에 일하면 새 작업이다
    static func workDone(_ browsers: [BrowserOverview.Browser], since: Int64, now: Int64) -> Bool {
        hasDone(browsers, since: since) && !othersRemain(browsers, since: since) && !browsers.contains { browser in
            browser.status.running && (browser.liveHandoffs.contains { $0.by == .agent } || hasOpenTask(browser, now: now))
        }
    }

    /// done 을 남기지 않은 작업이 지금 일하는 중이다
    static func working(_ browsers: [BrowserOverview.Browser], now: Int64) -> Bool {
        browsers.contains { browser in browser.status.tasks(at: now).contains { $0.working && !covered($0, in: browser) } }
    }

    /// 에이전트가 어느 브라우저의 입력을 쥐고 있다(잠금)
    static func locked(_ browsers: [BrowserOverview.Browser]) -> Bool {
        browsers.contains { $0.status.running && $0.status.control == .agent }
    }

    private static func hasDone(_ browsers: [BrowserOverview.Browser], since: Int64) -> Bool {
        browsers.contains { $0.dones.values.contains { $0.at >= since } }
    }

    /// 그 작업이 done 을 남겼고 그 뒤로 쓰지 않았다
    private static func covered(_ task: AbxTask, in browser: BrowserOverview.Browser) -> Bool {
        browser.dones[task.key].map { AbxTask.covered(usedAt: task.usedAt, by: $0) } ?? false
    }

    /// 켜진 브라우저의 이번 실행(`since` 뒤) 가장 늦은 done 이 다른 작업이 남았다고 한다
    static func othersRemain(_ browsers: [BrowserOverview.Browser], since: Int64) -> Bool {
        browsers.contains { browser in
            guard browser.status.running else { return false }
            let latest = browser.dones.values.filter { $0.at >= since }.max { $0.at < $1.at }
            return (latest?.remainingAgentTabs ?? 0) > 0
        }
    }

    /// 이번 실행의 모든 작업이 done 이다
    static func allDone(_ browsers: [BrowserOverview.Browser], since: Int64, now: Int64) -> Bool {
        hasDone(browsers, since: since) && !othersRemain(browsers, since: since) && !stillActive(browsers, now: now)
    }

    /// "끝나서 껐습니다": 켜진 브라우저가 없고, 끝나서 정리했거나 작업이 done 을 남겼다
    public static func endedOff(_ browsers: [BrowserOverview.Browser], endedAt: Int64?) -> Bool {
        !browsers.contains(where: \.status.running) && (endedAt != nil || browsers.contains { !$0.dones.isEmpty })
    }

    /// 사용자의 확인이 필요한 것이 남았다: 결과로 남긴 탭, 넘긴 탭(전체 넘김 포함), 답하지 않은 대화상자, 사용자의 탭
    public static func needsUser(_ browsers: [BrowserOverview.Browser]) -> Bool {
        browsers.contains { browser in
            let status = browser.status
            if status.handoff != nil || !browser.liveHandoffs.isEmpty { return true }
            guard status.running else { return false }
            return [.user, .switching].contains(status.control) || !browser.dialogs.isEmpty
                || browser.dones.values.contains { $0.requested.contains(where: browser.hasTab) }
                || status.tabs.contains { $0.taskKey == nil && !BrowserTabs.blank($0.url) && browser.hasTab($0.targetId) }
        }
    }

    public struct DoneDecision: Equatable, Sendable {
        /// false = 버렸다(지난 작업의 것이거나 이미 처리함) — 아무것도 바뀌지 않았다
        public var handled: Bool
        public var panel: Panel
        /// 작은 창에서 먼저 보일 탭(어느 브라우저의 것인지까지)
        public var show: BrowserOverview.TabRef?
        /// 🌐 알약에 "결과 있음"
        public var badge: Bool

        /// 기본 브라우저만 보는 화면용: `show` 가 기본 브라우저의 탭이면 그 targetId
        public var showTab: String? { show.flatMap { $0.browser == nil ? $0.targetId : nil } }
    }
}

extension BrowserAutoState {
    /// 제어 상태가 바뀌었다. `baseline` = 앱을 켠 첫 상태(이미 도는 작업이라 새로 시작한 것으로 치지 않는다 — 자동으로 열지 않는다).
    /// 돌려주는 `.open` 은 자동으로 열라는 뜻이고, 그러면 `autoOpened` 가 된다.
    public mutating func observe(_ phase: BrowserAutoPolicy.RunPhase, now: Int64, context: BrowserAutoPolicy.Context,
                                 baseline: Bool = false) -> BrowserAutoPolicy.Panel {
        switch phase {
        case .working:
            guard !agentActive else { return .keep }
            agentActive = true
            // 잠금은 30초 쉬면 풀린다: 정리했거나 모두 done 이 아니면 하던 작업이 이어지는 것이다
            let reopen = !runOpen || runOver ? startRun(now) : false
            guard !baseline, context.setting, !context.panelOpen, !dismissedThisRun, reopen || context.floatPresentation else { return .keep }
            autoOpened = true
            return .open
        case .finished:
            agentActive = false
            return .keep
        case .other:
            return .keep
        }
    }

    /// 새 작업의 시작을 기록한다. 끝나서 저절로 닫았던 화면이면 true(다시 연다)
    private mutating func startRun(_ now: Int64) -> Bool {
        defer { autoClosed = false }
        runStartedAt = now - BrowserAutoPolicy.startSlop
        badgeUntil = nil // 새 작업이 시작되면 지난 결과 알림은 거둔다
        userInteracted = false
        dismissedThisRun = false
        runOpen = true
        runOver = false
        endedAt = nil
        closeAt = nil
        restingSince = nil
        return autoClosed
    }

    /// 끝나면 끄기: 상태를 읽을 때마다(`done`·`observe` 다음에), 세션 상태가 바뀔 때, `recheckAt` 에 부른다.
    /// ① 모든 브라우저의 모든 작업이 done → 5초 뒤 닫는다 ② done 없이 턴이 끝남 → 60초 동안 쓰지 않고 입력도 쥐지 않으면 끄고 닫는다.
    /// 확인이 필요한 것이 남았거나, 사용자가 이번 작업 중 화면을 눌렀거나 탭을 고정했으면 그대로 둔다. 작업 하나에 한 번만 한다.
    public mutating func ending(_ browsers: [BrowserOverview.Browser], now: Int64,
                                context: BrowserAutoPolicy.EndContext) -> BrowserAutoPolicy.EndDecision {
        restingSince = context.sessionResting && !BrowserAutoPolicy.locked(browsers) ? restingSince ?? now : nil
        let running = browsers.contains(where: \.status.running)
        let lastUse = browsers.filter(\.status.running).flatMap(\.status.tabs).compactMap(\.usedAt).max().map { Int64($0) }
        if let endedAt, let lastUse, lastUse > endedAt {
            // 끄려는 순간 다시 썼다(abx 가 끄지 않는다): 잠금이 이어져 시작이 따로 보이지 않는다
            return .init(open: startRun(lastUse) && !context.open && context.setting)
        }
        if runOpen, runOver, BrowserAutoPolicy.working(browsers, now: now) {
            _ = startRun(now) // 모두 done 이었는데 잠금이 풀리기 전에 다음 작업이 이어졌다
        } else if !running || BrowserAutoPolicy.workDone(browsers, since: runStartedAt, now: now) {
            runOver = true
        }
        guard runOpen, !userInteracted, !context.pinned, !BrowserAutoPolicy.needsUser(browsers) else {
            closeAt = nil
            // 누르거나 고정한 화면은 두지만, 턴이 끝난 지 오래면 이 작업은 끝났다: 다음에 쓰는 것은 새 작업이다
            guard runOpen, !runOver, let restingSince, !BrowserAutoPolicy.needsUser(browsers) else { return .init() }
            let over = max(restingSince, lastUse ?? 0) + BrowserAutoPolicy.turnEndDelay
            guard now >= over else { return .init(recheckAt: over) }
            runOver = true
            return .init()
        }
        let at: Int64, unused: Int
        if BrowserAutoPolicy.allDone(browsers, since: runStartedAt, now: now) {
            at = closeAt ?? now + BrowserAutoPolicy.closeDelay
            closeAt = at
            unused = Int(BrowserAutoPolicy.closeDelay / 1000)
        } else {
            closeAt = nil
            guard let restingSince, running || context.open else { return .init() }
            at = max(restingSince, lastUse ?? 0) + BrowserAutoPolicy.turnEndDelay
            unused = Int(BrowserAutoPolicy.turnEndDelay / 1000)
        }
        guard now >= at else { return .init(recheckAt: at) }
        runOpen = false
        endedAt = now
        closeAt = nil
        badgeUntil = nil // 남은 결과가 없다
        autoClosed = context.open
        return .init(close: context.open, rest: running ? unused : nil)
    }

    /// 사람이 브라우저 화면을 열었다(🌐·⌘⇧B…): 저절로 닫을 때를 처음부터 다시 센다. 결과 알림도 거둔다(보는 중).
    public mutating func userOpened() {
        autoOpened = false
        autoClosed = false
        dismissedThisRun = false
        closeAt = nil
        restingSince = nil
        badgeUntil = nil
    }

    /// 사람이 작은 창을 닫았다. 작업이 끝나지 않았으면(에이전트가 생각하는 중이어도) 같은 작업에서는 다시 열지 않는다.
    public mutating func userClosed() {
        autoOpened = false
        autoClosed = false
        badgeUntil = nil
        if runOpen, !runOver { dismissedThisRun = true }
    }

    /// 사람이 창 안을 눌렀거나 제어를 가져왔다(보기만 한 것은 아님)
    public mutating func userInteracted(panelOpen: Bool) {
        guard panelOpen else { return }
        userInteracted = true
        badgeUntil = nil
    }

    /// 이 세션이 화면에 나타났고 작은 창이 열려 있다(보는 중): 결과 알림을 거둔다
    public mutating func looked() { badgeUntil = nil }

    /// 모든 브라우저의 done 파일을 함께 받는다(여러 작업). 새로 끝난 작업이 없으면 `handled == false`.
    /// 결과를 남긴 작업이 있으면 가장 늦은 것을 보인다. 닫는 것은 `ending` 이 정한다.
    public mutating func done(browsers: [BrowserOverview.Browser], now: Int64,
                              context: BrowserAutoPolicy.Context) -> BrowserAutoPolicy.DoneDecision {
        var fresh: [(task: BrowserOverview.TaskRef, done: AbxDone)] = []
        for browser in browsers {
            for (key, done) in browser.dones {
                let task = BrowserOverview.TaskRef(browser: browser.id, task: key)
                guard done.at >= runStartedAt, done.at > (seenDones[task] ?? 0) else { continue }
                seenDones[task] = done.at
                fresh.append((task, done))
            }
        }
        let ignored = BrowserAutoPolicy.DoneDecision(handled: false, panel: .keep, show: nil, badge: false)
        guard let latest = fresh.map(\.done).max(by: { $0.at < $1.at }) else { return ignored }
        var combined = latest
        var source: String?
        if let result = fresh.filter({ !$0.done.requested.isEmpty }).max(by: { $0.done.at < $1.done.at }) {
            combined = result.done
            source = result.task.browser
        }
        combined.at = max(latest.at, (lastDoneAt ?? 0) + 1) // 작업마다 걸렀으므로 늦게 읽힌 것도 처리한다
        let dismissed = dismissedThisRun
        let decision = done(combined, browser: source, now: now, context: context)
        // 여러 작업 중 하나만 끝났으면 이번 작업은 이어진다: 닫음 기록도 남긴다
        if dismissed, !BrowserAutoPolicy.workDone(browsers, since: runStartedAt, now: now) { dismissedThisRun = true }
        return decision
    }

    /// done.json 을 받았다(`browser`: 추가 브라우저의 것이면 그 id). 지난 작업의 것(`at` 이 작업 시작보다 오래됨)이거나
    /// 이미 처리한 것이면 `handled == false`.
    public mutating func done(_ done: AbxDone, browser: String? = nil, now: Int64,
                              context: BrowserAutoPolicy.Context) -> BrowserAutoPolicy.DoneDecision {
        let ignored = BrowserAutoPolicy.DoneDecision(handled: false, panel: .keep, show: nil, badge: false)
        guard done.at >= runStartedAt, done.at > (lastDoneAt ?? 0) else { return ignored }
        lastDoneAt = done.at
        dismissedThisRun = false // 신호가 왔다: 이번 작업의 닫음 기록은 거둔다
        if !runOpen { runOver = false }
        runOpen = true // 너무 짧아 시작을 보지 못한 작업도 끝나면 끈다
        endedAt = nil

        if let tab = done.requested.first {
            // 사용자에게 남긴 결과: 열어 둔 창은 그대로 두고, 닫혀 있고 자동 열기가 켜져 있으면 연다. 첫 탭을 보인다.
            badgeUntil = now + BrowserAutoPolicy.badgeDuration
            var panel = BrowserAutoPolicy.Panel.keep
            if context.floatPresentation, !context.panelOpen, context.setting { panel = .open }
            let shows = context.floatPresentation && (context.panelOpen || context.setting)
            autoOpened = false // 결과를 남긴 창은 이제 사람이 볼 것이다
            return BrowserAutoPolicy.DoneDecision(handled: true, panel: panel,
                                                  show: shows ? BrowserOverview.TabRef(browser: browser, targetId: tab) : nil, badge: true)
        }
        return BrowserAutoPolicy.DoneDecision(handled: true, panel: .keep, show: nil, badge: false)
    }
}
