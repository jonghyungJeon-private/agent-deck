import AppKit
import BrowserCore

/// "모두 보기"(격자): 화면 하나의 모든 작업을 칸으로 보인다. 무엇을 어떤 순서·상태로 보일지는 `BrowserOverview` 의 `Layout` 이 정하고
/// 여기는 그대로 그린다. 칸을 누르면(또는 Return·Space) 그 작업을 크게 본다 — 칸에서는 페이지를 조작하지 않는다.
/// 칸 너비는 280pt 를 지키며 1~3열, 넘치면 세로로 스크롤한다. 화살표 키로 칸을 옮긴다.
final class BrowserOverviewView: NSView {
    /// 칸 사이(규칙의 열 수 계산과 같은 값)
    static let spacing: CGFloat = Space.sm

    /// 칸을 골랐다
    var onPick: ((BrowserOverview.TaskRef) -> Void)?
    /// 칸이 놓일 너비·스크롤에서 보이는 칸이 바뀜(보이는 칸만 스트림한다)
    var onVisible: ((CGFloat, Set<BrowserOverview.TaskRef>) -> Void)?

    private let scroll = NSScrollView()
    private let content = FlippedView()
    private var cards: [BrowserCardView] = []
    private var lastVisible: (width: CGFloat, tasks: Set<BrowserOverview.TaskRef>)?

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("브라우저 작업 모두 보기")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 키보드를 받을 뷰: 첫 칸
    var focusTarget: NSView { cards.first ?? self }
    override var acceptsFirstResponder: Bool { cards.isEmpty }

    /// 칸들을 배치대로. `picture`: 그 탭의 마지막 그림
    func update(_ layout: BrowserOverview.Layout, device: (BrowserOverview.Card) -> AbxStatus.Tab.Device?, picture: (String) -> (CGImage, CGSize)?) {
        let animate = window != nil && !cards.isEmpty && !Motion.reduced
        var old = Dictionary(uniqueKeysWithValues: cards.map { ($0.card.id, $0) })
        // 키보드가 있던 칸이 사라지면 그 자리의 칸으로
        let focused = cards.firstIndex { window?.firstResponder === $0 }
        cards = layout.cards.map { card in
            if let view = old.removeValue(forKey: card.id) { view.update(card); return view }
            let view = BrowserCardView(card: card)
            view.onPick = { [weak self] in self?.onPick?($0) }
            view.onMove = { [weak self] view, key in self?.move(from: view, key: key) }
            content.addSubview(view)
            if animate { // 새 칸: 자리를 잡은 채 서서히
                view.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.standard
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    view.animator().alphaValue = 1
                }
            }
            return view
        }
        for view in cards {
            let device = device(view.card)
            view.screen.deviceKind = device?.isMobile == true ? device?.kind : nil
            if let target = view.card.targetId, let (image, viewport) = picture(target) { view.show(image, viewport: viewport) }
        }
        let gone = old.values.contains { $0 === window?.firstResponder }
        old.values.forEach { $0.removeFromSuperview() }
        for (i, view) in cards.enumerated() { view.nextKeyView = cards[(i + 1) % cards.count] }
        if gone, let focused, !cards.isEmpty { window?.makeFirstResponder(cards[min(focused, cards.count - 1)]) }
        needsLayout = true
    }

    /// 새 그림(그 탭을 그리는 칸에)
    func show(_ image: CGImage, viewport: CGSize, target: String) {
        for view in cards where view.card.targetId == target { view.show(image, viewport: viewport) }
    }

    func showCursor(_ cursor: AgentCursor) {
        for view in cards where view.card.targetId == cursor.targetId && view.card.live { _ = view.screen.showCursor(cursor) }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let gap = Self.spacing
        let width = max(bounds.width - 2 * gap, 0)
        let columns = BrowserOverview.columns(width: Double(width), count: max(cards.count, 1), spacing: Double(gap))
        let cardWidth = ((width - CGFloat(columns - 1) * gap) / CGFloat(columns)).rounded(.down)
        let cardHeight = BrowserCardView.height(width: cardWidth)
        for (i, view) in cards.enumerated() {
            view.frame = NSRect(x: gap + CGFloat(i % columns) * (cardWidth + gap), y: gap + CGFloat(i / columns) * (cardHeight + gap),
                                width: cardWidth, height: cardHeight)
        }
        let rows = CGFloat((cards.count + columns - 1) / columns)
        content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(gap + rows * (cardHeight + gap), bounds.height))
        reportVisible()
    }

    @objc private func scrolled() { reportVisible() }

    private func reportVisible() {
        guard !isHidden, window != nil, bounds.width > 0 else { return }
        let area = scroll.contentView.bounds
        let tasks = Set(cards.filter { $0.frame.intersects(area) }.map(\.card.id))
        let width = max(bounds.width - 2 * Self.spacing, 0)
        if let last = lastVisible, last.width == width, last.tasks == tasks { return }
        lastVisible = (width, tasks)
        onVisible?(width, tasks)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    /// 화살표: 옆 칸·위아래 칸으로
    private func move(from view: BrowserCardView, key: NSEvent.SpecialKey) {
        guard let i = cards.firstIndex(where: { $0 === view }) else { return }
        let columns = max(cards.filter { $0.frame.minY == cards[0].frame.minY }.count, 1)
        let step = [NSEvent.SpecialKey.leftArrow: -1, .rightArrow: 1, .upArrow: -columns, .downArrow: columns][key] ?? 0
        guard cards.indices.contains(i + step) else { return }
        window?.makeFirstResponder(cards[i + step])
    }

    /// 글꼴 배율이 바뀜
    func scaleChanged() {
        cards.forEach { $0.scaleChanged() }
        needsLayout = true
    }

    /// 시험 명령 `browser-overview`: 칸마다 자리와 글이 겹치거나 넘치지 않는지
    var debugCards: String {
        layoutSubtreeIfNeeded()
        return cards.map { "card-view \($0.card.id.browser ?? "-")/\($0.card.id.task) \($0.debugText)" }.joined(separator: "\n")
    }

    /// 시험 명령 `browser-task`: 이름(또는 key)의 칸을 누른 것과 같게
    func debugPick(_ name: String) -> Bool {
        guard let view = cards.first(where: { $0.card.name == name || $0.card.id.task == name }) else { return false }
        return view.accessibilityPerformPress()
    }
}

