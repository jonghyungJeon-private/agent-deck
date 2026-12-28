import XCTest
@testable import BrowserCore

final class BrowserOverviewTests: XCTestCase {
    private typealias Ref = BrowserOverview.TaskRef
    private typealias Tab = BrowserOverview.TabRef
    private let now: Int64 = 1_000_000

    /// 공간 n 의 탭 "<prefix>n"
    private func tab(_ n: Int, _ prefix: String = "T", usedAgo: Int64 = 1_000, current: Bool = true) -> AbxStatus.Tab {
        AbxStatus.Tab(id: "t\(n)", targetId: "\(prefix)\(n)", url: "https://\(n)", title: "제목\(n)", active: false, openedBy: "agent",
                      space: n == 0 ? nil : .init(id: n, name: "작업\(n)"), current: current, usedAt: Double(now - usedAgo))
    }

    private func browser(_ tabs: [AbxStatus.Tab], id: String? = nil, control: AbxStatus.Control = .agent,
                         handoffs: [AbxHandoff] = [], dones: [String: AbxDone] = [:], running: Bool = true,
                         pages: Set<String>? = nil) -> BrowserOverview.Browser {
        var status = AbxStatus(session: id ?? "ad", running: running, headless: true, cdpUrl: nil, control: control, handoff: nil, tabs: tabs)
        status.handoffs = handoffs
        return BrowserOverview.Browser(id: id, name: id.map { "브라우저 \($0)" }, status: status, dones: dones, pages: pages)
    }

    private func handoff(_ target: String, _ by: AbxHandoff.By = .agent) -> AbxHandoff { AbxHandoff(targetId: target, by: by) }

    private func tasks(_ layout: BrowserOverview.Layout) -> [String] { layout.cards.map(\.id.task) }

    func testNoTaskIsOneScreenAsBefore() {
        var overview = BrowserOverview()
        let layout = overview.update([browser([], control: .idle)], now: now)
        XCTAssertEqual(layout.mode, .single)
        XCTAssertEqual(layout.cards, [])
        XCTAssertNil(layout.focus)
        XCTAssertNil(layout.allButton)
        XCTAssertEqual(layout.stream, [])
        XCTAssertNil(layout.watch(browser: nil))
        XCTAssertEqual(overview.update([], choice: .all, now: now).mode, .single)
    }

    func testOneTaskIsOneScreenFollowingItsCurrentTab() {
        var overview = BrowserOverview()
        let layout = overview.update([browser([tab(1)])], now: now)
        XCTAssertEqual(layout.mode, .single)
        XCTAssertEqual(layout.focus, .init(task: "s1", targetId: "T1"))
        XCTAssertEqual(layout.stream, [Tab(targetId: "T1")])
        XCTAssertNil(layout.allButton)
        XCTAssertEqual(layout.cards.map(\.statusText), ["작업 중"])
        XCTAssertEqual(layout.watch(browser: nil), AbxWatch(targetId: "T1", pinned: false, space: "s1"))
    }

    func testTwoTasksBecomeAGridAndSevenStreamSix() {
        var overview = BrowserOverview()
        var layout = overview.update([browser([tab(1), tab(2)])], now: now, width: 600)
        XCTAssertEqual(layout.mode, .grid)
        XCTAssertNil(layout.focus)
        XCTAssertNil(layout.allButton)
        XCTAssertEqual(layout.columns, 2)
        XCTAssertEqual(layout.cards.map(\.name), ["작업1", "작업2"])
        XCTAssertEqual(layout.cards.map(\.title), ["제목1", "제목2"])

        layout = overview.update([browser((1...7).map { tab($0) })], now: now, width: 2_000)
        XCTAssertEqual(layout.cards.count, 7)
        XCTAssertEqual(layout.columns, 3)
        XCTAssertEqual(layout.stream.map(\.targetId), ["T1", "T2", "T3", "T4", "T5", "T6"])
        XCTAssertEqual(layout.cards.map(\.paused), [false, false, false, false, false, false, true])
        XCTAssertEqual(layout.watch(browser: nil)?.shown, ["T1", "T2", "T3", "T4", "T5", "T6"])

        // 보이는 칸만
        layout = overview.update([browser((1...7).map { tab($0) })], now: now, onScreen: [Ref(task: "s7"), Ref(task: "s2")])
        XCTAssertEqual(layout.stream.map(\.targetId), ["T2", "T7"])
        XCTAssertEqual(layout.columns, 1)
    }

