import XCTest
@testable import BrowserCore

final class BrowserPagesTests: XCTestCase {
    private let now: Int64 = 1_000_000

    private func page(_ id: String) -> BrowserTabs.Page { .init(targetId: id, url: "https://\(id)", title: id) }

    private func status(_ ids: [String], url: String = "ws://1", handoffs: [String] = []) -> AbxStatus {
        let tabs = ids.enumerated().map { i, id in
            AbxStatus.Tab(id: "t\(i)", targetId: id, url: "https://\(id)", title: id, active: false, openedBy: "agent",
                          space: .init(id: i + 1, name: "작업\(i + 1)"), current: true, usedAt: Double(id == "GONE" ? now - 90_000 : now - 1_000))
        }
        var status = AbxStatus(session: "ad", running: true, headless: true, cdpUrl: url, control: .agent, handoff: nil, tabs: tabs)
        status.handoffs = handoffs.map { AbxHandoff(targetId: $0) }
        return status
    }

    private func connected(_ ids: [String], to url: String = "ws://1") -> BrowserPages {
        var pages = BrowserPages()
        pages.connected(to: url)
        for id in ids { XCTAssertEqual(pages.update(page(id)), .added) }
        pages.listed()
        return pages
    }

    /// 넘긴 탭이 닫혔는데 넘김 파일과 탭 목록이 남아 있어도, 연결을 끊었다고 칸이 되살아나지 않는다
    func testAClosedHandedOverTabDoesNotComeBackAfterDisconnecting() {
        var overview = BrowserOverview()
        let left = status(["A", "GONE"], handoffs: ["GONE"])
        var pages = connected(["A"])
        for _ in 0..<3 {
            let layout = overview.update([.init(status: left, pages: pages.open(left))], now: now)
            XCTAssertEqual(layout.mode, .single)
            XCTAssertEqual(layout.cards.map(\.id.task), ["s1"])
            pages.disconnected(tabs: left.tabs)
            XCTAssertEqual(overview.update([.init(status: left, pages: pages.open(left))], now: now), layout)
            pages.connected(to: "ws://1") // 다시 붙는 동안에도
            XCTAssertEqual(overview.update([.init(status: left, pages: pages.open(left))], now: now), layout)
            _ = pages.update(page("A"))
            pages.listed()
        }
    }

    func testTabsOpenedOrClosedWhileDisconnected() {
        var pages = connected(["A", "B", "USER"])
        pages.disconnected(tabs: status(["A", "B", "GONE"]).tabs)
        // C 를 새로 열고 B 를 닫았다. 사람이 연 탭은 abx 의 목록에 없어도 남는다
        XCTAssertEqual(pages.open(status(["A", "GONE", "C"])), ["A", "C", "USER"])
        XCTAssertEqual(pages.list(status(["A", "GONE", "C"])).map(\.targetId), ["A", "C", "USER"])
    }

    func testAnotherBrowserIsNotRemembered() {
        var pages = connected(["A"])
        pages.disconnected(tabs: status(["A", "GONE"]).tabs)
        XCTAssertNil(pages.open(status(["A", "GONE"], url: "ws://2")))
        XCTAssertEqual(pages.list(status(["A", "GONE"], url: "ws://2")).map(\.targetId), ["A", "GONE"])
        pages.connected(to: "ws://2")
        XCTAssertNil(pages.open(status(["A", "GONE"], url: "ws://2")))
        XCTAssertNil(BrowserPages().open(status(["A"])))
    }

    /// 목록을 다 받기 전에 끊겼으면 그 전에 안 것을 지킨다
    func testDisconnectingBeforeTheListKeepsTheOldMemory() {
        var pages = connected(["A"])
        pages.disconnected(tabs: status(["A", "GONE"]).tabs)
        pages.connected(to: "ws://1")
        pages.disconnected(tabs: status(["A", "GONE"]).tabs)
        XCTAssertEqual(pages.open(status(["A", "GONE"])), ["A"])
    }

    func testChanges() {
        var pages = connected(["A"])
        XCTAssertNil(pages.update(page("A")))
        XCTAssertEqual(pages.update(.init(targetId: "A", url: "https://b", title: "b")), .changed)
        XCTAssertTrue(pages.close("A"))
        XCTAssertFalse(pages.close("A"))
        XCTAssertEqual(pages.open(status(["A"])), [])
    }
}
