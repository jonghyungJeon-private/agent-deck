import XCTest
@testable import BrowserCore

/// 고른 쪽(사람·앱)을 구별해, 다른 작업의 결과나 닫힌 팝업 때문에 사람이 보던 화면이 바뀌지 않게
final class BrowserPickTests: XCTestCase {
    private typealias Ref = BrowserOverview.TaskRef
    private typealias Tab = BrowserOverview.TabRef
    private let now: Int64 = 1_000_000

    private func tab(_ n: Int, _ prefix: String = "T") -> AbxStatus.Tab {
        AbxStatus.Tab(id: "t\(n)", targetId: "\(prefix)\(n)", url: "https://\(n)", title: "제목\(n)", active: false, openedBy: "agent",
                      space: .init(id: n, name: "작업\(n)"), current: true, usedAt: Double(now - 1_000))
    }

    private func browser(_ tabs: [AbxStatus.Tab], id: String? = nil, held: [String] = [], pages: Set<String>? = nil,
                         dones: [String: AbxDone] = [:]) -> BrowserOverview.Browser {
        var status = AbxStatus(session: "ad", running: true, headless: true, cdpUrl: nil, control: .agent, handoff: nil, tabs: tabs)
        status.handoffs = held.map { AbxHandoff(targetId: $0, by: .user) }
        return .init(id: id, status: status, dones: dones, pages: pages)
    }

    /// 화면이 하는 순서 그대로: 닫힌 팝업 → 규칙 → 결과
    private struct Screen {
        var overview = BrowserOverview()
        var pick = BrowserPick()
        var popups = BrowserPopups()
        var shown: Tab?

        mutating func update(_ browsers: [BrowserOverview.Browser], now: Int64) -> BrowserOverview.Layout {
            func own(_ tab: Tab) -> BrowserOverview.Browser? { browsers.first { $0.id == tab.browser } }
            let back = popups.settle(pick: &pick, isOpen: { own($0)?.hasTab($0.targetId) == true },
                                     isHeld: { own($0)?.status.control(of: $0.targetId) == .user })
            let showing = popups.current ?? back ?? shown
            var layout = overview.update(browsers, choice: pick.choice, now: now, showing: showing)
            pick.reflect(layout.choice)
            if pick.settle(holding: BrowserPick.holding(browsers, showing: showing), layout: layout) {
                layout = overview.update(browsers, choice: pick.choice, now: now, showing: showing)
                pick.reflect(layout.choice)
            }
            shown = popups.current ?? layout.focus.flatMap { f in f.targetId.map { Tab(browser: f.browser, targetId: $0) } }
            return layout
        }
    }

    private var result: [String: AbxDone] { ["s2": AbxDone(at: now, space: "s2", requested: ["R2"])] }

    // MARK: 다른 작업의 결과

    func testAResultDoesNotReplaceWhatTheUserPicked() {
        for choice in [BrowserOverview.Choice.tab(Tab(targetId: "T1")), .task(Ref(task: "s1"))] {
            var screen = Screen()
            screen.pick.choose(choice)
            _ = screen.update([browser([tab(1), tab(2, "R")])], now: now)
            screen.pick.offer(Tab(targetId: "R2"))
            let layout = screen.update([browser([tab(1), tab(2, "R")], dones: result)], now: now)
            XCTAssertEqual(layout.focus?.targetId, "T1")
            XCTAssertEqual(screen.pick.choice, choice)
            XCTAssertEqual(screen.pick.by, .user)
            // 결과는 "모두 보기" 단추가 알린다
            XCTAssertEqual(layout.allButton, .init(count: 2, state: .result))
        }
    }

    func testAResultDoesNotReplaceATabTheUserHolds() {
        var screen = Screen()
        _ = screen.update([browser([tab(1)], held: ["T1"])], now: now)
        screen.pick.offer(Tab(targetId: "R2"))
        let all = [browser([tab(1), tab(2, "R")], held: ["T1"], dones: result)]
        XCTAssertEqual(screen.update(all, now: now).focus?.targetId, "T1")
        // 나중에 돌려줘도 지난 결과로 갑자기 옮기지 않는다
        XCTAssertNotEqual(screen.update([browser([tab(1), tab(2, "R")], dones: result)], now: now).choice, .tab(Tab(targetId: "R2")))
    }

    func testAllTasksPickedByTheUserStaysAGrid() {
        var screen = Screen()
        screen.pick.choose(.all)
        _ = screen.update([browser([tab(1), tab(2, "R")])], now: now)
        screen.pick.offer(Tab(targetId: "R2"))
        XCTAssertEqual(screen.update([browser([tab(1), tab(2, "R")], dones: result)], now: now).mode, .grid)
    }