    func testColumns() {
        XCTAssertEqual(BrowserOverview.columns(width: 279, count: 4), 1)
        XCTAssertEqual(BrowserOverview.columns(width: 567, count: 4), 1)
        XCTAssertEqual(BrowserOverview.columns(width: 568, count: 4), 2)
        XCTAssertEqual(BrowserOverview.columns(width: 5_000, count: 9), 3)
        XCTAssertEqual(BrowserOverview.columns(width: 5_000, count: 0), 1)
    }

    func testNeedsUserSortsFirstAndTheRestKeepTheirPlaces() {
        var overview = BrowserOverview()
        _ = overview.update([browser([tab(3)])], now: now)
        // 나중에 나타난 s1 은 번호가 작아도 뒤에
        var layout = overview.update([browser([tab(1), tab(2), tab(3)])], now: now)
        XCTAssertEqual(tasks(layout), ["s3", "s1", "s2"])
        layout = overview.update([browser([tab(1), tab(2), tab(3)], handoffs: [handoff("T2")])], now: now)
        XCTAssertEqual(tasks(layout), ["s2", "s3", "s1"])
        XCTAssertEqual(layout.cards[0].statusText, "내 조작 필요")
        // 사용자가 가져간 것은 앞으로 오지 않는다
        layout = overview.update([browser([tab(1), tab(2), tab(3)], handoffs: [handoff("T1", .user)])], now: now)
        XCTAssertEqual(tasks(layout), ["s3", "s1", "s2"])
        XCTAssertEqual(layout.cards[1].state, .userControlling)
        // 잠깐 안 보였다 돌아와도 제자리
        _ = overview.update([browser([tab(1, usedAgo: 40_000), tab(2), tab(3)])], now: now)
        XCTAssertEqual(tasks(overview.update([browser([tab(1), tab(2), tab(3)])], now: now)), ["s3", "s1", "s2"])
    }

    func testChosenTaskStaysUntilItDisappearsOrAllIsPressed() {
        var overview = BrowserOverview()
        let choice = BrowserOverview.Choice.task(Ref(task: "s2"))
        var layout = overview.update([browser([tab(1), tab(2)])], choice: choice, now: now)
        XCTAssertEqual(layout.mode, .single)
        XCTAssertEqual(layout.focus?.targetId, "T2")
        XCTAssertEqual(layout.allButton, .init(count: 2, state: .working))
        // 다른 작업이 늘고 넘겨도 화면은 그대로, 단추만
        layout = overview.update([browser([tab(1), tab(2), tab(3)], handoffs: [handoff("T3")])], choice: choice, now: now)
        XCTAssertEqual(layout.focus?.targetId, "T2")
        XCTAssertEqual(layout.allButton, .init(count: 3, state: .needsUser))
        // 일을 멈춰 칸이 없어져도 작업이 있으면 그대로
        layout = overview.update([browser([tab(1), tab(2, usedAgo: 90_000)])], choice: choice, now: now)
        XCTAssertEqual(layout.focus?.targetId, "T2")
        XCTAssertEqual(layout.choice, choice)
        XCTAssertEqual(layout.allButton, .init(count: 1, state: .working))
        // 모두 보기
        XCTAssertEqual(overview.update([browser([tab(1), tab(2)])], choice: .all, now: now).mode, .grid)
        // 고른 작업이 사라지면 저절로
        _ = overview.update([browser([tab(1), tab(2)])], choice: choice, now: now)
        layout = overview.update([browser([tab(1), tab(3)])], choice: choice, now: now)
        XCTAssertEqual(layout.choice, .automatic)
        XCTAssertEqual(layout.mode, .grid)
    }

