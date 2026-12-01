import AppKit

/// 탭 아래 칩 줄: 접은 화면을 "◯ 이름 · 쉬는 중" 칩으로 모은다(접은 순서). 칩을 누르면 원래 자리로 펼치고 그 화면으로.
/// 맨 왼쪽 "⌃ 접힘 n" = 모두 펼치기. 칩이 줄에 다 안 들어가면 끝에 "+n"(누르면 남은 칩 목록). 오른쪽 클릭 = 펼치기·모두 펼치기.
/// 접은 화면이 없으면 TerminalHostController 가 높이를 0 으로 접는다.
final class CollapsedShelfView: NSView, NSViewToolTipOwner {
    struct Chip: Equatable {
        var id: String
        var name: String
        var status: WorkStatus
    }

    static var height: CGFloat { TermAppearance.scaled(26) }

    var onExpand: ((String) -> Void)?
    var onExpandAll: (() -> Void)?
    private(set) var chips: [Chip] = []

    private enum Target: Equatable {
        case expandAll
        case chip(String)
        case more
    }

    private struct Placed {
        var target: Target
        var rect: CGRect
    }

    private var placed: [Placed] = []
    /// 줄에 안 들어가 "+n" 에 든 칩
    private var overflow: [Chip] = []
    private var hovered: Target?
    private var pressed: Target?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // macOS 14 부터 뷰는 기본으로 bounds 밖까지 그린다(clipsToBounds = false). 그러면 높이 0 인 이 줄도 받은 dirtyRect(분할 화면 자리까지)를
        // 바탕색으로 칠해, 위에 놓인 이 뷰가 터미널을 모두 가린다(0.12.6: 화면이 아예 안 보임). 칩 줄은 제 자리 안에만 그린다.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ chips: [Chip]) {
        guard chips != self.chips else { return }
        self.chips = chips
        needsLayout = true
        needsDisplay = true
        setAccessibilityLabel("접은 세션 \(chips.count)개")
    }

    func scaleChanged() {
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        place()
    }

    // MARK: - 배치

    private var font: NSFont { TermAppearance.scaledUIFont(11) }
    private var chipHeight: CGFloat { TermAppearance.scaled(20) }
    private var dotSize: CGFloat { TermAppearance.scaled(8) }
    private var padding: CGFloat { TermAppearance.scaled(8) }
    private var spacing: CGFloat { TermAppearance.scaled(6) }
    private var maxChipWidth: CGFloat { TermAppearance.scaled(240) }

    private func label(_ chip: Chip) -> NSAttributedString {
        let text = NSMutableAttributedString(string: chip.name, attributes: [
            .font: font, .foregroundColor: TermAppearance.textPrimary,
        ])
        if let status = chip.status.label {
            text.append(NSAttributedString(string: " · " + status, attributes: [
                .font: font, .foregroundColor: TermAppearance.textSecondary,
            ]))
        }
        return text
    }

    private var expandAllTitle: NSAttributedString {
        NSAttributedString(string: "접힘 \(chips.count)", attributes: [.font: font, .foregroundColor: TermAppearance.textSecondary])
    }

    private func moreTitle(_ count: Int) -> NSAttributedString {
        NSAttributedString(string: "+\(count)", attributes: [.font: font, .foregroundColor: TermAppearance.textSecondary])
    }

    private func chipWidth(_ chip: Chip) -> CGFloat {
        let content = (chip.status.dotShapeVisible ? dotSize + spacing : 0) + ceil(label(chip).size().width)
        return min(maxChipWidth, padding * 2 + content)
    }

    private func place() {
        placed = []
        overflow = []
        defer { updateToolTips() } // 칩이 없어져도 지난 도움말을 지운다
        guard !chips.isEmpty else { return }
        let y = ((bounds.height - chipHeight) / 2).rounded()
        var x = padding
        let symbol = TermAppearance.scaled(10)
        let allWidth = symbol + spacing / 2 + ceil(expandAllTitle.size().width) + padding
        placed.append(Placed(target: .expandAll, rect: CGRect(x: x, y: y, width: allWidth, height: chipHeight)))
        x += allWidth + spacing
        let moreWidth = padding * 2 + ceil(moreTitle(chips.count).size().width)
        for (index, chip) in chips.enumerated() {
            let width = chipWidth(chip)
            let last = index == chips.count - 1
            // 남은 칩을 위해 "+n" 자리를 남긴다(마지막 칩은 남길 필요 없다)
            let limit = bounds.width - padding - (last ? 0 : moreWidth + spacing)
            if x + width > limit {
                overflow = Array(chips[index...])
                placed.append(Placed(target: .more, rect: CGRect(x: x, y: y, width: moreWidth, height: chipHeight)))
                break
            }
            placed.append(Placed(target: .chip(chip.id), rect: CGRect(x: x, y: y, width: width, height: chipHeight)))
            x += width + spacing
        }
    }

    private func updateToolTips() {
        removeAllToolTips()
        // owner 는 붙잡히지 않으므로 이 뷰가 글을 돌려준다(view(_:stringForToolTip:…))
        for item in placed { addToolTip(item.rect, owner: self, userData: nil) }
        window?.invalidateCursorRects(for: self)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let item = placed.first(where: { $0.rect.contains(point) }) else { return "" }
        switch item.target {
        case .expandAll: return "접은 세션 모두 펼치기"
        case .more: return "나머지 접은 세션 \(overflow.count)개"
        case .chip(let id):
            guard let chip = chips.first(where: { $0.id == id }) else { return "" }
            return "펼치기 — \(chip.name)" + (chip.status.label.map { " · \($0)" } ?? "")
        }
    }

    // MARK: - 그리기

    override func draw(_ dirtyRect: NSRect) {
        TermAppearance.background.setFill()
        bounds.intersection(dirtyRect).fill()
        guard !chips.isEmpty else { return }
        // 위 경계선(분할 화면과 칩 줄을 가른다)
        TermAppearance.border.setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        for item in placed {
            let highlighted = hovered == item.target
            let rect = item.rect
            switch item.target {
            case .expandAll:
                let color = highlighted ? TermAppearance.textPrimary : TermAppearance.textSecondary
                let symbol = TermAppearance.scaled(10)
                SymbolDrawing.draw("chevron.up", size: symbol, weight: .semibold, color: color,
                                   centeredIn: CGRect(x: rect.minX, y: rect.minY, width: symbol, height: rect.height))
                let title = NSMutableAttributedString(attributedString: expandAllTitle)
                title.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: title.length))
                let size = title.size()
                title.draw(at: CGPoint(x: rect.minX + symbol + spacing / 2, y: rect.midY - size.height / 2))
            case .more:
                drawChipBox(rect, highlighted: highlighted)
                let title = moreTitle(overflow.count)
                let size = title.size()
                title.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            case .chip(let id):
                guard let chip = chips.first(where: { $0.id == id }) else { continue }
                drawChipBox(rect, highlighted: highlighted)
                var x = rect.minX + padding
                if chip.status.dotShapeVisible {
                    let dot = CGRect(x: x, y: rect.midY - dotSize / 2, width: dotSize, height: dotSize)
                    chip.status.drawDot(in: dot, cutout: TermAppearance.background)
                    x += dotSize + spacing
                }
                let title = label(chip)
                let size = title.size()
                title.draw(with: CGRect(x: x, y: rect.midY - size.height / 2, width: max(0, rect.maxX - padding - x), height: size.height),
                           options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            }
        }
    }

    private func drawChipBox(_ rect: CGRect, highlighted: Bool) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        if highlighted {
            TermAppearance.border.withAlphaComponent(0.5).setFill()
            path.fill()
        }
        path.lineWidth = 1
        TermAppearance.border.setStroke()
        path.stroke()
    }

    // MARK: - 마우스

    private func target(at event: NSEvent) -> Target? {
        let point = convert(event.locationInWindow, from: nil)
        return placed.first { $0.rect.contains(point) }?.target
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { setHovered(target(at: event)) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func setHovered(_ target: Target?) {
        guard hovered != target else { return }
        hovered = target
        needsDisplay = true
    }

    override func resetCursorRects() {
        for item in placed { addCursorRect(item.rect, cursor: .pointingHand) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { pressed = target(at: event) }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, pressed == target(at: event) else { return }
        switch pressed {
        case .expandAll: onExpandAll?()
        case .chip(let id): onExpand?(id)
        case .more: overflowMenu().popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
        }
    }

    private func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        for chip in overflow {
            let title = chip.name + (chip.status.label.map { " · \($0)" } ?? "")
            menu.addItem(MenuAction(title: title) { [weak self] in self?.onExpand?(chip.id) })
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !chips.isEmpty else { return nil }
        let menu = NSMenu()
        if case .chip(let id)? = target(at: event) {
            menu.addItem(MenuAction(title: "펼치기") { [weak self] in self?.onExpand?(id) })
        }
        menu.addItem(MenuAction(title: "모두 펼치기") { [weak self] in self?.onExpandAll?() })
        return menu
    }

    // MARK: - 시험용

    /// 칩 줄(창 좌표, 아래가 0): "chip <id 앞 8자> center=x,y" — 펼치기 시험
    func debugChipPoints() -> [String] {
        placed.compactMap { item in
            let center = convert(CGPoint(x: item.rect.midX, y: item.rect.midY), to: nil)
            let name: String
            switch item.target {
            case .expandAll: name = "expand-all"
            case .more: name = "more"
            case .chip(let id): name = "chip \(id.prefix(8))"
            }
            return "\(name) center=\(Int(center.x)),\(Int(center.y))"
        }
    }
}

private extension WorkStatus {
    /// 점을 그리는 상태인가(drawDot 이 아무것도 그리지 않는 상태는 자리를 두지 않는다)
    var dotShapeVisible: Bool {
        switch self {
        case .none, .unknown, .codexUnknown: return false
        default: return true
        }
    }
}
