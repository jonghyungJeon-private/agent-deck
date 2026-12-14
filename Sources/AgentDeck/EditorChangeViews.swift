import AppKit
import EditorCore

// MARK: - 여백 표시를 눌렀을 때: 그 덩어리의 변경 전(HEAD) 내용

/// 변경 덩어리 하나의 변경 전 내용(팝오버 안). 위: 제목 · [↑ ↓ 복사 되돌리기], 아래: 옛 줄(읽기 전용, 문법 색).
final class EditorChangeController: NSViewController {
    static let maxVisibleLines = 18

    let change: LineChange
    let oldLines: [String]
    private let language: SyntaxLanguage?
    private let maxWidth: CGFloat
    private let canPrevious: Bool
    private let canNext: Bool
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onRevert: (() -> Void)?
    private(set) var titleText = ""

    init(change: LineChange, oldLines: [String], language: SyntaxLanguage?, maxWidth: CGFloat, canPrevious: Bool, canNext: Bool) {
        self.change = change
        self.oldLines = oldLines
        self.language = language
        self.maxWidth = max(maxWidth, 280)
        self.canPrevious = canPrevious
        self.canNext = canNext
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func title(_ change: LineChange) -> String {
        switch change.kind {
        case .added: return "추가한 줄 \(change.count)개 · 변경 전에는 없음"
        case .modified: return "변경 전 \(change.oldCount)줄 → 지금 \(change.count)줄"
        case .deleted: return "지운 줄 \(change.oldCount)개"
        }
    }

    override func loadView() {
        titleText = Self.title(change)
        let title = NSTextField(labelWithString: titleText)
        title.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary), weight: .semibold)
        title.textColor = TermAppearance.textSecondary
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let previous = symbolButton("chevron.up", "이전 변경", #selector(previousPressed))
        previous.isEnabled = canPrevious
        let next = symbolButton("chevron.down", "다음 변경", #selector(nextPressed))
        next.isEnabled = canNext
        let copy = symbolButton("doc.on.doc", "변경 전 내용 복사", #selector(copyPressed))
        copy.isEnabled = !oldLines.isEmpty
        let revert = NSButton(title: "되돌리기", target: self, action: #selector(revertPressed))
        revert.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        revert.imagePosition = .imageLeading
        revert.bezelStyle = .rounded
        revert.controlSize = .small
        revert.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
        revert.toolTip = change.kind == .added ? "추가한 줄을 뺍니다 (⌘Z 로 취소)" : "이 덩어리를 변경 전 내용으로 되돌립니다 (⌘Z 로 취소)"

        let header = NSStackView(views: [title, NSView(), previous, next, copy, revert])
        header.orientation = .horizontal
        header.spacing = 6
        header.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 8)

        let stack = NSStackView(views: [header])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        header.translatesAutoresizingMaskIntoConstraints = false
        var width: CGFloat = 340

        if !oldLines.isEmpty {
            let text = Self.coloredText(oldLines.joined(separator: "\n"), language: language)
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = oldLines.count > Self.maxVisibleLines
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            let size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            let container = NSTextContainer(size: size)
            container.widthTracksTextView = false
            container.lineFragmentPadding = 4
            let layout = NSLayoutManager()
            let storage = NSTextStorage(attributedString: text)
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            let textView = NSTextView(frame: .zero, textContainer: container)
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.drawsBackground = true
            textView.backgroundColor = EditorStyle.deleted.withAlphaComponent(0.12)
            textView.selectedTextAttributes = [.backgroundColor: EditorStyle.selection]
            textView.textContainerInset = NSSize(width: 6, height: 4)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = true
            textView.maxSize = size
            textView.autoresizingMask = [.width]
            scroll.documentView = textView
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            let lineHeight = layout.defaultLineHeight(for: EditorStyle.font)
            let visibleLines = CGFloat(min(oldLines.count, Self.maxVisibleLines))
            let height = ceil(lineHeight * visibleLines + 8 + (used.width + 20 > maxWidth ? 12 : 0))
            width = min(max(width, ceil(used.width) + 30), maxWidth)
            textView.frame = NSRect(x: 0, y: 0, width: max(width, used.width + 20), height: max(used.height + 8, height))
            textView.minSize = NSSize(width: width, height: height)
            scroll.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.heightAnchor.constraint(equalToConstant: height),
                scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
            debugText = storage.string
        }
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        view = stack
    }

    /// 시험용: 보이는 옛 내용
    private(set) var debugText = ""

    private func symbolButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                              target: self, action: action)
        button.isBordered = false
        button.toolTip = tip
        button.contentTintColor = TermAppearance.textSecondary
        return button
    }