    func testChosenTabIsPinned() {
        var overview = BrowserOverview()
        let choice = BrowserOverview.Choice.tab(Tab(targetId: "T1"))
        var layout = overview.update([browser([tab(1), tab(2)])], choice: choice, now: now)
        XCTAssertEqual(layout.focus, .init(task: "s1", targetId: "T1"))
        XCTAssertEqual(layout.watch(browser: nil), AbxWatch(targetId: "T1", pinned: true))
        layout = overview.update([browser([tab(2)])], choice: choice, now: now)
        XCTAssertEqual(layout.choice, .automatic)
        XCTAssertEqual(layout.focus?.targetId, "T2")
    }

    func testTheScreenTheUserControlsNeverChangesByItself() {
        var overview = BrowserOverview()
        _ = overview.update([browser([tab(1)])], now: now)
        _ = overview.update([browser([tab(1)], handoffs: [handoff("T1", .user)])], now: now)
        // 새 작업이 생겨도 격자로 가지 않는다
        var layout = overview.update([browser([tab(1), tab(2)], handoffs: [handoff("T1", .user), handoff("T2")])], now: now)
        XCTAssertEqual(layout.mode, .single)
        XCTAssertEqual(layout.focus?.targetId, "T1")
        XCTAssertEqual(layout.allButton, .init(count: 2, state: .needsUser))
        // 같은 작업의 현재 탭이 바뀌어도 그대로
        layout = overview.update([browser([tab(1, current: false), tab(1, "N")], handoffs: [handoff("T1", .user)])], now: now)
        XCTAssertEqual(layout.focus?.targetId, "T1")
        // 사람이 방금 누른 "모두 보기"는 따르고, 그 뒤로도 격자
        XCTAssertEqual(overview.update([browser([tab(1), tab(2)], handoffs: [handoff("T1", .user)])], choice: .all, now: now).mode, .grid)
        XCTAssertEqual(overview.update([browser([tab(1), tab(2)], handoffs: [handoff("T1", .user)])], choice: .all, now: now).mode, .grid)
        // 돌려주면 다시 저절로
        var other = BrowserOverview()
        _ = other.update([browser([tab(1)], handoffs: [handoff("T1")])], now: now)
        XCTAssertEqual(other.update([browser([tab(1), tab(2)], handoffs: [handoff("T1")])], now: now).mode, .single)
        XCTAssertEqual(other.update([browser([tab(1), tab(2)])], now: now).mode, .grid)
        // 화면이 스스로 보이던 사람의 탭(작업이 아님)도 지킨다
        var mine = BrowserOverview()
        let user = AbxStatus.Tab(id: "u", targetId: "U", url: "https://u", title: "U", active: true, openedBy: "user")
        let held = mine.update([browser([tab(1), tab(2), user], handoffs: [handoff("U", .user)])], now: now,
                               showing: Tab(targetId: "U"))
        XCTAssertEqual(held.focus, .init(targetId: "U"))
        XCTAssertEqual(tasks(held), ["s1", "s2"])
    }

    /// "모두 보기"로 두었어도 보일 작업이 없어 한 화면이던 때 사람이 쥐면, 작업이 생겨도 그 화면을 지킨다
    func testShowAllKeepsTheScreenTheUserControls() {
        var overview = BrowserOverview()
        let mine = AbxStatus.Tab(id: "u", targetId: "U", url: "https://u", title: "U", active: true, openedBy: "user")
        XCTAssertEqual(overview.update([browser([mine])], choice: .all, now: now).choice, .all)
        let held = browser([mine, tab(1), tab(2)], handoffs: [handoff("U", .user)])
        var layout = overview.update([held], choice: .all, now: now, showing: Tab(targetId: "U"))
        XCTAssertEqual(layout.mode, .single)
        XCTAssertEqual(layout.focus, .init(targetId: "U"))
        XCTAssertEqual(layout.allButton, .init(count: 2, state: .working))
        layout = overview.update([held], choice: layout.choice, now: now, showing: Tab(targetId: "U"))
        XCTAssertEqual(layout.mode, .single)
        // 단추를 다시 누르면 격자, 그 뒤로도 격자(화면이 전에 보던 탭을 아직 알려도)
        for _ in 0..<2 {
            layout = overview.update([held], choice: .all, now: now, showing: Tab(targetId: "U"))
            XCTAssertEqual(layout.mode, .grid)
            XCTAssertEqual(layout.choice, .all)
        }
    }

