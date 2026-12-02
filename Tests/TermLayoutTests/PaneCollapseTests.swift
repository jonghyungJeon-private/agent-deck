import Foundation
import TermLayout
import XCTest

final class PaneCollapseTests: XCTestCase {
    // A | (B 위 C 아래)
    let tree = SplitNode.split(axis: .horizontal, ratio: 0.4, first: .pane("A"),
                               second: .split(axis: .vertical, ratio: 0.3, first: .pane("B"), second: .pane("C")))

    func testCollapseLeavesTreeAndExpandRestoresPlace() {
        var tab = TabState(root: tree, focused: "A")
        XCTAssertTrue(tab.collapse("B"))
        XCTAssertEqual(tab.collapsed, ["B"])
        XCTAssertEqual(tab.root, tree) // 나무는 그대로(비율도)
        XCTAssertEqual(tab.layoutRoot.panes, ["A", "C"])
        XCTAssertEqual(tab.visibleRoot.panes, ["A", "C"])
        XCTAssertTrue(tab.expand("B"))
        XCTAssertEqual(tab.visibleRoot, tree)
        XCTAssertFalse(tab.expand("B"))
    }

    func testCollapseFocusedMovesFocusAndKeepsOneVisible() {
        var tab = TabState(root: tree, focused: "C")
        XCTAssertTrue(tab.collapse("C"))
        XCTAssertEqual(tab.focused, "B") // 앞쪽 펴진 화면
        XCTAssertTrue(tab.collapse("A"))
        XCTAssertEqual(tab.layoutRoot, .pane("B"))
        XCTAssertFalse(tab.canCollapse("B")) // 마지막 펴진 화면은 접지 않는다
        XCTAssertFalse(tab.collapse("B"))
        XCTAssertFalse(tab.collapse("X"))
        XCTAssertFalse(tab.collapse("A")) // 이미 접힘
    }

    func testCollapseUnzoomsWhenOnePaneLeft() {
        var tab = TabState(root: .split(axis: .horizontal, ratio: 0.5, first: .pane("A"), second: .pane("B")), focused: "A", zoomed: true)
        XCTAssertTrue(tab.collapse("B"))
        XCTAssertFalse(tab.zoomed)
        // 크게 보기는 펴진 화면 기준
        var three = TabState(root: tree, focused: "A", zoomed: true)
        three.collapse("B")
        XCTAssertTrue(three.zoomed)
        XCTAssertEqual(three.visibleRoot, .pane("A"))
    }

    func testCollapseAllSkipsFocused() {
        var tab = TabState(root: tree, focused: "B")
        XCTAssertEqual(tab.collapse(all: ["A", "B", "C"]), ["A", "C"])
        XCTAssertEqual(tab.layoutRoot, .pane("B"))
    }

    func testTidyExpandsFocusedAndDropsUnknown() {
        var tab = TabState(root: tree, focused: "A", collapsed: ["B", "X", "B", "C"])
        tab.focused = "C" // 목록에서 접힌 화면을 고름
        tab.tidyCollapsed()
        XCTAssertEqual(tab.collapsed, ["B"])
        // 모두 접힌 망가진 값이면 모두 펼친다(포커스가 나무에 없는 경우)
        var broken = TabState(root: .split(axis: .horizontal, ratio: 0.5, first: .pane("A"), second: .pane("B")), focused: "Z",
                              collapsed: ["A", "B"])
        broken.tidyCollapsed()
        XCTAssertEqual(broken.collapsed, [])
    }

