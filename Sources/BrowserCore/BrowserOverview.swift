import Foundation

/// "모두 보기" 규칙(순수 로직): 화면 하나의 기본 브라우저와 추가 브라우저의 모든 작업에서, 한 화면으로 볼지 격자로 볼지,
/// 어떤 칸을 어떤 순서·상태·글로 보이고 무엇을 스트림할지 정한다. 화면은 돌려받은 `Layout` 을 그대로 그린다.
/// 처음 나타난 순서, 방금 끝난 작업의 이름·탭, 크게 보고 있는 탭을 기억하므로 화면(세션)마다 하나를 계속 쓴다.
public struct BrowserOverview: Equatable, Sendable {
    public struct TaskRef: Hashable, Sendable {
        /// 추가 브라우저 id(`b2`), 기본 브라우저는 nil
        public var browser: String?
        /// `main` 또는 `s<id>`
        public var task: String
        public init(browser: String? = nil, task: String) {
            self.browser = browser
            self.task = task
        }
    }

    public struct TabRef: Hashable, Sendable {
        public var browser: String?
        public var targetId: String
        public init(browser: String? = nil, targetId: String) {
            self.browser = browser
            self.targetId = targetId
        }
    }

    /// 사용자가 고른 것
    public enum Choice: Equatable, Sendable {
        /// 고른 것이 없다
        case automatic
        /// "모두 보기"를 눌렀다
        case all
        /// 작업(칸)을 골랐다 — 그 작업을 따라간다
        case task(TaskRef)
        /// 탭을 골랐다 — 그 탭에 고정
        case tab(TabRef)
    }

    /// 브라우저 하나의 지금
    public struct Browser: Equatable, Sendable {
        /// 추가 브라우저 id, 기본 브라우저는 nil
        public var id: String?
        /// 추가 브라우저 이름
        public var name: String?
        public var status: AbxStatus
        /// 작업 key → done 파일(`AbxStateReader.dones`)
        public var dones: [String: AbxDone]
        /// 브라우저(CDP)가 지금 연 탭들. 알면 이것으로 탭이 있는지 판단한다. 연결하지 않았으면 nil(`tabs.json` 으로)
        public var pages: Set<String>?
        /// 응답 없는 탭
        public var unresponsive: Set<String>
        /// 대화상자가 막고 있는 탭
        public var dialogs: Set<String>

        public init(id: String? = nil, name: String? = nil, status: AbxStatus, dones: [String: AbxDone] = [:],
                    pages: Set<String>? = nil, unresponsive: Set<String> = [], dialogs: Set<String> = []) {
            self.id = id
            self.name = name
            self.status = status
            self.dones = dones
            self.pages = pages
            self.unresponsive = unresponsive
            self.dialogs = dialogs
        }

        func hasTab(_ targetId: String) -> Bool {
            pages?.contains(targetId) ?? status.tabs.contains { $0.targetId == targetId }
        }

        var liveHandoffs: [AbxHandoff] { status.liveHandoffs(hasTab: hasTab) }
    }

    public enum CardState: Equatable, Sendable {
        case working, needsUser, userControlling, finished, result

        public var label: String {
            switch self {
            case .working: return "작업 중"
            case .needsUser: return "내 조작 필요"
            case .userControlling: return "내가 조작 중"
            case .finished: return "끝남"
            case .result: return "결과 있음"
            }
        }

        /// "모두 보기" 단추에 보일 때 급한 순(작을수록 급함)
        var urgency: Int {
            switch self {
            case .needsUser: return 0
            case .userControlling: return 1
            case .result: return 2
            case .working: return 3
            case .finished: return 4
            }
        }
    }

    /// 그림 대신(또는 함께) 글로 알릴 것
    public enum Notice: Equatable, Sendable {
        case resting, off, unresponsive, dialog

        public var label: String {
            switch self {
            case .resting: return "쉬는 중"
            case .off: return "꺼짐"
            case .unresponsive: return "페이지 응답 없음"
            case .dialog: return "대화상자 막힘"
            }
        }
    }

    public struct Card: Equatable, Sendable, Identifiable {
        public var id: TaskRef
        /// 작업 이름(main 은 "메인")
        public var name: String
        /// 추가 브라우저면 그 이름
        public var browserName: String?
        public var state: CardState
        /// 넘기기를 요청했고 진행 중인 동작이 끝나길 기다리는 중
        public var switching: Bool = false
        public var notice: Notice?
        /// 페이지 제목
        public var title: String
        /// 칸에 그릴 탭(닫혔으면 마지막 그림의 탭)
        public var targetId: String?
        /// 지금 실시간으로 그린다
        public var live: Bool = false
        /// 마지막 그림 + "멈춤"
        public var paused: Bool = false