    func testTheUserControlledTabStaysWhileFollowingATaskUntilAnotherIsChosen() {
        var overview = BrowserOverview()
        let first = BrowserOverview.Choice.task(Ref(task: "s1"))
        _ = overview.update([browser([tab(1), tab(2)])], choice: first, now: now)
        // 고른 작업의 현재 탭이 N1 로 바뀌고 에이전트가 그 탭을 넘겨도 쥔 탭 T1 그대로
        let moved = browser([tab(1, current: false), tab(1, "N"), tab(2)], handoffs: [handoff("T1", .user), handoff("N1")])
        XCTAssertEqual(overview.update([moved], choice: first, now: now).focus?.targetId, "T1")
        // 다른 작업을 고르면 따른다
        XCTAssertEqual(overview.update([moved], choice: .task(Ref(task: "s2")), now: now).focus?.targetId, "T2")
    }

    func testHandoffOfAMissingTabIsIgnoredWhileRunning() {
        var overview = BrowserOverview()
        let gone = [handoff("GONE"), AbxHandoff(targetId: "GONE2", space: "s2")]
        var layout = overview.update([browser([tab(1)], handoffs: gone)], now: now)
        XCTAssertEqual(layout.cards.map(\.state), [.working])
        // 브라우저가 연 탭을 알면 tabs.json 에 남은 탭이라도 닫힌 것이다
        layout = overview.update([browser([tab(1), tab(2, usedAgo: 90_000)], handoffs: [handoff("T2")], pages: ["T1"])], now: now)
        XCTAssertEqual(tasks(layout), ["s1"])
        XCTAssertEqual(BrowserAutoPolicy.phase(of: browser([tab(1)], control: .idle, handoffs: gone).status), .finished)
        XCTAssertFalse(BrowserAutoPolicy.stillActive([browser([], control: .idle, handoffs: gone)], now: now))
        XCTAssertFalse(BrowserAutoPolicy.stillActive([browser([tab(0, usedAgo: 90_000)], control: .idle, handoffs: [handoff("T0")],
                                                              dones: ["main": AbxDone(at: now)], pages: [])], now: now))
    }

    /// 연 탭 목록(`pages`)을 알면 tabs.json 보다 그것이 먼저다
    func testOpenPagesDecideWhetherATabExists() {
        var overview = BrowserOverview()
        let two = [tab(1), tab(2)]
        XCTAssertEqual(overview.update([browser(two, pages: ["T2"])], now: now).stream, [Tab(targetId: "T2")])
        XCTAssertEqual(overview.update([browser(two, pages: ["T2"])], choice: .tab(Tab(targetId: "T1")), now: now).choice, .automatic)
        let choice = BrowserOverview.Choice.tab(Tab(targetId: "NEW")) // tabs.json 에 아직 없는 새 탭
        XCTAssertEqual(overview.update([browser(two, pages: ["T1", "T2", "NEW"])], choice: choice, now: now).focus, .init(targetId: "NEW"))
    }

    /// 저절로 보이던 한 화면의 탭이 닫혔으면 예전처럼 활성 탭(`focus` 없음)
    func testAutomaticScreenLetsGoOfAClosedTab() {
        var overview = BrowserOverview()
        _ = overview.update([browser([tab(1)])], now: now)
        let mine = AbxStatus.Tab(id: "u", targetId: "U", url: "https://u", title: "U", active: true, openedBy: "user")
        let layout = overview.update([browser([mine], control: .idle, dones: ["s1": AbxDone(at: now, space: "s1")])], now: now)
        XCTAssertEqual(layout.cards.map(\.state), [.finished])
        XCTAssertNil(layout.focus)
        XCTAssertNil(layout.watch(browser: nil))
        XCTAssertEqual(layout.stream, [])
        XCTAssertNil(layout.allButton)
        XCTAssertNil(overview.update([browser([tab(1)], pages: ["U"])], now: now).focus)
    }