    func testCodableKeepsOldFilesAndSkipsEmpty() throws {
        let old = #"{"tabs":[{"id":"t","root":{"pane":{"_0":"A"}},"focused":"A","zoomed":false}],"selected":"t"}"#
        let workspace = try JSONDecoder().decode(Workspace.self, from: Data(old.utf8))
        XCTAssertEqual(workspace.tabs[0].collapsed, [])
        let plain = String(decoding: try JSONEncoder().encode(TabState(id: "t", root: tree, focused: "A")), as: UTF8.self)
        XCTAssertFalse(plain.contains("collapsed"))
        let tab = TabState(id: "t", root: tree, focused: "A", collapsed: ["C"])
        let back = try JSONDecoder().decode(TabState.self, from: try JSONEncoder().encode(tab))
        XCTAssertEqual(back, tab)
        // 파일에 포커스 화면이 접힌 것으로 남아 있으면(망가진 값) 읽을 때 펼친다
        let saved = Workspace(tabs: [TabState(id: "t", root: tree, focused: "A", collapsed: ["A", "B"])], selected: "t")
        let read = try JSONDecoder().decode(Workspace.self, from: try JSONEncoder().encode(saved))
        XCTAssertEqual(read.tabs[0].collapsed, ["B"])
    }

    func testRemovePaneKeepsFocusOnVisiblePane() {
        var workspace = Workspace(tabs: [TabState(id: "t", root: tree, focused: "C", collapsed: ["B"])], selected: "t")
        workspace.remove(pane: "C")
        XCTAssertEqual(workspace.tabs[0].focused, "A") // 접힌 B 가 아니라 펴진 A 로
        XCTAssertEqual(workspace.tabs[0].collapsed, ["B"])
        workspace.remove(pane: "B")
        XCTAssertEqual(workspace.tabs[0].collapsed, [])
        XCTAssertEqual(workspace.tabs[0].root, .pane("A"))
    }

    func testNumberShortcutSkipsCollapsed() {
        var workspace = Workspace(tabs: [TabState(id: "t", root: tree, focused: "A", collapsed: ["B"])], selected: "t")
        XCTAssertTrue(workspace.numberShortcut(1))
        XCTAssertEqual(workspace.tabs[0].focused, "C")
        XCTAssertTrue(workspace.numberShortcut(1))
        XCTAssertEqual(workspace.tabs[0].focused, "A")
    }

    func testMergingTabKeepsCollapsed() {
        let other = TabState(id: "o", root: .split(axis: .horizontal, ratio: 0.5, first: .pane("D"), second: .pane("E")),
                             focused: "D", collapsed: ["E"])
        var workspace = Workspace(tabs: [TabState(id: "t", root: tree, focused: "A", collapsed: ["B"]), other], selected: "t")
        XCTAssertTrue(workspace.move(tab: "o", to: .split(target: "A", toward: .right)))
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(Set(workspace.tabs[0].collapsed), ["B", "E"])
    }

    // MARK: - 자동 접기·알아서 펼치기

    private func workspace(collapsed: [String] = [], focused: String = "A") -> Workspace {
        Workspace(tabs: [TabState(id: "t", root: tree, focused: focused, collapsed: collapsed)], selected: "t")
    }