extension BrowserOverview.CardState {
    /// 상태 색 — 🌐·머리 줄 알약(`BrowserIndicator.color`)과 같은 뜻으로
    var color: NSColor {
        switch self {
        case .working: return TermAppearance.agent
        case .needsUser: return TermAppearance.statusAttention
        case .userControlling: return TermAppearance.human
        case .result: return TermAppearance.statusDone
        case .finished: return TermAppearance.textSecondary
        }
    }

    var needsAttention: Bool { self == .needsUser }
}

extension BrowserOverview.Notice {
    /// 그림 자리에 보일 까닭과 다음에 할 일
    var explanation: String {
        switch self {
        case .resting: return "브라우저가 쉬는 중입니다\n에이전트가 다시 쓰면 켜집니다"
        case .off: return "브라우저가 꺼졌습니다"
        case .unresponsive: return "페이지가 응답하지 않습니다\n눌러서 새로고침하거나 닫으세요"
        case .dialog: return "대화상자가 페이지를 막고 있습니다\n눌러서 확인하세요"
        }
    }
}

/// 격자의 칸 하나: 작업 이름 + 상태 알약 / (추가 브라우저 이름 ·) 페이지 제목 / 실시간 그림. 칸 전체가 버튼이다.
final class BrowserCardView: NSView {
    private(set) var card: BrowserOverview.Card
    var onPick: ((BrowserOverview.TaskRef) -> Void)?
    var onMove: ((BrowserCardView, NSEvent.SpecialKey) -> Void)?

    let screen = BrowserScreenView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let pill = BrowserChipView()
    /// 그림 대신·그림 위의 글(쉬는 중, 응답 없음, 그림을 기다리는 중…)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let noteBack = NSView()
    /// 마지막 그림만 보이는 칸
    private let pausedLabel = NSTextField(labelWithString: "멈춤")
    private let pausedBack = NSView()
    private var hasPicture = false
    private var hovering = false { didSet { if hovering != oldValue { refreshColors() } } }
    private var pressed = false { didSet { if pressed != oldValue { refreshColors() } } }

    private static var pad: CGFloat { TermAppearance.scaled(Space.sm) }
    private static var headHeight: CGFloat { pad + BrowserHeader.controlHeight + TermAppearance.scaled(18) + TermAppearance.scaled(Space.xs) }

    /// 그림은 16:10
    static func height(width: CGFloat) -> CGFloat { (headHeight + (width - 2) * 10 / 16 + 1).rounded() }