    func testFinishedAndResultCardsLast() {
        var overview = BrowserOverview()
        _ = overview.update([browser([tab(1), tab(2), tab(3)])], now: now)
        // s1 은 결과 없이 끝내 탭이 닫혔고, s2 는 결과를 남겼다
        let dones = ["s1": AbxDone(at: now, space: "s1"), "s2": AbxDone(at: now, space: "s2", requested: ["T2"])]
        let after = browser([tab(2), tab(3)], dones: dones)
        var layout = overview.update([after], now: now + 4_999)
        XCTAssertEqual(layout.cards.map(\.state), [.finished, .result, .working])
        XCTAssertEqual(layout.cards[0].name, "작업1")
        XCTAssertEqual(layout.cards[0].title, "제목1")
        XCTAssertEqual(layout.cards[0].targetId, "T1")
        XCTAssertEqual(layout.stream.map(\.targetId), ["T2", "T3"]) // 닫힌 탭은 마지막 그림
        layout = overview.update([after], now: now + 5_000)
        XCTAssertEqual(tasks(layout), ["s2", "s3"])
        XCTAssertEqual(layout.cards[0].statusText, "결과 있음")
        XCTAssertEqual(tasks(overview.update([browser([tab(2), tab(3)], dones: dones)], now: now + 28_000)), ["s2", "s3"])
        layout = overview.update([browser([tab(2), tab(3)], dones: dones)], now: now + 60_000)
        XCTAssertEqual(layout.cards, [])
        // done 뒤에 다시 일하면 작업 중
        let again = browser([tab(2, usedAgo: -3_000)], dones: dones)
        XCTAssertEqual(overview.update([again], now: now + 3_000).cards.map(\.state), [.finished, .working])
        XCTAssertEqual(overview.update([again], now: now + 5_000).cards.map(\.id.task), ["s2"])
    }

    func testSameNamesInDefaultAndExtraBrowserAreSeparate() {
        var overview = BrowserOverview()
        let both = [browser([tab(1)]), browser([tab(1, "X")], id: "b2")]
        var layout = overview.update(both, now: now)
        XCTAssertEqual(layout.mode, .grid)
        XCTAssertEqual(layout.cards.map(\.id), [Ref(task: "s1"), Ref(browser: "b2", task: "s1")])
        XCTAssertEqual(layout.cards.map(\.name), ["작업1", "작업1"])
        XCTAssertEqual(layout.cards.map(\.browserName), [nil, "브라우저 b2"])
        XCTAssertEqual(layout.watch(browser: "b2")?.shown, ["X1"])
        layout = overview.update(both, choice: .task(Ref(browser: "b2", task: "s1")), now: now)
        XCTAssertEqual(layout.focus, .init(browser: "b2", task: "s1", targetId: "X1"))
        XCTAssertEqual(layout.watch(browser: "b2"), AbxWatch(targetId: "X1", pinned: false, space: "s1"))
        XCTAssertEqual(layout.watch(browser: nil), AbxWatch(targetId: "", pinned: false))
        // 추가 브라우저가 없어지면 저절로
        layout = overview.update([browser([tab(1)])], choice: layout.choice, now: now)
        XCTAssertEqual(layout.choice, .automatic)
        XCTAssertEqual(layout.focus?.targetId, "T1")
    }

    func testNoticesAreShownAsText() {
        var overview = BrowserOverview()
        var first = browser([tab(1), tab(2)])
        first.dialogs = ["T1"]
        first.unresponsive = ["T2"]
        XCTAssertEqual(overview.update([first], now: now).cards.map(\.statusText), ["작업 중 · 대화상자 막힘", "작업 중 · 페이지 응답 없음"])
        var layout = overview.update([browser([tab(1)], control: .idle, running: false)], now: now)
        XCTAssertEqual(layout.cards.map(\.statusText), ["꺼짐"])
        XCTAssertEqual(layout.stream, [])
        var resting = browser([tab(1, usedAgo: 90_000)], control: .idle, handoffs: [handoff("T1")], running: false)
        resting.status.resting = .init(at: 0, tabs: 1)
        layout = overview.update([resting], now: now)
        XCTAssertEqual(layout.cards.map(\.statusText), ["내 조작 필요 · 쉬는 중"]) // 사용자가 할 일은 함께 알린다
    }