    /// 고른 작업이 스스로 남긴 결과는 그 작업의 화면으로 보인다
    func testAPickedTaskShowsItsOwnResult() {
        var screen = Screen()
        screen.pick.choose(.task(Ref(task: "s2")))
        _ = screen.update([browser([tab(1), tab(2)])], now: now)
        screen.pick.offer(Tab(targetId: "R2"))
        var kept = tab(2, "R")
        kept.current = false
        let layout = screen.update([browser([tab(1), kept], dones: result)], now: now)
        XCTAssertEqual(layout.focus?.targetId, "R2")
        XCTAssertEqual(screen.pick.by, .user)
    }

    func testAResultIsShownWhenNothingWasPicked() {
        var screen = Screen()
        screen.pick.offer(Tab(targetId: "R2"))
        let layout = screen.update([browser([tab(2, "R")], dones: result)], now: now)
        XCTAssertEqual(layout.focus?.targetId, "R2")
        XCTAssertEqual(screen.pick.by, .app)
        XCTAssertTrue(screen.pick.pinned)
        XCTAssertFalse(screen.pick.pinnedByUser)
        // 앱이 보인 결과는 다음 결과·새 작업에 자리를 내준다
        screen.pick.offer(Tab(targetId: "T1"))
        XCTAssertEqual(screen.update([browser([tab(1), tab(2, "R")])], now: now).focus?.targetId, "T1")
        screen.pick.runStarted(holding: false)
        XCTAssertEqual(screen.pick.choice, .automatic)
    }

    /// 저절로 뜬 모두 보기는 다른 작업이 일하는 동안 결과 하나로 바뀌지 않는다. 모두 끝났으면 결과를 크게 보인다
    func testAResultDoesNotReplaceAllTasksWhileOneWorks() {
        var screen = Screen()
        let both = [browser([tab(1), tab(2)])]
        XCTAssertEqual(screen.update(both, now: now).mode, .grid)
        screen.pick.offer(Tab(targetId: "R2"))
        let layout = screen.update([browser([tab(1), tab(2, "R")], dones: result)], now: now)
        XCTAssertEqual(layout.mode, .grid)
        XCTAssertTrue(layout.cards.contains { $0.state == .result })
        XCTAssertEqual(screen.pick.choice, .automatic)
        // 한참 더 일해 결과 칸이 사라져도 일하는 작업을 밀어내지 않고, 그 작업까지 멈추면 결과를 보인다
        func later(_ seconds: Int64, usedAt: Int64) -> BrowserOverview.Layout {
            var busy = tab(1)
            busy.usedAt = Double(now + usedAt * 1000)
            return screen.update([browser([busy, tab(2, "R")], dones: result)], now: now + seconds * 1000)
        }
        XCTAssertEqual(later(90, usedAt: 89).focus?.targetId, "T1")
        XCTAssertEqual(later(300, usedAt: 89).focus?.targetId, "R2")
    }

    /// 고른 작업이 사라졌으면 고른 것이 없다. 같은 때 온 결과를 보인다
    func testAPickThatIsGoneDoesNotBlockAResult() {
        var screen = Screen()
        screen.pick.choose(.tab(Tab(targetId: "T1")))
        _ = screen.update([browser([tab(1), tab(2, "R")])], now: now)
        screen.pick.offer(Tab(targetId: "R2"))
        XCTAssertEqual(screen.update([browser([tab(2, "R")], dones: result)], now: now).focus?.targetId, "R2")
    }

    func testTouchedResultIsKeptButNotPinned() {
        var pick = BrowserPick()
        pick.touch()
        XCTAssertEqual(pick.by, .app) // 저절로 정한 화면을 누른 것은 고른 것이 아니다
        pick.offer(Tab(targetId: "R1"))
        XCTAssertTrue(pick.settle(holding: false))
        pick.touch()
        pick.runStarted(holding: false)
        pick.offer(Tab(targetId: "R2"))
        XCTAssertFalse(pick.settle(holding: false))
        XCTAssertEqual(pick.choice, .tab(Tab(targetId: "R1")))
        XCTAssertFalse(pick.pinnedByUser)
    }

    func testRunStartedKeepsWhatTheUserPickedOrHolds() {
        var pick = BrowserPick()
        pick.choose(.tab(Tab(targetId: "T1")))
        pick.runStarted(holding: false)
        XCTAssertTrue(pick.pinnedByUser)
        pick = BrowserPick()
        pick.offer(Tab(targetId: "R1"))
        _ = pick.settle(holding: false)
        pick.runStarted(holding: true)
        XCTAssertTrue(pick.pinned)
    }