        public var statusText: String {
            switch notice {
            case nil: return state.label
            // 꺼져 있어도 사용자가 할 일이 남았으면 함께 알린다
            case .resting?, .off?: return state == .needsUser ? "\(state.label) · \(notice!.label)" : notice!.label
            case let notice?: return "\(state.label) · \(notice.label)"
            }
        }
    }

    public enum Mode: Equatable, Sendable { case single, grid }

    /// 크게 보는 것
    public struct Focus: Equatable, Sendable {
        public var browser: String?
        /// 탭이 작업에 속하지 않으면(사람의 탭) nil
        public var task: String?
        public var targetId: String?
        public init(browser: String? = nil, task: String? = nil, targetId: String? = nil) {
            self.browser = browser
            self.task = task
            self.targetId = targetId
        }
    }

    /// "모두 보기" 단추
    public struct AllButton: Equatable, Sendable {
        public var count: Int
        /// 가장 급한 상태
        public var state: CardState
    }

    public struct Layout: Equatable, Sendable {
        public var mode: Mode
        /// 보일 작업들(조작 필요 먼저, 그다음 처음 나타난 순서). 한 화면일 때도 있다
        public var cards: [Card]
        /// `single` 일 때 보일 것. nil 이면 화면이 하던 대로(에이전트의 활성 탭)
        public var focus: Focus?
        /// 스트림할 탭
        public var stream: [TabRef]
        /// 격자 열 수
        public var columns: Int
        /// nil 이면 단추를 보이지 않는다
        public var allButton: AllButton?
        /// 반영한 고름 — 고른 작업·탭이 사라졌거나, "모두 보기"인데 사람이 쥔 화면을 지키느라 한 화면이면 `.automatic`.
        /// 화면은 이 값을 다음에 꼭 다시 넣는다(지난 값과 다른 고름은 사람이 방금 고른 것으로 본다)
        public var choice: Choice

        /// 그 브라우저에 쓸 `watch.json`. 한 화면인데 `focus` 가 없으면 nil(화면이 보는 탭으로 직접 만든다)
        public func watch(browser: String?) -> AbxWatch? {
            if mode == .grid {
                return AbxWatch(targetId: "", pinned: false, shown: stream.filter { $0.browser == browser }.map(\.targetId))
            }
            guard let focus else { return nil }
            guard focus.browser == browser else { return AbxWatch(targetId: "", pinned: false) }
            var pinned = false
            if case .tab = choice { pinned = true }
            return AbxWatch(targetId: focus.targetId ?? "", pinned: pinned, space: pinned ? nil : focus.task)
        }
    }

    public static let minimumCardWidth: Double = 280
    public static let maximumColumns = 3
    public static let maximumLive = 6
    public static let resultDuration: Int64 = 60_000
    public static let finishedDuration: Int64 = 5_000

    private struct Remembered: Equatable, Sendable {
        var name: String
        var title: String
        var targetId: String?
    }

    /// 작업이 처음 칸이 된 순서
    private var order: [TaskRef] = []
    /// 작업을 끝내며 탭이 닫혀도 칸에 이름·제목이 남게
    private var remembered: [TaskRef: Remembered] = [:]
    /// 한 화면에서 보인 것(격자면 nil)
    private var shown: Focus?
    private var lastChoice: Choice = .automatic
    private var lastMode: Mode = .single

    public init() {}

    public static func columns(width: Double, count: Int, spacing: Double = 8) -> Int {
        let fit = Int((max(width, 0) + spacing) / (minimumCardWidth + spacing))
        return max(1, min(fit, maximumColumns, count))
    }