    func testWholeBrowserHandoffShowsOnTheActiveTask() {
        var overview = BrowserOverview()
        var old = browser([AbxStatus.Tab(id: "t1", targetId: "M", url: "https://m", title: "M", active: true)], control: .user)
        old.status.handoff = "로그인해 주세요"
        let layout = overview.update([old], now: now)
        XCTAssertEqual(layout.cards.map(\.name), ["메인"])
        XCTAssertEqual(layout.cards.map(\.state), [.needsUser])
        XCTAssertEqual(layout.focus?.targetId, "M")
        // 예전 abx 에서 앱이 "제어 가져오기"로 넘긴 것은 사람이 조작 중
        old.status.handoff = AbxHandoff.takeMessage
        XCTAssertEqual(overview.update([old], now: now).cards.map(\.state), [.userControlling])
    }

    /// 전체 넘김은 활성 탭의 작업 한 칸에만, 그 탭으로. 활성 탭이 사람의 것이면 칸이 없다
    func testWholeBrowserHandoffIsOnlyTheActiveTab() {
        var overview = BrowserOverview()
        var active = tab(2, "A", current: false)
        active.active = true
        let tabs = [tab(1), tab(2), active, tab(3)]
        var whole = browser(tabs, control: .user)
        whole.status.handoff = "로그인해 주세요"
        var layout = overview.update([whole], now: now)
        XCTAssertEqual(tasks(layout), ["s2"])
        XCTAssertEqual(layout.cards[0].targetId, "A2") // 그 작업의 현재 탭(T2)이 아니라 활성 탭
        XCTAssertEqual(layout.focus?.targetId, "A2")
        whole.status.tabs = [tab(1), tab(2), AbxStatus.Tab(id: "u", targetId: "U", url: "https://u", title: "U", active: true, openedBy: "user")]
        layout = overview.update([whole], now: now)
        XCTAssertEqual(layout.cards, [])
    }

    /// 전체 넘김인데 활성 탭을 모른다: 넘긴 것이 보이지 않게 두지 않고 첫 작업에, 작업도 없으면 main 칸에
    func testWholeBrowserHandoffWithoutAnActiveTabStillShows() {
        var overview = BrowserOverview()
        var whole = browser([tab(2, usedAgo: 90_000), tab(3, usedAgo: 90_000)], control: .user)
        whole.status.handoff = "로그인해 주세요"
        var layout = overview.update([whole], now: now)
        XCTAssertEqual(tasks(layout), ["s2"])
        XCTAssertEqual(layout.cards.map(\.state), [.needsUser])
        XCTAssertEqual(layout.cards[0].targetId, "T2")
        whole.status.tabs = []
        overview = BrowserOverview()
        layout = overview.update([whole], now: now)
        XCTAssertEqual(layout.cards.map(\.name), ["메인"])
        XCTAssertEqual(layout.cards.map(\.state), [.needsUser])
    }

    /// done 을 적으면서 갱신한 usedAt 은 2초까지 다시 쓴 것으로 치지 않는다
    func testDoneCoversUseWithinTwoSeconds() {
        let dones = ["s1": AbxDone(at: now, space: "s1")]
        for (after, state) in [(2_000, BrowserOverview.CardState.finished), (2_001, .working)] {
            var overview = BrowserOverview()
            let used = browser([tab(1, usedAgo: -Int64(after))], dones: dones)
            XCTAssertEqual(overview.update([used], now: now + 3_000).cards.map(\.state), [state], "\(after)")
            XCTAssertEqual(BrowserAutoPolicy.stillActive([used], now: now + 3_000), state == .working, "\(after)")
        }
    }

    // MARK: 자동 열기·닫기(여러 작업·브라우저)