    @objc private func previousPressed() { onPrevious?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func revertPressed() { onRevert?() }
    @objc private func copyPressed() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(oldLines.map { $0 + "\n" }.joined(), forType: .string)
    }

    /// 글 전체에 문법 색을 입힌 것(작은 글 — 팝오버·짧은 미리보기용)
    static func coloredText(_ text: String, language: SyntaxLanguage?) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: EditorStyle.textAttributes)
        let string = text as NSString
        guard let language, string.length > 0, string.length <= EditorDocument.highlightLimit else { return result }
        var buffer = [unichar](repeating: 0, count: string.length)
        buffer.withUnsafeMutableBufferPointer { string.getCharacters($0.baseAddress!, range: NSRange(location: 0, length: string.length)) }
        let scanner = SyntaxScanner(language)
        buffer.withUnsafeBufferPointer { pointer in
            _ = scanner.scan(pointer, base: 0, state: .normal) { token in
                let range = NSIntersectionRange(token.range, NSRange(location: 0, length: string.length))
                if range.length > 0 { result.addAttribute(.foregroundColor, value: EditorStyle.color(token.kind), range: range) }
            }
        }
        return result
    }
}

// MARK: - 변경 전 파일 전체(읽기 전용)

/// 기준(HEAD) 글 전체를 편집기 모양으로(줄 번호·문법 색). 지운 줄은 빨강, 바뀐 줄은 파랑 바탕·막대,
/// 지금 글에 넣은 자리는 초록 삼각형. 표시는 문서의 변경을 기준 쪽으로 뒤집어 그린다(편집하면 따라 바뀐다).
final class EditorBaseView: NSView {
    let bytes: [UInt8]
    private(set) var textView: EditorTextView!
    private var scroll: NSScrollView!
    private(set) var gutter: EditorGutterView!
    private let storage: NSTextStorage
    private let layoutManager = NSLayoutManager()
    private let container: NSTextContainer
    private(set) var lines: LineIndex
    private var highlighter: EditorHighlighter?
    private let marks: () -> [LineChange]
    /// 처음 둔 커서 줄(돌아갈 때 사용자가 옮겼는지 본다)
    private var initialLine = 0

    init(bytes: [UInt8], language: SyntaxLanguage?, marks: @escaping () -> [LineChange], frame: NSRect) {
        self.bytes = bytes
        self.marks = marks
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        storage = NSTextStorage(string: text, attributes: EditorStyle.textAttributes)
        lines = LineIndex(storage.string as NSString)
        let size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        container = NSTextContainer(size: size)
        super.init(frame: frame)
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.backgroundLayoutEnabled = false
        storage.addLayoutManager(layoutManager)
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 4
        layoutManager.addTextContainer(container)

        let scroll = NSScrollView(frame: bounds)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = EditorStyle.background
        scroll.scrollerStyle = .legacy
        let contentSize = scroll.contentSize
        let textView = EditorTextView(frame: NSRect(origin: .zero, size: contentSize), textContainer: container)
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = size
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width, .height]
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.configure()
        textView.isEditable = false
        textView.isSelectable = true
        textView.lineTint = { [weak self] rect in self?.drawTints(rect) }
        scroll.documentView = textView