    /// 지금의 배치. `browsers` 는 기본 브라우저 먼저.
    /// - width: 격자의 너비(pt)
    /// - onScreen: 스크롤에서 보이는 칸(nil = 모두)
    /// - showing: 화면이 한 화면으로 실제 보이는 탭(`focus` 가 없어 화면이 정했을 때). nil 이면 지난 `focus`
    public mutating func update(_ browsers: [Browser], choice: Choice = .automatic, now: Int64, width: Double = 0,
                                spacing: Double = 8, onScreen: Set<TaskRef>? = nil, showing: TabRef? = nil) -> Layout {
        var tasks: [TaskRef: AbxTask] = [:]
        var cards: [Card] = []
        for browser in browsers {
            let own = browser.status.tasks(at: now)
            for task in own { tasks[TaskRef(browser: browser.id, task: task.key)] = task }
            cards += self.cards(of: browser, tasks: own, now: now)
        }
        forget(keeping: browsers)
        for card in cards where !order.contains(card.id) { order.append(card.id) }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        cards.sort {
            let a = $0.state == .needsUser ? 0 : 1, b = $1.state == .needsUser ? 0 : 1
            return a != b ? a < b : rank[$0.id, default: 0] < rank[$1.id, default: 0]
        }

        func browser(_ id: String?) -> Browser? { browsers.first { $0.id == id } }
        func focus(tab: TabRef) -> Focus {
            let task = browser(tab.browser)?.status.tabs.first { $0.targetId == tab.targetId }?.taskKey
            return Focus(browser: tab.browser, task: task, targetId: tab.targetId)
        }
        func focus(task ref: TaskRef) -> Focus {
            let target = cards.first { $0.id == ref }?.targetId ?? tasks[ref]?.currentTab?.targetId
            return Focus(browser: ref.browser, task: ref.task, targetId: target)
        }

        var effective = choice
        switch choice {
        case .task(let ref) where tasks[ref] == nil && !cards.contains(where: { $0.id == ref }): effective = .automatic
        case .tab(let ref) where browser(ref.browser)?.hasTab(ref.targetId) != true: effective = .automatic
        default: break
        }

        // 사람이 쥔 화면은 저절로 바꾸지 않는다(고름을 바꾼 것은 사람이 한 일이라 따른다). 격자를 보던 중이면 쥔 화면이 없다
        var held: TabRef?
        if choice == lastChoice, lastMode == .single, let tab = showing ?? shown.flatMap({ f in f.targetId.map { TabRef(browser: f.browser, targetId: $0) } }),
           let own = browser(tab.browser), own.hasTab(tab.targetId),
           [.user, .switching].contains(own.status.control(of: tab.targetId)) {
            held = tab
        }
        // 다음에 "모두 보기"를 누르면 방금 고른 것으로 알 수 있게
        if held != nil, effective == .all { effective = .automatic }

        var mode = Mode.single
        var target: Focus?
        /// 저절로 따라간 작업(탭이 닫혀 `target` 을 비워도 남는다)
        var followed: TaskRef?
        switch effective {
        case .tab(let ref):
            target = focus(tab: ref)
        case .task(let ref):
            target = held.map(focus(tab:)) ?? focus(task: ref)
        case .all where !cards.isEmpty:
            mode = .grid
        case .all, .automatic:
            if let held {
                target = focus(tab: held)
            } else if cards.count >= 2 {
                mode = .grid
            } else {
                followed = cards.first?.id ?? shown.flatMap { f in f.task.map { TaskRef(browser: f.browser, task: $0) } }
                    .flatMap { tasks[$0] == nil ? nil : $0 }
                target = followed.map(focus(task:))
                // 따라가던 탭이 닫혔으면 예전처럼 활성 탭을 보인다
                if target.flatMap({ f in f.targetId.flatMap { browser(f.browser)?.hasTab($0) } }) != true { target = nil }
            }
        }
        shown = target
        lastChoice = effective
        lastMode = mode

        var stream: [TabRef] = []
        if mode == .grid {
            for index in cards.indices {
                let card = cards[index]
                guard let own = browser(card.id.browser), own.status.running, let id = card.targetId, own.hasTab(id) else { continue }
                if stream.count < Self.maximumLive, onScreen?.contains(card.id) != false {
                    cards[index].live = true
                    stream.append(TabRef(browser: card.id.browser, targetId: id))
                } else {
                    cards[index].paused = true
                }
            }
        } else if let target, let id = target.targetId, let own = browser(target.browser), own.status.running, own.hasTab(id) {
            stream = [TabRef(browser: target.browser, targetId: id)]
            for index in cards.indices where cards[index].id.browser == target.browser && cards[index].targetId == id {
                cards[index].live = true
            }
        }

        var button: AllButton?
        if mode == .single, let urgent = cards.map(\.state).min(by: { $0.urgency < $1.urgency }),
           cards.count >= 2 || cards[0].id != followed ?? target.flatMap({ f in f.task.map { TaskRef(browser: f.browser, task: $0) } }) {
            button = AllButton(count: cards.count, state: urgent)
        }
        return Layout(mode: mode, cards: cards, focus: target, stream: stream,
                      columns: Self.columns(width: width, count: cards.count, spacing: spacing), allButton: button, choice: effective)
    }

