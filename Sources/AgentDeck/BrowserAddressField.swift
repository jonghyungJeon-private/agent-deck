import AppKit

/// 브라우저 칸 머리 줄의 주소창. 보통은 지금 주소를 글처럼(가운데를 줄여) 보이고, 누르면(⌘L 도) 전체를 고른 채 편집한다.
/// Enter = 이동(onSubmit), Esc = 취소하고 원래 주소로(onCancel). 편집을 끝내면(다른 곳을 눌러도) 지금 주소로 돌아간다.
/// 편집하는 동안 들어온 새 주소는 덮어쓰지 않고 들고 있다가 끝나면 보인다.
final class BrowserAddressField: NSTextField, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// 편집 시작(true)·끝(false) — 머리 줄이 편집하는 동안 제목을 접어 주소창 자리를 넓힌다
    var onEditing: ((Bool) -> Void)?

    /// 지금 보는 페이지의 주소(편집하지 않을 때 보이는 글)
    var address = "" {
        didSet { if !isEditing { showAddress() } }
    }
    /// 편집하지 않을 때 글자 색(제목이 없으면 주소가 머리 줄의 이름이라 textPrimary)
    var idleColor = TermAppearance.textSecondary {
        didSet { if !isEditing { textColor = idleColor } }
    }
    var isEditing: Bool { currentEditor() != nil }

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        cell?.wraps = false
        focusRingType = .none
        delegate = self
        font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
        placeholderAttributedString = NSAttributedString(string: "주소 또는 검색어", attributes: [
            .font: font as Any, .foregroundColor: TermAppearance.textSecondary])
        setAccessibilityLabel("주소")
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showAddress()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func showAddress() {
        stringValue = address
        cell?.isScrollable = false
        lineBreakMode = .byTruncatingMiddle
        drawsBackground = false
        textColor = idleColor
        toolTip = address.isEmpty ? "주소를 넣거나 검색 (⌘L)" : address + "\n눌러서 주소 바꾸기 (⌘L)"
        invalidateIntrinsicContentSize()
    }

    /// 편집 중에는 머리 줄에 남는 자리를 다 쓴다(압축 저항이 낮아 남는 만큼으로 줄어든다). 아니면 글 너비만
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if isEditing {
            size.width = 4000
        } else {
            let text = stringValue.isEmpty ? (placeholderAttributedString?.string ?? "") : stringValue
            size.width = ceil((text as NSString).size(withAttributes: [.font: font as Any]).width) + 6
        }
        return size
    }

    /// 누르면 바로 전체를 고른다(주소를 통째로 바꾸기 쉽게) — 편집 중에 누르면 보통 글 칸처럼
    override func mouseDown(with event: NSEvent) {
        guard !isEditing else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        // 편집기(field editor)가 칸의 모양을 받아 가기 전에: 옆으로 흐르게, 글은 진하게, 바탕은 한 단계 밝게
        cell?.isScrollable = true
        lineBreakMode = .byClipping
        textColor = TermAppearance.textPrimary
        drawsBackground = true
        backgroundColor = TermAppearance.chromeRaised
        let ok = super.becomeFirstResponder()
        guard ok else { showAddress(); return false }
        currentEditor()?.selectAll(nil)
        invalidateIntrinsicContentSize()
        onEditing?(true)
        return true
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        showAddress()
        onEditing?(false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            guard !textView.hasMarkedText() else { return false } // 한글 조합 중 Enter 는 조합 확정
            onSubmit?(textView.string)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            textView.string = address
            onCancel?()
            return true
        default:
            return false
        }
    }
}
