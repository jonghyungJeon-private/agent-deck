import AppKit
import EditorCore
import TermLayout
import TermWire

/// 비교할 한쪽 글이 어디 있는지
enum GitRevision: Hashable {
    case head
    /// 스테이징된 내용(색인)
    case index
    /// 디스크의 지금 파일
    case worktree
    case commit(String)
    /// 그 커밋의 부모(첫 부모). 첫 커밋이면 없음.
    case parent(String)
    /// 없음(새 파일의 왼쪽·지운 파일의 오른쪽)
    case none

    var label: String {
        switch self {
        case .head: return "HEAD"
        case .index: return "스테이징"
        case .worktree: return "작업 트리"
        case .commit(let hash): return String(hash.prefix(8))
        case .parent(let hash): return String(hash.prefix(8)) + "^"
        case .none: return "없음"
        }
    }
}

/// 비교 창 하나가 보이는 것: 저장소·파일·두 쪽
struct GitDiffRequest: Hashable {
    var root: String
    /// 오른쪽 경로(저장소 기준)
    var path: String
    /// 왼쪽 경로(이름 바꿈이면 옛 경로)
    var leftPath: String
    var left: GitRevision
    var right: GitRevision
    /// 창 제목 끝에 붙일 말(커밋 제목 등)
    var note: String?
}

/// 비교에 쓸 한쪽 글
enum GitDiffContent: Equatable {
    case text([UInt8])
    case missing
    case binary
    case tooLarge(Int)
    case failed

    var bytes: [UInt8]? {
        switch self {
        case .text(let bytes): return bytes
        case .missing: return []
        default: return nil
        }
    }
}

enum GitDiffLoader {
    /// 백그라운드에서만
    static func load(_ revision: GitRevision, root: String, path: String) -> GitDiffContent {
        let data: Data
        switch revision {
        case .none:
            return .missing
        case .worktree:
            let full = (root as NSString).appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: full) else { return .missing }
            guard let read = FileManager.default.contents(atPath: full) else { return .failed }
            data = read
        case .head, .index, .commit, .parent:
            let spec: String
            switch revision {
            case .head: spec = "HEAD:" + path
            case .index: spec = ":" + path
            case .commit(let hash): spec = hash + ":" + path
            case .parent(let hash): spec = hash + "^:" + path
            default: spec = ""
            }
            guard let result = GitRunner.run(["-C", root, "show", spec], limit: LineDiff.maxBytes + 1) else { return .failed }
            guard result.status == 0 || result.output.count > LineDiff.maxBytes else { return .missing }
            data = result.output
        }
        if data.count > LineDiff.maxBytes { return .tooLarge(data.count) }
        if data.prefix(8192).contains(0) { return .binary }
        return .text(Array(data))
    }
}

