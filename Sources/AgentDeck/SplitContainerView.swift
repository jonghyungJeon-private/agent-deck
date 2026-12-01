import AppKit
import TermLayout

/// 분할 테두리 제목: 이름과 claude 작업 상태
struct PaneTitle: Equatable {
    var name: String
    var status: WorkStatus = .none
    /// 미리보기 편집기(파일 트리에서 다음 파일을 열면 바뀐다) — 기울인 제목 + "임시"
    var preview = false
    /// 이름 뒤에 붙일 글과 그 색(하위 에이전트 칸의 "작업 중"·"완료" — 세션 상태가 아니라 이름 뒤에 둔다)
    var trail: String?
    var trailColor: NSColor?
    /// 제목 줄 오른쪽 끝에 접기 단추(⌄)를 둔다 — 펴진 화면이 둘 이상일 때
    var collapsible = false

    /// 테두리에 이름 앞에 붙일 상태(쉬는 중·모름은 붙이지 않는다)
    var statusLabel: String? {
        switch status {
        case .working, .waiting, .done, .orchestrating, .error: return status.label
        default: return nil
        }
    }
}

/// 한 탭의 분할 화면을 배치한다. 나눠져 있으면 herdr 처럼 화면마다 테두리와 제목을 두르고,
/// 포커스된 화면 테두리를 강조색으로 그려 어디에 입력되는지 한눈에 보이게 한다. 화면 사이 틈을 끌어 크기를 바꾼다.
final class SplitContainerView: NSView, NSViewToolTipOwner {
    /// 화면 사이 틈(끌어서 크기 조절하는 곳)
    static let gap: CGFloat = 4
    /// 테두리 안쪽 여백. 위는 제목 줄 자리(제목 글꼴이 배율을 따르므로 함께 커진다).
    static var insetTop: CGFloat { TermAppearance.scaled(18) }
    static var insetSide: CGFloat { TermAppearance.scaled(6) }
    static var insetBottom: CGFloat { TermAppearance.scaled(6) }
    /// 틈 양쪽으로 더 잡히는 폭
    static let grab: CGFloat = 2

    override var isFlipped: Bool { true }

    private(set) var tree: SplitNode?
    private var paneViews: [String: NSView] = [:]
    private var titles: [String: PaneTitle] = [:]
    private var focused: String?
    /// 포커스 테두리가 옮겨 갈 때 서로 섞이는 움직임(Motion.fast): 화면마다 포커스 정도(0…1)의 시작값
    private lazy var tween: ViewTween = {
        let tween = ViewTween()
        tween.onTick = { [weak self] in self?.needsDisplay = true }
        return tween
    }()
    private var focusFrom: [String: CGFloat] = [:]
    private var frames: [String: CGRect] = [:]
    private var dividers: [SplitNode.Divider] = []
    /// 선을 끌었을 때 (갈래 위치, 새 비율)
    var onRatioChange: (([Bool], Double) -> Void)?