        let gutter = EditorGutterView(textView: textView, lines: { [weak self] in self?.lines ?? LineIndex() }, marks: marks)
        for view in [gutter, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let gutterWidth = gutter.widthAnchor.constraint(equalToConstant: gutter.thickness)
        gutter.widthConstraint = gutterWidth
        NSLayoutConstraint.activate([
            gutter.topAnchor.constraint(equalTo: topAnchor),
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            gutterWidth,
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        self.scroll = scroll
        self.textView = textView
        self.gutter = gutter
        if let language, storage.length <= EditorDocument.highlightLimit {
            highlighter = EditorHighlighter(scanner: SyntaxScanner(language), storage: storage, layoutManager: layoutManager)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged),
                                               name: NSTextView.didChangeSelectionNotification, object: textView)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 그 줄로 커서를 두고 세로 가운데에 보인다(뷰를 붙인 뒤)
    func reveal(line: Int) {
        let target = min(max(line, 0), max(lines.lineCount - 1, 0))
        initialLine = target
        let location = min(lines.starts[target], storage.length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        DispatchQueue.main.async { [weak self] in
            guard let self, let rect = EditorGutterView.lineRect(target, lines: self.lines, in: self.textView) else { return }
            self.layoutSubtreeIfNeeded()
            let clip = self.scroll.contentView
            let visibleHeight = clip.bounds.height
            let maxY = max(self.textView.frame.height - visibleHeight, 0)
            clip.scroll(to: NSPoint(x: 0, y: min(max(rect.midY - visibleHeight / 2, 0), maxY)))
            self.scroll.reflectScrolledClipView(clip)
            self.scrolled()
        }
    }

    /// 커서 줄. 사용자가 처음 자리에서 옮겼을 때만 값이 있다.
    var movedCursorLine: Int? {
        let line = lines.line(containing: min(textView.selectedRange().location, storage.length))
        return line == initialLine ? nil : line
    }

    /// 문서 변경이 다시 계산됨
    func refreshMarks() {
        gutter.needsDisplay = true
        textView.needsDisplay = true
    }

    func fontChanged() {
        storage.beginEditing()
        storage.addAttributes([.font: EditorStyle.font, .paragraphStyle: EditorStyle.paragraph],
                              range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        textView.font = EditorStyle.font
        gutter.fontChanged()
        highlighter?.invalidateAll()
        scrolled()
    }

    /// 스크롤할 때마다(비교 창이 양쪽을 맞춘다)
    var onScroll: (() -> Void)?

    /// 맨 위에 보이는 줄
    var topLine: Int {
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = lines.line(containing: min(characters.location, storage.length))
        // 반쯤 가린 맨 위 줄은 건너뛴다
        if let rect = EditorGutterView.lineRect(line, lines: lines, in: textView), rect.midY < textView.visibleRect.minY,
           line + 1 < lines.lineCount { line += 1 }
        return line
    }

    /// 그 줄이 맨 위에 오게(커서는 그대로)
    func scroll(toTopLine line: Int) {
        let target = min(max(line, 0), max(lines.lineCount - 1, 0))
        guard let rect = EditorGutterView.lineRect(target, lines: lines, in: textView) else { return }
        let clip = scroll.contentView
        let maxY = max(textView.frame.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(rect.minY - textView.textContainerOrigin.y, 0), maxY)))
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        defer { onScroll?() }
        if let highlighter {
            let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
            highlighter.color(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        gutter.needsDisplay = true
    }

    @objc private func selectionChanged() {
        textView.needsDisplay = true
        gutter.needsDisplay = true
    }

    /// 지운 줄(빨강)·바뀐 줄(파랑) 바탕을 줄 폭 전체로
    private func drawTints(_ dirty: NSRect) {
        let width = max(textView.bounds.width, textView.visibleRect.maxX)
        // 보이는 줄만(멀리 있는 줄의 배치를 만들지 않게)
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let firstVisible = lines.line(containing: characters.location)
        let lastVisible = lines.line(containing: NSMaxRange(characters))
        for change in marks() where change.count > 0 {
            let first = max(change.start, firstVisible), last = min(change.start + change.count - 1, lastVisible)
            guard first <= last else { continue }
            let color: NSColor
            switch change.kind {
            case .added: color = EditorStyle.added.withAlphaComponent(0.14)
            case .modified: color = EditorStyle.modified.withAlphaComponent(0.14)
            case .deleted: color = EditorStyle.deleted.withAlphaComponent(0.14)
            }
            guard let top = EditorGutterView.lineRect(first, lines: lines, in: textView),
                  let bottom = EditorGutterView.lineRect(last, lines: lines, in: textView) else { continue }
            let rect = NSRect(x: 0, y: top.minY, width: width, height: bottom.maxY - top.minY)
            guard rect.intersects(dirty) else { continue }
            color.setFill()
            rect.intersection(dirty).fill(using: .sourceOver)
        }
    }
}