    func testExpandsCollapsedPaneWhenItStartsWorking() {
        var policy = PaneCollapsePolicy()
        var w = workspace(collapsed: ["B"])
        // 처음 목록: 기억만(켤 때 이미 일하던 접힌 화면은 그대로)
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .active]))
        XCTAssertEqual(w.tabs[0].collapsed, ["B"])
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle]))
        XCTAssertTrue(policy.apply(to: &w, activity: ["B": .active]))
        XCTAssertEqual(w.tabs[0].collapsed, [])
        XCTAssertEqual(w.tabs[0].focused, "A") // 포커스는 옮기지 않는다
    }

    func testDoesNotExpandWithoutChange() {
        var policy = PaneCollapsePolicy()
        var w = workspace()
        policy.apply(to: &w, activity: ["B": .active])
        w.tabs[0].collapse("B") // 일하는 화면을 사람이 접음
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .active]))
        XCTAssertEqual(w.tabs[0].collapsed, ["B"])
        // 완료는 펼치지 않는다, 입력 대기는 펼친다
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .other]))
        XCTAssertTrue(policy.apply(to: &w, activity: ["B": .active]))
    }

    func testAutoCollapseAfterGraceButNotFocused() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 10)
        var w = workspace(focused: "A")
        let start = Date()
        let idle: [String: CollapseActivity] = ["A": .idle, "B": .idle, "C": .active]
        XCTAssertFalse(policy.apply(to: &w, activity: idle, now: start))
        XCTAssertFalse(policy.apply(to: &w, activity: idle, now: start.addingTimeInterval(5)))
        XCTAssertTrue(policy.apply(to: &w, activity: idle, now: start.addingTimeInterval(10)))
        XCTAssertEqual(w.tabs[0].collapsed, ["B"]) // 보고 있는 A·일하는 C 는 그대로
        // 꺼져 있으면 접지 않는다
        var off = PaneCollapsePolicy(autoCollapse: false, grace: 0)
        var w2 = workspace()
        off.apply(to: &w2, activity: idle, now: start)
        XCTAssertFalse(off.apply(to: &w2, activity: idle, now: start.addingTimeInterval(60)))
        XCTAssertEqual(w2.tabs[0].collapsed, [])
    }

    func testGraceRestartsWhenStatusOrFocusChanges() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 10)
        var w = workspace(focused: "B")
        let start = Date()
        policy.apply(to: &w, activity: ["B": .idle], now: start)
        // B 를 보다가 A 로 옮김: 그때부터 10초
        w.tabs[0].focused = "A"
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(20)))
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(29)))
        XCTAssertTrue(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(30)))
    }

    func testFocusVisitBetweenPollsRestartsGrace() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 10)
        var w = workspace(focused: "A")
        let start = Date()
        policy.apply(to: &w, activity: ["B": .idle], now: start)
        // 목록을 받는 사이에 B 를 잠깐 보고 A 로 돌아옴(apply 는 둘 다 A 포커스로만 본다)
        policy.focusChanged(["A", "B"])
        policy.focusChanged(["A", "B"])
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(9)))
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(18)))
        XCTAssertTrue(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(19)))
    }

    func testUserExpandedStaysUntilStatusChanges() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 0)
        var w = workspace(collapsed: ["B"])
        let start = Date()
        policy.apply(to: &w, activity: ["B": .idle], now: start)
        w.tabs[0].expand("B")
        policy.expandedByUser(["B"])
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(60)))
        XCTAssertEqual(w.tabs[0].collapsed, [])
        // 다시 일하고 쉬면 접는다
        policy.apply(to: &w, activity: ["B": .active], now: start.addingTimeInterval(61))
        policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(62))
        XCTAssertTrue(policy.apply(to: &w, activity: ["B": .idle], now: start.addingTimeInterval(63)))
        XCTAssertEqual(w.tabs[0].collapsed, ["B"])
    }

    func testAutoCollapseKeepsOneVisible() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 0)
        let two = SplitNode.split(axis: .horizontal, ratio: 0.5, first: .pane("A"), second: .pane("B"))
        var w = Workspace(tabs: [TabState(id: "t", root: two, focused: "A")], selected: "t")
        let start = Date()
        policy.apply(to: &w, activity: ["A": .idle, "B": .idle], now: start)
        XCTAssertTrue(policy.apply(to: &w, activity: ["A": .idle, "B": .idle], now: start.addingTimeInterval(1)))
        XCTAssertEqual(w.tabs[0].layoutRoot, .pane("A"))
    }

    // MARK: - 접은 화면이 있을 때 선 끌기·크기 같게·선 옮기기

    // (A | B) | C — 바깥 갈래 0.6, 안쪽 0.5
    let nested = SplitNode.split(axis: .horizontal, ratio: 0.6,
                                 first: .split(axis: .horizontal, ratio: 0.5, first: .pane("A"), second: .pane("B")),
                                 second: .pane("C"))

    func testVisibleDividerPathMapsToRootPath() {
        // B 를 접으면 보이는 나무는 A | C: 그 선(path [])은 원래 나무의 바깥 갈래 []
        XCTAssertEqual(nested.path(forVisible: [], hiding: ["B"]), [])
        // A 를 접으면 보이는 나무는 B | C — 역시 바깥 갈래
        XCTAssertEqual(nested.path(forVisible: [], hiding: ["A"]), [])
        // C 를 접으면 보이는 나무는 A | B: 그 선은 원래의 안쪽 갈래 [false]
        XCTAssertEqual(nested.path(forVisible: [], hiding: ["C"]), [false])
        XCTAssertEqual(nested.path(forVisible: [false], hiding: []), [false])
        XCTAssertNil(nested.path(forVisible: [false], hiding: ["C"])) // 보이는 나무에 없는 위치
        // 보이는 선을 끌면 그 갈래만 바뀐다(접은 B 가 든 안쪽 갈래는 그대로)
        let path = nested.path(forVisible: [], hiding: ["B"])!
        let moved = nested.settingRatio(at: path, to: 0.3)
        XCTAssertEqual(moved, .split(axis: .horizontal, ratio: 0.3,
                                     first: .split(axis: .horizontal, ratio: 0.5, first: .pane("A"), second: .pane("B")),
                                     second: .pane("C")))
    }

    func testEqualizeCountsOnlyVisiblePanes() {
        // B 를 접으면 A | C 가 같은 크기(바깥 0.5), 숨은 갈래 비율은 그대로
        guard case .split(_, let outer, let inner, _) = nested.equalized(hiding: ["B"]),
              case .split(_, let innerRatio, _, _) = inner else { return XCTFail() }
        XCTAssertEqual(outer, 0.5, accuracy: 1e-9)
        XCTAssertEqual(innerRatio, 0.5, accuracy: 1e-9)
        // 아무것도 안 접었으면 예전과 같다(A·B·C 각각 1/3)
        XCTAssertEqual(nested.equalized(hiding: []), nested.equalized())
        guard case .split(_, let all, _, _) = nested.equalized() else { return XCTFail() }
        XCTAssertEqual(all, 2.0 / 3.0, accuracy: 1e-9)
    }

    func testResizeSkipsDividerHiddenByCollapse() {
        // A 에서 오른쪽으로: 보통은 가장 가까운 A|B 선, B 가 접혔으면 보이는 A|C 선(바깥)
        guard case .split(_, let outer, _, _) = nested.resizing("A", toward: .right, by: 0.1, hiding: ["B"]) else { return XCTFail() }
        XCTAssertEqual(outer, 0.7, accuracy: 1e-9)
        guard case .split(_, let same, let inner, _) = nested.resizing("A", toward: .right, by: 0.1),
              case .split(_, let innerRatio, _, _) = inner else { return XCTFail() }
        XCTAssertEqual(same, 0.6, accuracy: 1e-9)
        XCTAssertEqual(innerRatio, 0.6, accuracy: 1e-9)
    }

    func testAutoCollapseLeavesZoomedTabAlone() {
        var policy = PaneCollapsePolicy(autoCollapse: true, grace: 0)
        var w = Workspace(tabs: [TabState(id: "t", root: tree, focused: "A", zoomed: true)], selected: "t")
        let start = Date()
        policy.apply(to: &w, activity: ["B": .idle, "C": .idle], now: start)
        XCTAssertFalse(policy.apply(to: &w, activity: ["B": .idle, "C": .idle], now: start.addingTimeInterval(5)))
        XCTAssertTrue(w.tabs[0].zoomed)
        XCTAssertEqual(w.tabs[0].collapsed, [])
    }

    // MARK: - 설정(ui.json)

    func testAutoCollapseSettingInToolLayout() throws {
        func load(_ json: String) throws -> ToolLayout { try JSONDecoder().decode(ToolLayout.self, from: Data(json.utf8)) }
        XCTAssertFalse(ToolLayout().autoCollapseIdle)
        XCTAssertFalse(try load("{}").autoCollapseIdle)
        XCTAssertFalse(try load(#"{"autoCollapseIdle":"yes"}"#).autoCollapseIdle) // 모르는 모양 → 끔, 파일 전체는 읽는다
        XCTAssertTrue(try load(#"{"autoCollapseIdle":true}"#).autoCollapseIdle)
        var layout = ToolLayout()
        XCTAssertFalse(String(decoding: layout.data()!, as: UTF8.self).contains("autoCollapseIdle"))
        layout.autoCollapseIdle = true
        XCTAssertTrue(try JSONDecoder().decode(ToolLayout.self, from: layout.data()!).autoCollapseIdle)
    }
}