    private var bordered: Bool { paneViews.count > 1 }
    func update(tree: SplitNode?, views: [String: NSView], focused: String?, titles: [String: PaneTitle]) {
        self.tree = tree
        self.focused = focused
        self.titles = titles
        tween.settle() // 배치가 바뀌는 것은 움직이지 않는다
        focusFrom = [:]
        for (id, view) in paneViews where views[id] !== view {
            view.removeFromSuperview()
        }
        for view in views.values where view.superview !== self {
            addSubview(view)
        }
        paneViews = views
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    func setFocused(_ id: String?, titles: [String: PaneTitle]) {
        guard focused != id || self.titles != titles else { return }
        let moved = focused != id
        if moved {
            focusFrom = Dictionary(uniqueKeysWithValues: frames.keys.map { ($0, focusAmount($0)) })
            focused = id
        }
        let buttonsChanged = self.titles.mapValues(\.collapsible) != titles.mapValues(\.collapsible)
        self.titles = titles
        if buttonsChanged { refreshCollapseButtons() }
        if moved, bordered, window?.isVisible == true { tween.run(duration: Motion.fast) } else if moved { tween.settle() }
        needsDisplay = true
    }

    /// 이 화면이 포커스인 정도(0 = 아님, 1 = 포커스). 옮겨 가는 동안 사이 값.
    private func focusAmount(_ id: String) -> CGFloat {
        let target: CGFloat = id == focused ? 1 : 0
        let from = focusFrom[id] ?? target
        return from + (target - from) * tween.eased
    }

    /// 글꼴 크기 배율이 바뀜: 제목 줄 높이·글꼴을 다시
    func scaleChanged() {
        needsLayout = true
        needsDisplay = true
    }

    func paneId(at windowPoint: NSPoint) -> String? {
        let point = convert(windowPoint, from: nil)
        return frames.first { $0.value.contains(point) }?.key
    }

    override func layout() {
        super.layout()
        guard let tree else {
            frames = [:]
            dividers = []
            return
        }
        let result = tree.layout(in: bounds, divider: bordered ? Self.gap : 0)
        frames = result.panes
        dividers = result.dividers
        for (id, view) in paneViews {
            guard let rect = frames[id] else {
                view.frame = .zero
                continue
            }
            view.frame = bordered
                ? CGRect(x: rect.minX + Self.insetSide, y: rect.minY + Self.insetTop,
                         width: max(0, rect.width - Self.insetSide * 2),
                         height: max(0, rect.height - Self.insetTop - Self.insetBottom))
                : rect
        }
        refreshCollapseButtons()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        TermAppearance.background.setFill()
        dirtyRect.fill()
        if !bordered { return } // 화면이 하나면 테두리·제목 줄 없이 바탕만
        // 포커스 화면을 마지막에 그려 겹치는 데가 강조색으로 보이게
        let order = frames.keys.sorted { focusAmount($0) < focusAmount($1) }
        for id in order {
            guard let rect = frames[id] else { continue }
            let amount = focusAmount(id)
            let color = mixColor(TermAppearance.border, TermAppearance.accent, amount)
            let box = rect.insetBy(dx: 1.5, dy: 0).offsetBy(dx: 0, dy: Self.insetTop / 2)
            let frame = CGRect(x: box.minX, y: box.minY, width: box.width,
                               height: max(0, rect.maxY - box.minY - Self.insetBottom / 2))
            let path = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)
            path.lineWidth = 1 + 0.5 * amount
            color.setStroke()
            path.stroke()
            // 제목: 위 테두리 위에 바탕을 깔고 쓴다(herdr 처럼 ─ 제목 ───)
            // 상태가 있으면 "입력 대기 · 이름" 처럼 앞에 상태를 그 색으로 붙인다. 제목 두께는 포커스와 상관없이 같다(폭이 변하지 않게).
            let attributes: [NSAttributedString.Key: Any] = [
                .font: TermAppearance.scaledUIFont(11),
                .foregroundColor: mixColor(TermAppearance.textSecondary, TermAppearance.textPrimary, amount),
            ]
            let paneTitle = titles[id]
            let title = NSMutableAttributedString(string: " ", attributes: attributes)
            if let paneTitle, let label = paneTitle.statusLabel {
                title.append(NSAttributedString(string: label, attributes: [
                    .font: TermAppearance.uiTextFont(TermAppearance.scaled(11), weight: .semibold), .foregroundColor: paneTitle.status.color,
                ]))
                title.append(NSAttributedString(string: " · ", attributes: attributes))
            }
            if paneTitle?.preview == true {
                // 미리보기: 이름을 기울이고 뒤에 작게 "임시"(VS Code 처럼 임시로 열림 — Markdown 미리보기와 헷갈리지 않게). 고치거나 제목을 두 번 누르면 고정된다.
                var italic = attributes
                italic[.font] = TermAppearance.scaledUIFont(11, italic: true)
                title.append(NSAttributedString(string: paneTitle?.name ?? "", attributes: italic))
                title.append(NSAttributedString(string: "  임시 ", attributes: [
                    .font: TermAppearance.uiTextFont(TermAppearance.scaled(10)), .foregroundColor: TermAppearance.textSecondary,
                ]))
            } else {
                title.append(NSAttributedString(string: paneTitle?.name ?? "", attributes: attributes))
                if let trail = paneTitle?.trail {
                    title.append(NSAttributedString(string: " · ", attributes: attributes))
                    title.append(NSAttributedString(string: trail, attributes: [
                        .font: TermAppearance.uiTextFont(TermAppearance.scaled(11), weight: .semibold),
                        .foregroundColor: paneTitle?.trailColor ?? TermAppearance.textSecondary,
                    ]))
                }
                title.append(NSAttributedString(string: " ", attributes: attributes))
            }
            let size = title.size()
            let button = collapseButtonRect(id)
            let maxWidth = max(0, frame.width - 24 - (button.map { $0.width + 8 } ?? 0))
            let titleRect = CGRect(x: frame.minX + 10, y: frame.minY - size.height / 2,
                                   width: min(size.width, maxWidth), height: size.height)
            TermAppearance.background.setFill()
            titleRect.fill()
            title.draw(with: titleRect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            if let button {
                // 접기 단추: 테두리 위에 바탕을 깔고 ⌄(탭 아래 칩 줄로 내려간다)
                TermAppearance.background.setFill()
                button.insetBy(dx: -3, dy: 0).fill()
                let color = hoveredButton == id ? TermAppearance.textPrimary
                    : mixColor(TermAppearance.textDim, TermAppearance.textSecondary, amount)
                SymbolDrawing.draw("chevron.down", size: TermAppearance.scaled(9), weight: .semibold, color: color, centeredIn: button)
            }
        }
    }

    // MARK: - 접기 단추

    /// 접기(제목 줄의 ⌄·오른쪽 클릭 "접기")
    var onCollapse: ((String) -> Void)?
    /// 오른쪽 클릭 "쉬는 세션 모두 접기"(지금 탭에 접을 쉬는 세션이 있을 때만 보인다)
    var onCollapseIdle: (() -> Void)?
    var canCollapseIdle: (() -> Bool)?
    private var hoveredButton: String?
    /// 마지막으로 도움말·커서를 단 단추 자리(바뀔 때만 다시 — 선을 끄는 동안 매번 하지 않게)
    private var buttonRects: [String: CGRect] = [:]

    /// 제목 줄 오른쪽 끝의 접기 단추 자리(접을 수 있는 화면만, 이 뷰 좌표)
    private func collapseButtonRect(_ id: String) -> CGRect? {
        guard bordered, titles[id]?.collapsible == true, let rect = frames[id] else { return nil }
        let side = TermAppearance.scaled(14)
        let box = rect.insetBy(dx: 1.5, dy: 0).offsetBy(dx: 0, dy: Self.insetTop / 2)
        guard box.width > side * 4 else { return nil } // 너무 좁으면 제목을 먼저
        return CGRect(x: box.maxX - 10 - side, y: box.minY - side / 2, width: side, height: side)
    }

    /// 그 점(창 좌표)이 접기 단추 위면 그 화면(누르기 전에 포커스를 옮기지 않으려고)
    func collapseButtonPane(at windowPoint: NSPoint) -> String? {
        collapseButtonPane(atLocal: convert(windowPoint, from: nil))
    }

    private func collapseButtonPane(atLocal point: NSPoint) -> String? {
        frames.keys.first { collapseButtonRect($0)?.insetBy(dx: -2, dy: -2).contains(point) == true }
    }

    /// 단추 자리가 바뀜(배치·제목): 도움말·손가락 커서·마우스 따라가기를 다시
    private func refreshCollapseButtons() {
        var rects: [String: CGRect] = [:]
        for id in frames.keys { rects[id] = collapseButtonRect(id) }
        guard rects != buttonRects else { return }
        buttonRects = rects
        if let hovered = hoveredButton, rects[hovered] == nil { hoveredButton = nil }
        removeAllToolTips()
        // owner 는 붙잡히지 않으므로 이 뷰가 글을 돌려준다(view(_:stringForToolTip:…))
        for rect in rects.values { addToolTip(rect, owner: self, userData: nil) }
        window?.invalidateCursorRects(for: self)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        "접기 — 탭 아래 칩 줄로"
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let hovered = collapseButtonPane(atLocal: convert(event.locationInWindow, from: nil))
        guard hovered != hoveredButton else { return }
        hoveredButton = hovered
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard hoveredButton != nil else { return }
        hoveredButton = nil
        needsDisplay = true
    }

    // MARK: - 틈 끌기

    private func divider(at point: NSPoint) -> SplitNode.Divider? {
        // 틈 위를 정확히 누른 것을 먼저, 없으면 잡는 폭을 넓혀 안쪽 갈래(작은 영역)부터
        dividers.reversed().first { $0.rect.contains(point) }
            ?? dividers.reversed().first { $0.rect.insetBy(dx: -Self.grab, dy: -Self.grab).contains(point) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local), divider(at: local) != nil { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        for id in frames.keys {
            if let rect = collapseButtonRect(id) { addCursorRect(rect, cursor: .pointingHand) }
        }
        for divider in dividers {
            addCursorRect(divider.rect.insetBy(dx: -Self.grab, dy: -Self.grab),
                          cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
        }
    }

    /// 창이 뒤에 있어도 첫 클릭으로 바로 끌 수 있게
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 틈을 누르면 놓을 때까지 직접 따라간다(끄는 동안 터미널이 이벤트를 가져가지 않게)
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        titlePress = nil
        if let pane = collapseButtonPane(atLocal: point) {
            onCollapse?(pane)
            return
        }
        guard let divider = divider(at: point), let window else {
            titlePress = titlePane(at: point).map { ($0, point) }
            // 미리보기 제목을 두 번 누르면 고정
            if event.clickCount == 2, let pane = titlePress?.pane, titles[pane]?.preview == true { onPin?(pane) }
            return
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            drag(divider, to: convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp { break }
        }
    }

    private func drag(_ divider: SplitNode.Divider, to point: NSPoint) {
        let parent = divider.parent
        let gap = Self.gap
        let ratio: Double
        if divider.axis == .horizontal {
            ratio = (point.x - parent.minX - gap / 2) / max(parent.width - gap, 1)
        } else {
            ratio = (point.y - parent.minY - gap / 2) / max(parent.height - gap, 1)
        }
        onRatioChange?(divider.path, ratio)
    }

    // MARK: - 제목 줄을 끌어 화면 옮기기

    /// 이보다 덜 움직이면 끌기가 아니다
    private static let dragThreshold: CGFloat = 4
    /// 화면을 끄는 중(창 좌표). 놓았으면 마지막 값이 true.
    var onPaneDrag: ((String, NSPoint, Bool) -> Void)?
    /// 제목 오른쪽 클릭 > 새 탭으로 꺼내기
    var onExtract: ((String) -> Void)?
    /// 미리보기 고정(제목 두 번 누르기·오른쪽 클릭 "고정")
    var onPin: ((String) -> Void)?
    /// 제목 오른쪽 클릭의 "세션 다시 시작…"(살아 있는 claude·codex 화면에만 보인다)
    var onRestart: ((String) -> Void)?
    var canRestart: ((String) -> Bool)?
    private var titlePress: (pane: String, point: NSPoint)?
    private var titleDragging = false

    /// 분할 테두리 제목 줄 위의 화면(나눠져 있을 때만 제목이 있다)
    private func titlePane(at point: NSPoint) -> String? {
        guard bordered else { return nil }
        return frames.first { $0.value.contains(point) && point.y < $0.value.minY + Self.insetTop }?.key
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press = titlePress else { return }
        if !titleDragging {
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - press.point.x, point.y - press.point.y) >= Self.dragThreshold else { return }
            titleDragging = true
        }
        onPaneDrag?(press.pane, event.locationInWindow, false)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            titlePress = nil
            titleDragging = false
        }
        guard let press = titlePress, titleDragging else { return }
        onPaneDrag?(press.pane, event.locationInWindow, true)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pane = titlePane(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        if titles[pane]?.preview == true {
            menu.addItem(MenuAction(title: "고정 (임시 끝내기)") { [weak self] in self?.onPin?(pane) })
        }
        menu.addItem(MenuAction(title: "새 탭으로 꺼내기") { [weak self] in self?.onExtract?(pane) })
        if canRestart?(pane) == true {
            menu.addItem(MenuAction(title: "세션 다시 시작…") { [weak self] in self?.onRestart?(pane) })
        }
        if titles[pane]?.collapsible == true || canCollapseIdle?() == true { menu.addItem(.separator()) }
        if titles[pane]?.collapsible == true {
            menu.addItem(MenuAction(title: "접기") { [weak self] in self?.onCollapse?(pane) })
        }
        if canCollapseIdle?() == true {
            menu.addItem(MenuAction(title: "쉬는 세션 모두 접기") { [weak self] in self?.onCollapseIdle?() })
        }
        return menu
    }

    /// 놓을 곳: 가리킨 화면에서 가장 가까운 가장자리 쪽. rect 는 그 쪽 절반(이 뷰 좌표).
    func dropZone(at windowPoint: NSPoint) -> (pane: String, direction: Direction, rect: CGRect)? {
        let point = convert(windowPoint, from: nil)
        guard let (id, rect) = frames.first(where: { $0.value.contains(point) }) else { return nil }
        let fx = (point.x - rect.minX) / max(rect.width, 1)
        let fy = (point.y - rect.minY) / max(rect.height, 1)
        let edges: [(Direction, CGFloat)] = [(.left, fx), (.right, 1 - fx), (.up, fy), (.down, 1 - fy)]
        let direction = edges.min { $0.1 < $1.1 }?.0 ?? .right
        var zone = rect.insetBy(dx: 3, dy: 3)
        switch direction {
        case .left: zone.size.width /= 2
        case .right: zone.origin.x += zone.width / 2; zone.size.width /= 2
        case .up: zone.size.height /= 2
        case .down: zone.origin.y += zone.height / 2; zone.size.height /= 2
        }
        return (id, direction, zone)
    }

    /// 화면 자리(이 뷰 좌표)
    func paneFrame(_ id: String) -> CGRect? { frames[id] }
}
