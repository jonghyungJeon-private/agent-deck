import BrowserCore
import Foundation

/// 에이전트가 브라우저를 쓰기 시작하면 세션 창 안 작은 창을 자동으로 열고, 확인할 것 없이 끝나면 브라우저를 끄고 화면을 닫는다.
/// 결정은 모두 순수 로직(`BrowserCore/BrowserAutoOpen` — `BrowserAutoState`)이 하고, 이 클래스는 신호를 모아 알려 주고
/// 돌려받은 결정을 화면(ToolWindowsController 가 단 클로저)에 옮긴다. 세션(화면 ID)마다 상태가 따로이고 메모리에만 둔다.
/// - 신호: `BrowserStatusStore` 가 abx 폴더 쓰기 이벤트(0.15초 모음) 또는 2초 주기로 모든 브라우저(기본 + 추가)를 읽어 `browsersChanged` 로 알린다
/// - 시작: 어느 브라우저든 제어가 agent(잠금 소켓 + 살아 있는 잠금 pid)
/// - 끝: 작업마다의 `<세션>.done.<작업 key>.json`, 없으면 세션의 턴이 끝나고 60초(`BrowserAutoState.ending`)
final class BrowserAutoController {
    // MARK: 화면이 다는 것(메인 스레드)

    /// 설정 "에이전트가 브라우저를 쓰면 작은 창 자동으로 열기"
    var setting: () -> Bool = { true }
    /// 그 세션이 브라우저를 세션 창 안 작은 창으로 보는 중인가(별도 창이면 아무것도 하지 않는다)
    var floatPresentation: (String) -> Bool = { _ in false }
    /// 그 세션의 브라우저 화면이 열려 있나: 작은 창(열림 기록 기준 — 지금 보이는 세션이 아니어도)·도크·별도 창
    var panelOpen: (String) -> Bool = { _ in false }
    /// 세션 목록을 처음 받았는지(받기 전의 빈 상태로 "처음 본 것" 기준을 잡으면, 이미 일하던 에이전트를 새 작업으로 본다)
    var discovered: () -> Bool = { true }
    /// 사용자가 탭을 고정했나
    var pinned: (String) -> Bool = { _ in false }
    /// 세션의 턴이 끝나 쉬는 중인가(완료·쉬는 중 — 입력 대기·오케스트레이션은 아님)
    var sessionResting: (String) -> Bool = { _ in false }
    /// 답하지 않은 대화상자가 있는 탭(브라우저 id → targetId) — 화면을 받는 동안만 안다
    var dialogs: (String) -> [String?: Set<String>] = { _ in [:] }
    /// 켜진 브라우저마다 `abx rest --if-unused-for <초>`
    var rest: (String, Int) -> Void = { _, _ in }
    /// 새 작업이 시작됐다(지난 결과로 자동으로 고정한 탭을 푼다)
    var runStarted: (String) -> Void = { _ in }
    /// 그 세션의 화면을 자동으로 열거나 닫는다(키보드를 가져가지 않고, 보이는 세션이면 부드럽게)
    var setPanel: (String, Bool) -> Void = { _, _ in }
    /// 그 세션의 작은 창에서 탭(어느 브라우저의 것인지까지)을 보인다
    var showTab: (String, BrowserOverview.TabRef) -> Void = { _, _ in }
    /// 🌐 알약("결과 있음")이 바뀜
    var onBadgeChanged: (() -> Void)?

    private(set) var states: [String: BrowserAutoState] = [:]
    private let launchedAt: Int64
    private let clock: () -> Int64
    /// 앱을 켠 뒤 첫 상태를 받았나(그 첫 상태는 이미 도는 작업이라 자동으로 열지 않는다)
    private var primed = false
    var isPrimed: Bool { primed }
    private var badgeTimers: [String: DispatchWorkItem] = [:]
    private var endTimers: [String: DispatchWorkItem] = [:]
    /// 마지막으로 읽은 브라우저들(세션 상태가 바뀌거나 시간이 됐을 때 다시 본다)
    private var panes: [String: [BrowserOverview.Browser]] = [:]

    init(clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.clock = clock
        launchedAt = clock()
    }