    init(card: BrowserOverview.Card) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = TermAppearance.scaled(Space.sm)
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        focusRingType = .exterior
        screen.passive = true
        for label in [nameLabel, detailLabel, pausedLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        pausedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        note.alignment = .center
        noteBack.wantsLayer = true
        pausedBack.wantsLayer = true
        for view in [nameLabel, detailLabel, pill, screen, noteBack, note, pausedBack, pausedLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        setUpConstraints()
        applyFonts()
        update(card)
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var scaledConstraints: [NSLayoutConstraint] = []

    private func setUpConstraints() {
        NSLayoutConstraint.deactivate(scaledConstraints)
        let pad = Self.pad
        scaledConstraints = [
            pill.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            nameLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -pad),
            detailLabel.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 1),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -pad),
            screen.topAnchor.constraint(equalTo: topAnchor, constant: Self.headHeight),
            screen.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            screen.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            screen.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            noteBack.topAnchor.constraint(equalTo: screen.topAnchor),
            noteBack.leadingAnchor.constraint(equalTo: screen.leadingAnchor),
            noteBack.trailingAnchor.constraint(equalTo: screen.trailingAnchor),
            noteBack.bottomAnchor.constraint(equalTo: screen.bottomAnchor),
            note.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            note.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -2 * pad),
            pausedLabel.trailingAnchor.constraint(equalTo: screen.trailingAnchor, constant: -2 * pad),
            pausedLabel.bottomAnchor.constraint(equalTo: screen.bottomAnchor, constant: -1.5 * pad),
            pausedBack.topAnchor.constraint(equalTo: pausedLabel.topAnchor, constant: -0.25 * pad),
            pausedBack.bottomAnchor.constraint(equalTo: pausedLabel.bottomAnchor, constant: 0.25 * pad),
            pausedBack.leadingAnchor.constraint(equalTo: pausedLabel.leadingAnchor, constant: -pad),
            pausedBack.trailingAnchor.constraint(equalTo: pausedLabel.trailingAnchor, constant: pad),
        ]
        NSLayoutConstraint.activate(scaledConstraints)
        pill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        pill.setContentHuggingPriority(.required, for: .horizontal)
    }

    private func applyFonts() {
        nameLabel.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row), weight: .semibold)
        detailLabel.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
        note.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary), weight: .medium)
        pausedLabel.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.caption), weight: .medium)
        pausedBack.layer?.cornerRadius = TermAppearance.scaled(Space.xs)
    }

    func scaleChanged() {
        applyFonts()
        setUpConstraints()
        pill.invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func update(_ new: BrowserOverview.Card) {
        if new.targetId != card.targetId { // 다른 탭: 앞 탭의 그림을 이 작업의 것으로 보이지 않는다
            screen.hideCursor()
            screen.show(nil, viewport: .zero)
            hasPicture = false
        }
        card = new
        nameLabel.stringValue = new.name
        detailLabel.stringValue = [new.browserName, new.title.isEmpty ? nil : new.title].compactMap { $0 }.joined(separator: " · ")
        // 상태 하나에 글자 하나: 그림을 막은 까닭은 아래 그림 자리가 말한다
        pill.content = new.switching ? .init(BrowserIndicator.switching) : .init(new.state)
        toolTip = [new.name, new.browserName.map { "브라우저: \($0)" }, new.title, "눌러서 크게 보기"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if new.state != .working { screen.hideCursor() }
        refreshColors() // 테두리도 상태의 색이다
        refreshNote()
    }

    func show(_ image: CGImage, viewport: CGSize) {
        screen.show(image, viewport: viewport)
        guard !hasPicture else { return }
        hasPicture = true
        refreshNote()
    }

    /// 검은 화면으로 두지 않는다: 그림이 없거나 막혔으면 까닭을 글로
    private func refreshNote() {
        var text = card.notice?.explanation ?? ""
        if text.isEmpty, !hasPicture {
            text = card.live ? "화면을 받는 중…" : card.paused ? "화면은 \(BrowserOverview.maximumLive)칸까지 함께 보입니다\n눌러서 크게 보세요" : "탭이 닫혔습니다"
        }
        screen.setAgentActive(card.state == .working && card.live && hasPicture && card.notice == nil)
        note.stringValue = text
        note.isHidden = text.isEmpty
        noteBack.isHidden = text.isEmpty
        let paused = text.isEmpty && !card.live
        pausedLabel.isHidden = !paused
        pausedBack.isHidden = !paused
    }

    private func refreshColors() {
        layer?.backgroundColor = TermAppearance.chrome.cg(in: self)
        layer?.borderColor = (pressed || hovering ? TermAppearance.textSecondary : card.state.needsAttention ? TermAppearance.statusAttention : TermAppearance.border).cg(in: self)
        nameLabel.textColor = TermAppearance.textPrimary
        detailLabel.textColor = TermAppearance.textSecondary
        note.textColor = TermAppearance.textPrimary
        noteBack.layer?.backgroundColor = TermAppearance.background.withAlphaComponent(0.86).cg(in: self)
        pausedLabel.textColor = TermAppearance.textPrimary
        pausedBack.layer?.backgroundColor = TermAppearance.chrome.cg(in: self)
        screen.wantsLayer = true
        screen.layer?.backgroundColor = TermAppearance.background.cg(in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    // MARK: 누르기

    private func pick() { onPick?(card.id) }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self } // 글자 위를 눌러도 칸
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { pick() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // MARK: 키보드

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool {
        scrollToVisible(bounds)
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .carriageReturn?, .enter?, .newline?: pick()
        case let key? where [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key): onMove?(self, key)
        case .tab?: window?.selectNextKeyView(nil)
        case .backTab?: window?.selectPreviousKeyView(nil)
        default: if event.keyCode == 49 { pick() } else { super.keyDown(with: event) } // Space(한글 입력 중에도)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 0
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    // MARK: VoiceOver — 칸 하나가 버튼 하나

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        [card.name, card.browserName.map { "브라우저 \($0)" }, card.statusText, card.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    override func accessibilityHelp() -> String? { "이 작업을 크게 봅니다" }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool { pick(); return true }

    /// 시험: 자리와, 이름·알약이 겹치는지
    var debugText: String {
        let overlap = nameLabel.frame.maxX > pill.frame.minX || pill.frame.maxX > bounds.maxX || detailLabel.frame.maxX > bounds.maxX
        return "frame=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)) picture=\(hasPicture) note=\"\(note.isHidden ? "" : note.stringValue.replacingOccurrences(of: "\n", with: " / "))\" "
            + "paused=\(!pausedLabel.isHidden) overlap=\(overlap ? "YES" : "no") label=\"\(accessibilityLabel() ?? "")\""
    }
}

/// 머리 줄 아래 줄 맨 앞의 "모두 보기" 단추: 보일 작업 수와 가장 급한 상태. 크게 보는 동안 다른 작업이 있으면 나타난다.
final class AllTasksButton: NSButton {
    var summary: BrowserOverview.AllButton? {
        didSet {
            guard summary != oldValue else { return }
            crossFadeNextChange()
            title = text
            toolTip = summary.map { "모든 작업을 한눈에 보기 — 작업 \($0.count)개, \($0.state.label)" }
            setAccessibilityLabel(summary.map { "모두 보기, 작업 \($0.count)개, \($0.state.label)" })
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// 개수와, 알릴 만한 상태만(작업 중·끝남은 색 점으로 충분하다)
    private var text: String {
        guard let state = summary else { return "" }
        var text = "모두 보기 \(state.count)"
        if [.needsUser, .userControlling, .result].contains(state.state) { text += " · " + state.state.label + (state.state.needsAttention ? " !" : "") }
        return text
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError() }

    private var labelFont: NSFont { TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary), weight: .medium) }
    private var iconSide: CGFloat { TermAppearance.scaled(11) }
    static var height: CGFloat { TermAppearance.scaled(20) }

    override var intrinsicContentSize: NSSize {
        let width = (text as NSString).size(withAttributes: [.font: labelFont]).width
        return NSSize(width: ceil(width) + iconSide + TermAppearance.scaled(24), height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state = summary else { return }
        let color = state.state.color
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        TermAppearance.background.setFill()
        shape.fill()
        color.withAlphaComponent(isHighlighted ? 0.3 : state.state.needsAttention ? 0.2 : 0.14).setFill()
        shape.fill()
        color.withAlphaComponent(state.state.needsAttention ? 1 : 0.6).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let left = TermAppearance.scaled(8)
        if let grid = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: iconSide, weight: .semibold).applying(.init(paletteColors: [color.resolved(effectiveAppearance)]))) {
            grid.draw(in: NSRect(x: left, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: TermAppearance.textPrimary.resolved(effectiveAppearance),
                                                         .paragraphStyle: paragraph]
        let height = (text as NSString).size(withAttributes: attributes).height
        let x = left + iconSide + TermAppearance.scaled(6)
        (text as NSString).draw(in: NSRect(x: x, y: (bounds.height - height) / 2, width: max(bounds.width - x - TermAppearance.scaled(6), 0), height: ceil(height)),
                                withAttributes: attributes)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
