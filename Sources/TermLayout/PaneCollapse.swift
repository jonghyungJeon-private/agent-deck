import Foundation

// MARK: - 화면 접기
// 한 탭에 여러 세션을 나눠 둘 때 쉬는 세션을 접어 일하는 세션이 자리를 쓰게 한다.
// 접은 화면은 분할 나무(root)에 그대로 있고 보일 배치(layoutRoot·visibleRoot)에서만 빠진다 — 펼치면 원래 자리·비율로 돌아온다.
// 약속: 포커스 화면은 늘 펴져 있다(포커스를 접은 화면으로 옮기면 펼쳐진다). 펴진 화면은 탭마다 하나 이상 남는다.

extension TabState {
    /// 분할에 놓이는 화면(접은 화면을 뺀 나무). 모두 접혀 있으면(망가진 값) 나무 그대로.
    public var layoutRoot: SplitNode {
        var node: SplitNode? = root
        for id in collapsed { node = node?.removing(id) }
        return node ?? root
    }

    public func isCollapsed(_ id: String) -> Bool { collapsed.contains(id) }

    /// 접을 수 있나: 이 탭의 펴진 화면이고, 접고 나도 펴진 화면이 하나는 남는다
    public func canCollapse(_ id: String) -> Bool {
        root.contains(id) && !collapsed.contains(id) && layoutRoot.panes.count > 1
    }

    /// 화면 하나를 접는다. 포커스였으면 옆(앞쪽) 펴진 화면으로 옮긴다. 접었으면 true.
    @discardableResult
    public mutating func collapse(_ id: String) -> Bool {
        guard canCollapse(id) else { return false }
        let visible = layoutRoot.panes
        collapsed.append(id)
        if focused == id {
            let position = visible.firstIndex(of: id) ?? 0
            let remaining = visible.filter { $0 != id }
            focused = remaining[min(max(position - 1, 0), remaining.count - 1)]
        }
        if layoutRoot.panes.count <= 1 { zoomed = false }
        return true
    }

    /// 접은 화면을 원래 자리로 펼친다(포커스·크게 보기는 그대로). 펼쳤으면 true.
    @discardableResult
    public mutating func expand(_ id: String) -> Bool {
        guard let index = collapsed.firstIndex(of: id) else { return false }
        collapsed.remove(at: index)
        return true
    }

    /// 포커스 화면을 뺀 ids 를 나무 순서로 접는다(펴진 화면이 하나는 남을 때까지). 접은 화면.
    @discardableResult
    public mutating func collapse(all ids: Set<String>) -> [String] {
        var done: [String] = []
        for id in root.panes where ids.contains(id) && id != focused {
            if collapse(id) { done.append(id) }
        }
        return done
    }

    /// 약속을 맞춘다: 나무에 없는 것·겹친 것은 빼고, 포커스 화면은 펼치고, 펴진 화면이 없으면 모두 펼친다
    public mutating func tidyCollapsed() {
        var seen = Set<String>()
        collapsed = collapsed.filter { root.contains($0) && $0 != focused && seen.insert($0).inserted }
        if root.panes.allSatisfy(collapsed.contains) { collapsed = [] }
    }
}

extension Workspace {
    /// 모든 탭의 접기 약속을 맞춘다(배치를 바꾼 뒤·파일을 읽은 뒤)
    public mutating func tidyCollapsed() {
        for index in tabs.indices { tabs[index].tidyCollapsed() }
    }
}

/// 세션 상태를 접기 판단에 쓰는 갈래
public enum CollapseActivity: Equatable, Sendable {
    /// 작업 중·오케스트레이션 중·입력 대기·오류 — 접혀 있다가 이렇게 바뀌면 펼친다
    case active
    /// 쉬는 중 — 자동 접기 대상
    case idle
    /// 그 밖(완료·셸·편집기·모름)
    case other
}

/// 쉬는 세션 자동 접기·알아서 펼치기의 판단. 앱이 세션 목록을 받을 때마다(약 2초) `apply` 를 부른다.
/// - 알아서 펼치기(늘 켬): 접힌 화면이 작업·대기·오류로 바뀌면 펼친다(포커스는 옮기지 않는다).
///   바뀔 때만 본다 — 일하는 화면을 사람이 접었으면 다음에 상태가 바뀔 때까지 그대로 둔다.
/// - 자동 접기(`autoCollapse`, 설정): 크게 보기 중이 아닌 탭에서 포커스가 아닌 화면이 `grace` 동안 계속 쉬는 중이면 접는다.
///   사람이 펼친 화면은 상태가 바뀔 때까지 다시 접지 않는다. 포커스에서 막 벗어난 화면이 바로 사라지지 않게 grace 를 둔다.
public struct PaneCollapsePolicy {
    public var autoCollapse = false
    public var grace: TimeInterval = 10
    private var last: [String: CollapseActivity] = [:]
    /// 포커스가 아니면서 쉬는 중이 된 시각
    private var idleSince: [String: Date] = [:]
    /// 사람이 펼친 화면(상태가 바뀌면 풀린다)
    private var userExpanded: Set<String> = []
    private var primed = false

    public init(autoCollapse: Bool = false, grace: TimeInterval = 10) {
        self.autoCollapse = autoCollapse
        self.grace = grace
    }

    /// 사람이 펼쳤다(칩·모두 펼치기·포커스): 상태가 바뀔 때까지 자동으로 다시 접지 않는다
    public mutating func expandedByUser(_ ids: [String]) {
        userExpanded.formUnion(ids)
        ids.forEach { idleSince[$0] = nil }
    }

    /// 포커스가 들어오거나 나간 화면: 쉬는 시간을 처음부터 잰다(목록을 받는 사이에 잠깐 보고 떠난 화면이 떠나자마자 접히지 않게)
    public mutating func focusChanged(_ ids: Set<String>) {
        ids.forEach { idleSince[$0] = nil }
    }

    /// 상태를 보고 접고 편다. 바뀌었으면 true. 처음 부를 때는 상태만 기억한다(켤 때 배치가 바로 바뀌지 않게 — 자동 접기는 grace 뒤에).
    @discardableResult
    public mutating func apply(to workspace: inout Workspace, activity: [String: CollapseActivity], now: Date = Date()) -> Bool {
        var changed = false
        let all = Set(workspace.allPanes)
        for index in workspace.tabs.indices {
            var tab = workspace.tabs[index]
            for id in tab.root.panes {
                let kind = activity[id] ?? .other
                if primed, let before = last[id], before != kind {
                    userExpanded.remove(id)
                    idleSince[id] = nil
                    if kind == .active, tab.expand(id) { changed = true }
                }
                guard autoCollapse, !tab.zoomed, kind == .idle, id != tab.focused, !tab.isCollapsed(id), !userExpanded.contains(id) else {
                    idleSince[id] = nil
                    continue
                }
                guard let since = idleSince[id] else {
                    idleSince[id] = now
                    continue
                }
                if now.timeIntervalSince(since) >= grace, tab.collapse(id) {
                    idleSince[id] = nil
                    changed = true
                }
            }
            workspace.tabs[index] = tab
        }
        last = activity.filter { all.contains($0.key) }
        idleSince = idleSince.filter { all.contains($0.key) }
        userExpanded.formIntersection(all)
        primed = true
        return changed
    }
}
