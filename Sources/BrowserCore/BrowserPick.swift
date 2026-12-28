import Foundation

/// 브라우저 화면이 무엇을 보일지 고른 것과 고른 쪽(순수 로직, 화면마다 하나). 고름은 `BrowserOverview.update` 에 넣고 돌려받은 값을 `reflect` 로 되넣는다.
/// 에이전트가 결과를 남기면(`abx done --keep`) 앱이 그 탭을 보이지만, 사람이 고른 것이 있거나 쥔 탭이 있으면 화면을 바꾸지 않는다 —
/// 그때 결과는 🌐 알약과 "모두 보기" 단추가 알린다.
public struct BrowserPick: Equatable, Sendable {
    public enum By: Equatable, Sendable {
        /// 앱: 고른 것이 없거나(저절로 정함) 결과 탭을 보인다
        case app
        /// 앱이 보인 결과를 사람이 눌렀다 — 앱이 다시 바꾸지 않는다(사람이 고정한 것은 아니다)
        case touched
        case user
    }

    public private(set) var choice: BrowserOverview.Choice = .automatic
    public private(set) var by: By = .app
    /// 보일지 아직 정하지 않은 결과 탭(화면이 가려져 있으면 다시 보일 때 정한다)
    private var result: BrowserOverview.TabRef?
    /// 다른 작업이 일하는 중이라 결과 보이기를 미뤘다
    private var waiting = false

    public init() {}

    /// 탭에 고정했다
    public var pinned: Bool { if case .tab = choice { return true } else { return false } }
    /// 사람이 탭에 고정했다
    public var pinnedByUser: Bool { pinned && by == .user }

    /// 사람이 골랐다
    public mutating func choose(_ choice: BrowserOverview.Choice) {
        self.choice = choice
        by = choice == .automatic ? .app : .user
        result = nil
    }

    /// 사람이 화면을 눌렀다
    public mutating func touch() {
        if by == .app, choice != .automatic { by = .touched }
    }

    /// 에이전트가 남긴 결과 탭. 보일지는 `settle` 이 정한다
    public mutating func offer(_ tab: BrowserOverview.TabRef) {
        result = tab
        waiting = false
    }

    /// 규칙이 돌려준 고름(고른 작업·탭이 사라졌으면 `.automatic`)
    public mutating func reflect(_ choice: BrowserOverview.Choice) {
        guard choice != self.choice else { return }
        self.choice = choice
        by = .app
    }

    /// 결과 탭을 보일지 정한다(사라진 고름을 `reflect` 로 거둔 뒤에). 고름이 바뀌었으면 true.
    /// 고른 것 없이 모두 보는 중이고 아직 일하는 작업이 있으면(`layout`) 미룬다: 결과도 그 안에 보인다. 모두 멈추면 보인다
    public mutating func settle(holding: Bool, layout: BrowserOverview.Layout? = nil) -> Bool {
        guard let tab = result else { return false }
        if choice == .automatic, let layout, waiting || layout.mode == .grid, layout.cards.contains(where: { $0.state == .working }) {
            waiting = true // 결과 칸이 사라져 한 화면이 된 뒤에도 일하는 작업을 밀어내지 않는다
            return false
        }
        result = nil
        guard by == .app, !holding, choice != .tab(tab) else { return false }
        choice = .tab(tab)
        return true
    }

    /// 새 작업이 시작됐다: 앱이 보인 결과만 풀어 새 작업을 따라간다(사람이 쥔 화면은 그대로)
    public mutating func runStarted(holding: Bool) {
        result = nil
        if by == .app, !holding { choice = .automatic }
    }

    /// 고정한 탭에서 연 새 탭으로, 또는 되돌아 연 탭으로 고정을 옮긴다(고른 쪽은 그대로)
    fileprivate mutating func move(from: BrowserOverview.TabRef, to: BrowserOverview.TabRef) {
        if choice == .tab(from) { choice = .tab(to) }
    }

    /// 사람이 쥔 탭이 있다: 보이는 탭의 제어가 사람에게 있거나(넘겨받는 중까지), 어느 브라우저에든 사람이 가져온 탭이 있다
    public static func holding(_ browsers: [BrowserOverview.Browser], showing: BrowserOverview.TabRef?) -> Bool {
        browsers.contains { browser in
            if browser.status.handoff == AbxHandoff.takeMessage || browser.liveHandoffs.contains(where: { $0.by == .user }) { return true }
            guard let showing, showing.browser == browser.id, browser.hasTab(showing.targetId) else { return false }
            return [.user, .switching].contains(browser.status.control(of: showing.targetId))
        }
    }
}

/// 사람이 쥔 탭에서 연 새 탭들(로그인 창 등). 새 탭을 보이다가 그 탭이 닫히면 연 탭과 고정을 그대로 되돌린다.
public struct BrowserPopups: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var tab: BrowserOverview.TabRef
        var opener: BrowserOverview.TabRef
        /// 이 탭을 보인다. 제어를 돌려줬으면 더는 붙들지 않는다(고정만 되돌린다)
        var followed = true
    }

    private var entries: [Entry] = []

    public init() {}

    /// 지금 보일 새 탭
    public var current: BrowserOverview.TabRef? { entries.last { $0.followed }?.tab }

    public func opener(of tab: BrowserOverview.TabRef) -> BrowserOverview.TabRef? { entries.last { $0.tab == tab }?.opener }

    /// 보던 탭 `opener` 가 새 탭을 열었다. 연 탭에 고정했으면 새 탭으로 옮긴다
    public mutating func opened(_ tab: BrowserOverview.TabRef, by opener: BrowserOverview.TabRef, pick: inout BrowserPick) {
        entries.append(Entry(tab: tab, opener: opener))
        pick.move(from: opener, to: tab)
    }

    /// 닫힌 새 탭을 걷고 고정을 연 탭으로 되돌린다. 보이던 새 탭이 닫혔으면 다시 보일 탭을 돌려준다
    public mutating func settle(pick: inout BrowserPick, isOpen: (BrowserOverview.TabRef) -> Bool,
                                isHeld: (BrowserOverview.TabRef) -> Bool) -> BrowserOverview.TabRef? {
        var back: BrowserOverview.TabRef?
        while let i = entries.lastIndex(where: { !isOpen($0.tab) }) {
            let gone = entries.remove(at: i)
            pick.move(from: gone.tab, to: gone.opener)
            // 그 탭이 또 연 탭은 이제 그 탭을 연 탭으로 돌아간다
            for j in entries.indices where entries[j].opener == gone.tab { entries[j].opener = gone.opener }
            if gone.followed, back == nil || back == gone.tab { back = gone.opener }
        }
        for i in entries.indices where !isHeld(entries[i].tab) { entries[i].followed = false }
        return back
    }

    /// 사람이 다른 것을 골랐다
    public mutating func clear() { entries = [] }
}