    private func context(_ id: String) -> BrowserAutoPolicy.Context {
        BrowserAutoPolicy.Context(setting: setting(), floatPresentation: floatPresentation(id), panelOpen: panelOpen(id))
    }

    /// 자동으로 열거나 닫는다(그 열림·닫힘이 사람이 한 것으로 기록되지 않게 하는 일은 setPanel 을 다는 쪽이 한다)
    private func act(_ id: String, open: Bool) { setPanel(id, open) }

    // MARK: 신호

    /// 브라우저들이 바뀜(화면 ID → 모든 브라우저). done 을 먼저 본다: 끝난 작업의 done 과 다음 작업의 시작이 함께 읽히면 지난 결과부터 처리한다
    func browsersChanged(_ panes: [String: [BrowserOverview.Browser]]) {
        self.panes = panes
        doneChanged(panes)
        statusChanged(panes)
        for id in Array(states.keys) { checkEnding(id) }
    }

    /// 세션들의 상태(일하는 중·쉬는 중)가 바뀜
    func sessionsChanged() {
        for id in Array(states.keys) { checkEnding(id) }
    }

    /// 끝나면 끄기: 모든 작업이 done 이거나 done 없이 턴이 끝난 세션의 브라우저를 끄고 화면을 닫는다
    private func checkEnding(_ id: String) {
        endTimers.removeValue(forKey: id)?.cancel()
        // 첫 상태로는 정하지 않는다(세션 목록을 받기 전에는 쉬는 중인지도 모른다)
        guard primed, var state = states[id] else { return }
        let dialogs = dialogs(id)
        let browsers = (panes[id] ?? []).map { browser -> BrowserOverview.Browser in
            var browser = browser
            browser.dialogs.formUnion(dialogs[browser.id] ?? [])
            return browser
        }
        let now = clock()
        let decision = state.ending(browsers, now: now, context: .init(open: panelOpen(id), pinned: pinned(id), sessionResting: sessionResting(id),
                                                                       setting: setting()))
        let started = states[id]?.runStartedAt != state.runStartedAt
        states[id] = state
        if started { runStarted(id) }
        if decision.close { act(id, open: false) }
        if decision.open { act(id, open: true) }
        if let seconds = decision.rest { rest(id, seconds) }
        if state.badgeUntil == nil, badgeTimers[id] != nil { cancelBadgeTimer(id); onBadgeChanged?() }
        if let at = decision.recheckAt {
            let work = DispatchWorkItem { [weak self] in self?.endTimers[id] = nil; self?.checkEnding(id) }
            endTimers[id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, at - now)) + 20), execute: work)
        }
    }

    /// 꺼진 브라우저의 글을 "끝나서 껐습니다"로 할지
    func endedOff(_ id: String) -> Bool { BrowserAutoPolicy.endedOff(panes[id] ?? [], endedAt: states[id]?.endedAt) }

    /// 에이전트 작업의 시작·끝(모든 브라우저를 합쳐)
    private func statusChanged(_ panes: [String: [BrowserOverview.Browser]]) {
        let now = clock()
        for id in Set(panes.keys).union(states.keys) {
            let phase = BrowserAutoPolicy.phase(ofAll: panes[id] ?? [])
            if states[id] == nil, phase != .working { continue } // 한 번도 일하지 않은 세션은 기록하지 않는다
            var state = states[id] ?? BrowserAutoState(launchedAt: launchedAt)
            let panel = state.observe(phase, now: now, context: context(id), baseline: !primed)
            let started = states[id]?.runStartedAt != state.runStartedAt
            states[id] = state
            if started { runStarted(id) }
            if panel == .open {
                act(id, open: true)
                // 열지 못했으면(세션 창이 없는 등) 자동으로 연 것으로 치지 않는다
                if !panelOpen(id) { states[id]?.autoOpened = false }
            }
            if state.badgeUntil == nil, badgeTimers[id] != nil { cancelBadgeTimer(id) }
        }
        if discovered() { primed = true }
        onBadgeChanged?()
    }

    /// 새로 끝난 작업이 있는지(done 파일)
    private func doneChanged(_ panes: [String: [BrowserOverview.Browser]]) {
        let now = clock()
        var changed = false
        for (id, browsers) in panes where browsers.contains(where: { !$0.dones.isEmpty }) {
            var state = states[id] ?? BrowserAutoState(launchedAt: launchedAt)
            let decision = state.done(browsers: browsers, now: now, context: context(id))
            guard decision.handled else { continue }
            states[id] = state
            switch decision.panel {
            case .open:
                act(id, open: true)
                if !panelOpen(id) { states[id]?.autoOpened = false }
            case .keep: break
            }
            if let tab = decision.show { showTab(id, tab) }
            if decision.badge { scheduleBadgeExpiry(id) }
            changed = true
        }
        if changed { onBadgeChanged?() }
    }

    /// 사람이 세션의 브라우저 화면을 열거나 닫았다(자동이 아닌 열림·닫힘)
    func userToggled(_ id: String, open: Bool) {
        var state = states[id] ?? BrowserAutoState(launchedAt: launchedAt)
        if open { state.userOpened() } else { state.userClosed() }
        states[id] = state
        cancelBadgeTimer(id)
        onBadgeChanged?()
        checkEnding(id)
    }

    /// 사람이 창 안을 눌렀거나 제어를 가져왔다
    func userInteracted(_ id: String) {
        var state = states[id] ?? BrowserAutoState(launchedAt: launchedAt)
        let hadBadge = state.badgeUntil != nil
        state.userInteracted(panelOpen: panelOpen(id))
        states[id] = state
        if hadBadge { cancelBadgeTimer(id); onBadgeChanged?() }
    }

    /// 세션 창에서 고른 세션이 id 로 바뀜: 열려 있는 창을 보게 됐으니 결과 알림을 거둔다
    func sessionShown(_ id: String?) {
        guard let id, var state = states[id], state.badgeUntil != nil, panelOpen(id) else { return }
        state.looked()
        states[id] = state
        cancelBadgeTimer(id)
        onBadgeChanged?()
    }

    /// 세션이 닫힘
    func forget(_ id: String) {
        states[id] = nil
        panes[id] = nil
        cancelBadgeTimer(id)
        endTimers.removeValue(forKey: id)?.cancel()
    }

    /// 🌐 알약에 "결과 있음"을 보일 때
    func badge(_ id: String?) -> Bool {
        guard let id, let state = states[id] else { return false }
        return state.badge(at: clock())
    }

    private func scheduleBadgeExpiry(_ id: String) {
        cancelBadgeTimer(id)
        let work = DispatchWorkItem { [weak self] in
            self?.badgeTimers[id] = nil
            self?.onBadgeChanged?()
        }
        badgeTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(BrowserAutoPolicy.badgeDuration)) + .milliseconds(50), execute: work)
    }

    private func cancelBadgeTimer(_ id: String) {
        badgeTimers.removeValue(forKey: id)?.cancel()
    }

    // MARK: 시험

    /// 시험 명령 `browser-autostate`: 세션마다 자동 열기·닫기 기록
    var debugSummary: String {
        var lines = ["browser-autostate setting=\(setting() ? "on" : "off") primed=\(primed)"]
        for (id, state) in states.sorted(by: { $0.key < $1.key }) {
            lines.append("browser-autostate \(id.prefix(4)) autoOpened=\(state.autoOpened) dismissed=\(state.dismissedThisRun) "
                + "lastDoneAt=\(state.lastDoneAt.map(String.init) ?? "-") badge=\(state.badge(at: clock())) "
                + "interacted=\(state.userInteracted) agentActive=\(state.agentActive) runStartedAt=\(state.runStartedAt) "
                + "open=\(panelOpen(id)) float=\(floatPresentation(id)) runOpen=\(state.runOpen) runOver=\(state.runOver) endedAt=\(state.endedAt.map(String.init) ?? "-") "
                + "closeAt=\(state.closeAt.map(String.init) ?? "-") autoClosed=\(state.autoClosed) pinned=\(pinned(id)) resting=\(sessionResting(id))")
        }
        return lines.joined(separator: "\n")
    }
}