/// 파일 하나의 두 판을 좌우로(읽기 전용). 바뀐 곳은 양쪽에 같은 색(왼쪽 지움 빨강·오른쪽 추가 초록·바뀜 파랑),
/// 스크롤은 서로 맞춰 움직인다. 같은 비교를 다시 열면 그 창을 앞으로.
final class GitDiffWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [GitDiffRequest: GitDiffWindowController] = [:]

    /// 비교 창을 연다(같은 비교면 그 창을 앞으로)
    @discardableResult
    static func show(_ request: GitDiffRequest) -> GitDiffWindowController {
        if let existing = open[request] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let controller = GitDiffWindowController(request: request)
        open[request] = controller
        controller.showWindow(nil)
        if !AgentDeckEnv.isOn("NO_ACTIVATE", in: ProcessInfo.processInfo.environment) {
            controller.window?.makeKeyAndOrderFront(nil)
        } else {
            controller.window?.orderFront(nil)
        }
        controller.load()
        return controller
    }

    /// 시험용: 열린 비교 창들
    static var openWindows: [GitDiffWindowController] { Array(open.values) }

    let request: GitDiffRequest
    private let body = NSView()
    private let leftLabel = NSTextField(labelWithString: "")
    private let rightLabel = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "불러오는 중…")
    private let previous = NSButton()
    private let next = NSButton()
    private var leftView: EditorBaseView?
    private var rightView: EditorBaseView?
    private var notice: NSTextField?
    private(set) var changes: [LineChange] = []
    private var current = -1
    private var syncing = false

    init(request: GitDiffRequest) {
        self.request = request
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 360)
        window.backgroundColor = TermAppearance.chrome
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        let name = (request.path as NSString).lastPathComponent
        window.title = "\(name) — \(request.left.label) ↔ \(request.right.label)" + (request.note.map { " · " + $0 } ?? "")
        window.representedURL = URL(fileURLWithPath: (request.root as NSString).appendingPathComponent(request.path))
        window.setFrameAutosaveName("AgentDeckGitDiff")
        if !window.setFrameUsingName(window.frameAutosaveName) { window.center() }
        // 겹쳐 열면 조금씩 비켜서
        if let front = Self.open.values.compactMap({ $0.window }).first(where: { $0.isVisible }) {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
        }
        buildChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        Self.open[request] = nil
    }

    private func buildChrome() {
        guard let content = window?.contentView else { return }
        let bar = BackgroundView()
        bar.color = TermAppearance.chrome
        for label in [leftLabel, rightLabel, summary] {
            label.font = TermAppearance.scaledUIFont(TypeSize.secondary)
            label.textColor = TermAppearance.textSecondary
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        leftLabel.stringValue = Self.sideTitle(request.left, path: request.leftPath)
        rightLabel.stringValue = Self.sideTitle(request.right, path: request.path)
        leftLabel.toolTip = leftLabel.stringValue
        rightLabel.toolTip = rightLabel.stringValue
        summary.alignment = .right
        for (button, symbol, tip) in [(previous, "chevron.up", "이전 변경"), (next, "chevron.down", "다음 변경")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            button.isBordered = false
            button.toolTip = tip
            button.contentTintColor = TermAppearance.textSecondary
            button.target = self
            button.isEnabled = false
        }
        previous.action = #selector(previousPressed)
        next.action = #selector(nextPressed)
        for view in [leftLabel, rightLabel, summary, previous, next] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }
        body.wantsLayer = true
        for view in [bar, body] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let pad = TermAppearance.scaled(Space.md)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: TermAppearance.scaled(30)),
            leftLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: pad),
            leftLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            leftLabel.trailingAnchor.constraint(lessThanOrEqualTo: bar.centerXAnchor, constant: -pad),
            rightLabel.leadingAnchor.constraint(equalTo: bar.centerXAnchor, constant: pad),
            rightLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            summary.leadingAnchor.constraint(greaterThanOrEqualTo: rightLabel.trailingAnchor, constant: pad),
            summary.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            previous.leadingAnchor.constraint(equalTo: summary.trailingAnchor, constant: 8),
            previous.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            next.leadingAnchor.constraint(equalTo: previous.trailingAnchor, constant: 2),
            next.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            next.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            body.topAnchor.constraint(equalTo: bar.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        summary.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    static func sideTitle(_ revision: GitRevision, path: String) -> String {
        revision == .none ? "(없음)" : "\(revision.label) · \(path)"
    }

    private func load() {
        let request = self.request
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let left = GitDiffLoader.load(request.left, root: request.root, path: request.leftPath)
            let right = GitDiffLoader.load(request.right, root: request.root, path: request.path)
            var changes: [LineChange] = []
            if let old = left.bytes, let new = right.bytes {
                let ids = LineDiff.intern(LineDiff.lines(old), LineDiff.lines(new))
                changes = LineDiff.changes(old: ids.old, new: ids.new)
            }
            DispatchQueue.main.async { self?.show(left: left, right: right, changes: changes) }
        }
    }

    private func show(left: GitDiffContent, right: GitDiffContent, changes: [LineChange]) {
        guard let oldBytes = left.bytes, let newBytes = right.bytes else {
            let reason: String
            switch [left, right].first(where: { $0.bytes == nil }) {
            case .binary?: reason = "바이너리 파일이라 비교하지 않습니다."
            case .tooLarge(let size)?: reason = "파일이 너무 커서 비교하지 않습니다 (\(EditorDocument.megabytes(size)), 한도 \(EditorDocument.megabytes(LineDiff.maxBytes)))."
            default: reason = "파일을 읽지 못했습니다."
            }
            summary.stringValue = ""
            let label = NSTextField(wrappingLabelWithString: reason)
            label.alignment = .center
            label.textColor = TermAppearance.textSecondary
            label.font = TermAppearance.scaledUIFont(TypeSize.row)
            label.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: body.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: body.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -40),
            ])
            notice = label
            return
        }
        self.changes = changes
        let language = SyntaxLanguage.detect(path: request.path)
        let leftView = EditorBaseView(bytes: oldBytes, language: language, marks: { changes.map(\.mirrored) }, frame: body.bounds)
        let rightView = EditorBaseView(bytes: newBytes, language: language, marks: { changes }, frame: body.bounds)
        let divider = BackgroundView()
        divider.color = TermAppearance.border
        for view in [leftView, divider, rightView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            leftView.topAnchor.constraint(equalTo: body.topAnchor),
            leftView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            leftView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            divider.topAnchor.constraint(equalTo: body.topAnchor),
            divider.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leftView.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            rightView.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            rightView.topAnchor.constraint(equalTo: body.topAnchor),
            rightView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            rightView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rightView.widthAnchor.constraint(equalTo: leftView.widthAnchor),
        ])
        self.leftView = leftView
        self.rightView = rightView
        leftView.onScroll = { [weak self] in self?.sync(from: true) }
        rightView.onScroll = { [weak self] in self?.sync(from: false) }
        let added = changes.reduce(0) { $0 + ($1.kind == .deleted ? 0 : $1.count) }
        let removed = changes.reduce(0) { $0 + ($1.kind == .added ? 0 : $1.oldCount) }
        summary.stringValue = changes.isEmpty ? "같음" : "변경 \(changes.count)곳 · +\(added) −\(removed)"
        previous.isEnabled = !changes.isEmpty
        next.isEnabled = !changes.isEmpty
        window?.makeFirstResponder(rightView.textView)
        if !changes.isEmpty { DispatchQueue.main.async { [weak self] in self?.go(to: 0) } }
    }

    /// 한쪽을 스크롤하면 다른 쪽을 같은 자리(덩어리 안이면 그 덩어리 첫 줄)로
    private func sync(from left: Bool) {
        guard !syncing, let leftView, let rightView else { return }
        syncing = true
        defer { syncing = false }
        if left {
            rightView.scroll(toTopLine: LineDiff.newLine(forOld: leftView.topLine, changes: changes))
        } else {
            leftView.scroll(toTopLine: LineDiff.oldLine(forNew: rightView.topLine, changes: changes))
        }
    }

    /// 덩어리로 이동(오른쪽을 가운데로, 왼쪽은 따라온다)
    func go(to index: Int) {
        guard !changes.isEmpty, let leftView, let rightView else { return }
        current = (index + changes.count) % changes.count
        let change = changes[current]
        syncing = true
        rightView.reveal(line: change.start)
        leftView.reveal(line: change.oldStart)
        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.async { self?.syncing = false }
        }
        summary.stringValue = "변경 \(current + 1)/\(changes.count)"
    }

    @objc private func previousPressed() { go(to: current - 1) }
    @objc private func nextPressed() { go(to: current + 1) }

    /// 시험용
    var debugSummary: String {
        "diff title=\(window?.title.debugDescription ?? "-") summary=\(summary.stringValue.debugDescription) "
            + "changes=\(changes.count) left=\(leftView?.lines.lineCount ?? -1) right=\(rightView?.lines.lineCount ?? -1) "
            + "leftTop=\(leftView?.topLine ?? -1) rightTop=\(rightView?.topLine ?? -1) notice=\(notice?.stringValue.debugDescription ?? "-")"
    }

    /// 시험용: 창 내용 그림
    func debugSnap(_ path: String) {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