    private let context = BrowserAutoPolicy.Context(setting: true, floatPresentation: true, panelOpen: true)

    private func autoOpened() -> BrowserAutoState {
        var state = BrowserAutoState(launchedAt: 0)
        var closed = context
        closed.panelOpen = false
        XCTAssertEqual(state.observe(.working, now: now - 10_000, context: closed), .open)
        return state
    }

    func testOneTasksDoneDoesNotCloseTheWindow() {
        var state = autoOpened()
        let done1 = ["s1": AbxDone(at: now, space: "s1")]
        // 다른 작업 공간이 남았다
        var decision = state.done(browsers: [browser([tab(2)], dones: done1)], now: now, context: context)
        XCTAssertEqual(decision.panel, .keep)
        XCTAssertTrue(decision.handled)
        XCTAssertFalse(state.done(browsers: [browser([tab(2)], dones: done1)], now: now, context: context).handled)
        // 기본 브라우저는 끝났지만 추가 브라우저가 일하는 중
        let done2 = ["s1": AbxDone(at: now, space: "s1"), "s2": AbxDone(at: now + 1, space: "s2")]
        decision = state.done(browsers: [browser([], dones: done2), browser([tab(1, "X")], id: "b2")], now: now + 2, context: context)
        XCTAssertEqual(decision.panel, .keep)
        // 모두 끝나면 닫는다(at 이 더 이른 것이 늦게 읽혀도 처리한다)
        decision = state.done(browsers: [browser([], control: .idle, dones: done2),
                                         browser([], id: "b2", control: .idle, dones: ["s1": AbxDone(at: now - 1, space: "s1")])],
                              now: now + 3, context: context)
        XCTAssertTrue(decision.handled)
        XCTAssertEqual(closes(&state, [browser([], control: .idle, dones: done2),
                                       browser([], id: "b2", control: .idle, dones: ["s1": AbxDone(at: now - 1, space: "s1")])]), true)
    }

    /// 5초 뒤에 화면을 닫나
    private func closes(_ state: inout BrowserAutoState, _ browsers: [BrowserOverview.Browser]) -> Bool {
        let screen = BrowserAutoPolicy.EndContext(open: true, pinned: false, sessionResting: false)
        _ = state.ending(browsers, now: now + 100_000, context: screen)
        return state.ending(browsers, now: now + 105_000, context: screen).close
    }

    /// s1 이 결과 없이 끝났을 때 창을 어떻게 하나(자동으로 열린 창, 작업은 now - 10초에 시작)
    private func closes(after s1: AbxDone, _ others: [BrowserOverview.Browser], main: [AbxStatus.Tab] = []) -> Bool {
        var state = autoOpened()
        let all = [browser(main, control: .idle, dones: ["s1": s1])] + others
        XCTAssertTrue(state.done(browsers: all, now: now + 100_000, context: context).handled)
        return closes(&state, all)
    }

    func testMainWithoutDoneKeepsTheWindowHoweverLongItRests() {
        let s1 = AbxDone(at: now + 99_000, space: "s1")
        XCTAssertTrue(closes(after: s1, []))
        // 이번 실행 중에 쓴 다른 브라우저의 main: 마지막 사용이 90초 전이고 잠금이 풀렸어도 남은 작업
        XCTAssertFalse(closes(after: s1, [browser([tab(0, usedAgo: -10_000)], id: "b2", control: .idle)]))
        XCTAssertFalse(closes(after: s1, [], main: [tab(0, usedAgo: -10_000)]))
        // 작업 공간은 언제 썼든 done 이 없으면 남은 작업
        XCTAssertFalse(closes(after: s1, [browser([tab(2, usedAgo: 60_000)], id: "b2", control: .idle)]))
        // done 을 남겼으면 끝난 것. 남기지 않은 main 은 이번 실행 전에 쓰다 만 것이라도 남은 작업이다(오래된 것은 턴이 끝난 뒤 정리한다)
        XCTAssertTrue(closes(after: s1, [browser([tab(0, usedAgo: -10_000)], id: "b2", control: .idle, dones: ["main": AbxDone(at: now + 10_000)])]))
        XCTAssertFalse(closes(after: s1, [browser([tab(0, usedAgo: 60_000)], id: "b2", control: .idle)]))
    }