    /// 브라우저 하나에서 보일 칸(main 먼저, 그다음 공간 번호 순)
    private mutating func cards(of browser: Browser, tasks: [AbxTask], now: Int64) -> [Card] {
        let status = browser.status
        let byKey = Dictionary(uniqueKeysWithValues: tasks.map { ($0.key, $0) })
        var handoffs: [String: [AbxHandoff]] = [:]
        for handoff in browser.liveHandoffs {
            let tab = status.tabs.first { $0.targetId == handoff.targetId }
            // 사람의 탭을 사람이 쥔 것은 작업이 아니다
            if let key = tab?.taskKey ?? handoff.space ?? (handoff.by == .agent ? AbxTask.mainKey : nil) {
                handoffs[key, default: []].append(handoff)
            }
        }
        // 브라우저 전체를 넘겼으면 활성 탭의 작업에만 보인다(활성 탭이 사람의 것이면 칸이 없다). 활성 탭을 모르면 첫 작업이나 main 에
        let whole = status.handoff != nil || status.control == .user || status.control == .switching
        let wholeKey = !whole ? nil : status.activeTab == nil ? tasks.first?.key ?? AbxTask.mainKey : status.activeTab?.taskKey

        for task in tasks {
            let ref = TaskRef(browser: browser.id, task: task.key)
            remembered[ref] = Remembered(name: task.name, title: task.currentTab.map(Self.title) ?? "",
                                         targetId: task.currentTab?.targetId)
        }

        let keys = Set(byKey.keys).union(handoffs.keys).union(browser.dones.keys).union(wholeKey.map { [$0] } ?? [])
        return keys.sorted(by: AbxTask.precedes).compactMap { key -> Card? in
            let ref = TaskRef(browser: browser.id, task: key)
            let task = byKey[key]
            let memory = remembered[ref]
            let done = browser.dones[key]
            // done 뒤에 다시 쓴 탭이 있으면 지난 작업의 done 이다
            let finished = done.map { AbxTask.covered(usedAt: task?.usedAt, by: $0) } ?? false
            let own = handoffs[key] ?? []

            let state: CardState
            var target = task?.currentTab?.targetId ?? memory?.targetId
            var switching = false
            if let handoff = own.first(where: { $0.by == .agent }) ?? own.first {
                state = handoff.by == .agent ? .needsUser : .userControlling
                target = handoff.targetId
                switching = handoff.switching
            } else if key == wholeKey {
                state = status.handoff == AbxHandoff.takeMessage ? .userControlling : .needsUser
                target = status.activeTab?.targetId ?? target
                switching = status.control == .switching
            } else if task?.working == true, !finished {
                state = .working
            } else if let done, finished,
                      now - done.at < (done.requested.isEmpty ? Self.finishedDuration : Self.resultDuration) {
                state = done.requested.isEmpty ? .finished : .result
                if let result = done.requested.first(where: browser.hasTab) ?? done.requested.first { target = result }
            } else if !status.running, !finished, AbxTask.usedRecently(task?.usedAt, at: now) {
                state = .working // 일하다가 브라우저가 꺼졌다
            } else {
                return nil
            }

            var notice: Notice?
            if !status.running {
                notice = status.resting != nil ? .resting : .off
            } else if let target, browser.dialogs.contains(target) {
                notice = .dialog
            } else if let target, browser.unresponsive.contains(target) {
                notice = .unresponsive
            }
            let tab = status.tabs.first { $0.targetId == target }
            let card = Card(id: ref, name: memory?.name ?? (key == AbxTask.mainKey ? "메인" : "작업 \(key)"),
                            browserName: browser.id.map { browser.name ?? $0 }, state: state, switching: switching,
                            notice: notice, title: tab.map(Self.title) ?? memory?.title ?? "", targetId: target)
            remembered[ref] = Remembered(name: card.name, title: card.title, targetId: card.targetId)
            return card
        }
    }

    /// 없어진 추가 브라우저의 기억은 지운다. 작업의 기억은 남겨, 잠깐 안 보였다 다시 나타나도 제자리에 온다
    private mutating func forget(keeping browsers: [Browser]) {
        let ids = Set(browsers.map(\.id))
        order.removeAll { !ids.contains($0.browser) }
        remembered = remembered.filter { ids.contains($0.key.browser) }
    }

    private static func title(_ tab: AbxStatus.Tab) -> String {
        BrowserTabs.text(label: nil, page: BrowserTabs.Page(targetId: tab.targetId, url: tab.url, title: tab.title))
    }
}