    func testHoldingAnywhere() {
        let mine = Tab(targetId: "T1")
        XCTAssertFalse(BrowserPick.holding([browser([tab(1)])], showing: mine))
        XCTAssertTrue(BrowserPick.holding([browser([tab(1)], held: ["T1"])], showing: nil))
        XCTAssertFalse(BrowserPick.holding([browser([tab(1)], held: ["GONE"])], showing: mine)) // 닫힌 탭이 남긴 파일
        // 에이전트가 넘긴 탭은 보는 중일 때만 쥔 것이다
        var asked = browser([tab(1)])
        asked.status.handoffs = [AbxHandoff(targetId: "T1")]
        XCTAssertTrue(BrowserPick.holding([asked], showing: mine))
        XCTAssertFalse(BrowserPick.holding([asked], showing: Tab(browser: "b2", targetId: "T1")))
        asked.status.handoffs = []
        asked.status.handoff = AbxHandoff.takeMessage
        XCTAssertTrue(BrowserPick.holding([asked], showing: nil))
    }

    // MARK: 쥔 탭에서 열린 팝업

    /// 로그인 창이 스스로 닫히면 그 창을 연 탭과 고정이 그대로 돌아온다(격자로 바뀌지 않는다)
    func testClosingAPopupReturnsToItsOpener() {
        for pinned in [true, false] {
            var screen = Screen()
            if pinned { screen.pick.choose(.tab(Tab(targetId: "T1"))) }
            let two = [tab(1), tab(2)]
            // 고정하지 않았으면 쥔 탭 하나만 보이다가 다른 작업이 생긴다
            _ = screen.update([browser([tab(1)], held: ["T1"])], now: now)
            let before = screen.pick
            screen.popups.opened(Tab(targetId: "P"), by: Tab(targetId: "T1"), pick: &screen.pick)
            _ = screen.update([browser(two, held: ["T1", "P"], pages: ["T1", "T2", "P"])], now: now)
            XCTAssertEqual(screen.shown?.targetId, "P")
            XCTAssertEqual(screen.pick.pinnedByUser, pinned)
            let layout = screen.update([browser(two, held: ["T1", "P"], pages: ["T1", "T2"])], now: now)
            XCTAssertEqual(layout.mode, .single)
            XCTAssertEqual(layout.focus?.targetId, "T1")
            XCTAssertEqual(screen.shown?.targetId, "T1")
            XCTAssertEqual(screen.pick, before)
        }
    }

    func testNestedPopupsUnwind() {
        var pick = BrowserPick(), popups = BrowserPopups()
        let a = Tab(targetId: "A"), b = Tab(targetId: "B"), c = Tab(targetId: "C")
        pick.choose(.tab(a))
        popups.opened(b, by: a, pick: &pick)
        popups.opened(c, by: b, pick: &pick)
        var outer = popups, outerPick = pick
        XCTAssertEqual(popups.settle(pick: &pick, isOpen: { $0 != c }, isHeld: { _ in true }), b)
        XCTAssertEqual(popups.current, b)
        XCTAssertEqual(pick.choice, .tab(b))
        XCTAssertEqual(popups.settle(pick: &pick, isOpen: { $0 == a }, isHeld: { _ in true }), a)
        XCTAssertEqual(pick.choice, .tab(a))
        // 가운데 것이 먼저 닫히면 안쪽 것을 계속 보이다가 맨 바깥으로 돌아간다. 둘이 함께 닫혀도 맨 바깥으로
        _ = outer.settle(pick: &outerPick, isOpen: { $0 != b }, isHeld: { _ in true })
        XCTAssertEqual(outer.current, c)
        XCTAssertEqual(outer.settle(pick: &outerPick, isOpen: { $0 == a }, isHeld: { _ in true }), a)
        XCTAssertEqual(outerPick.choice, .tab(a))
        popups.opened(b, by: a, pick: &pick)
        popups.opened(c, by: b, pick: &pick)
        XCTAssertEqual(popups.settle(pick: &pick, isOpen: { $0 == a }, isHeld: { _ in true }), a)
        XCTAssertNil(popups.current)
        XCTAssertEqual(pick.choice, .tab(a))
    }

    /// 돌려준 새 탭은 더 붙들지 않는다. 다시 넘겨받아도 화면을 뺏지 않고, 닫히면 고정만 되돌린다
    func testAGivenBackPopupIsNotFollowed() {
        var pick = BrowserPick(), popups = BrowserPopups()
        let a = Tab(targetId: "A"), b = Tab(targetId: "B")
        pick.choose(.tab(a))
        popups.opened(b, by: a, pick: &pick)
        XCTAssertNil(popups.settle(pick: &pick, isOpen: { _ in true }, isHeld: { _ in false }))
        XCTAssertNil(popups.current)
        XCTAssertNil(popups.settle(pick: &pick, isOpen: { _ in true }, isHeld: { _ in true }))
        XCTAssertNil(popups.current)
        XCTAssertNil(popups.settle(pick: &pick, isOpen: { $0 == a }, isHeld: { _ in true }))
        XCTAssertEqual(pick.choice, .tab(a))
    }
}