    func testAHandedOverTabKeepsTheWindow() {
        let s1 = AbxDone(at: now + 99_000, space: "s1")
        for by in [AbxHandoff.By.agent, .user] {
            let other = browser([tab(0, usedAgo: 60_000)], id: "b2", control: .idle, handoffs: [handoff("T0", by)])
            XCTAssertFalse(closes(after: s1, [other]))
        }
    }

    func testRemainingWorkOfAnyBrowsersLatestDoneKeepsTheWindow() {
        XCTAssertFalse(closes(after: AbxDone(at: now + 99_000, space: "s1", remainingAgentTabs: 1), []))
        // 다른 브라우저의 이미 처리한 done 도 본다
        var state = autoOpened()
        func other(_ dones: [String: AbxDone]) -> BrowserOverview.Browser { browser([], id: "b2", control: .idle, dones: dones) }
        let left = ["s1": AbxDone(at: now, space: "s1", remainingAgentTabs: 1)]
        XCTAssertTrue(state.done(browsers: [browser([], control: .idle), other(left)], now: now, context: context).handled)
        let main = browser([], control: .idle, dones: ["main": AbxDone(at: now + 10)])
        let decision = state.done(browsers: [main, other(left)], now: now + 10, context: context)
        XCTAssertTrue(decision.handled)
        XCTAssertEqual(decision.panel, .keep)
        XCTAssertFalse(closes(&state, [main, other(left)]))
        // 그 브라우저의 가장 늦은 done 이 남은 것이 없다고 하면 닫는다
        let all = left.merging(["s2": AbxDone(at: now + 20, space: "s2")]) { $1 }
        XCTAssertTrue(state.done(browsers: [main, other(all)], now: now + 20, context: context).handled)
        XCTAssertTrue(closes(&state, [main, other(all)]))
    }

    func testTheResultTabNamesItsBrowser() {
        var state = autoOpened()
        let other = browser([tab(1, "X")], id: "b2", control: .idle, dones: ["s1": AbxDone(at: now, space: "s1", requested: ["X1"])])
        let decision = state.done(browsers: [browser([], control: .idle), other], now: now, context: context)
        XCTAssertEqual(decision.show, Tab(browser: "b2", targetId: "X1"))
        XCTAssertNil(decision.showTab) // 기본 브라우저만 보는 화면에는 없는 탭
    }

    func testAResultInTheSameBatchKeepsTheWindow() {
        var state = autoOpened()
        let dones = ["s1": AbxDone(at: now, space: "s1", requested: ["T1"]), "s2": AbxDone(at: now + 1, space: "s2")]
        let decision = state.done(browsers: [browser([tab(1)], control: .idle, dones: dones)], now: now + 2, context: context)
        XCTAssertEqual(decision.panel, .keep)
        XCTAssertEqual(decision.show, Tab(targetId: "T1"))
        XCTAssertTrue(decision.badge)
        XCTAssertFalse(state.autoOpened)
    }

    func testPhaseAcrossBrowsers() {
        let working = browser([tab(1)])
        let waiting = browser([tab(1)], control: .idle, handoffs: [handoff("T1")])
        let mine = browser([tab(1)], control: .idle, handoffs: [handoff("T1", .user)])
        XCTAssertEqual(BrowserAutoPolicy.phase(of: waiting.status), .other)
        XCTAssertEqual(BrowserAutoPolicy.phase(of: mine.status), .other) // 사람이 쥔 동안 작업은 이어지는 중
        XCTAssertEqual(BrowserAutoPolicy.phase(ofAll: [mine, working]), .working)
        XCTAssertEqual(BrowserAutoPolicy.phase(ofAll: [mine, waiting]), .other)
        XCTAssertEqual(BrowserAutoPolicy.phase(ofAll: []), .finished)
        XCTAssertFalse(BrowserViewOptions.shouldRest(mine.status, lastUsed: .distantPast, now: Date(), limit: 1, shown: false))
    }
}
