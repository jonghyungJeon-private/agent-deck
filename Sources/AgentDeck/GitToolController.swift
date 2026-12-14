import AppKit
import Combine
import EditorCore
import TermLayout
import TermWire

/// git 탭의 줄 하나(목록이 다시 와도 펼침을 이어 가도록 id 로 찾는다)
final class GitNode {
    enum Kind {
        case group(Group)
        case section(GitChangeSection, count: Int)
        case change(GitChangeSection, GitChange, LineCounts?)
        case commit(GitCommit)
        case commitFile(GitCommit, GitCommitFile, LineCounts?)
        case message(String)
    }

    enum Group: String { case changes, history }

    let id: String
    let kind: Kind
    /// nil = 아직 안 읽음(커밋 펼칠 때 읽는다)
    var children: [GitNode]?
    /// 묶음 줄에 적는 수
    var count = 0

    init(id: String, kind: Kind, children: [GitNode]? = []) {
        self.id = id
        self.kind = kind
        self.children = children
    }

    var isExpandable: Bool {
        switch kind {
        case .group, .section, .commit: return true
        default: return false
        }
    }
}

/// 한 번 읽은 저장소 상태
struct GitRepoState {
    var branch: String?
    var ahead: Int?
    var behind: Int?
    var changes: [GitChange] = []
    var staged: [String: LineCounts] = [:]
    var unstaged: [String: LineCounts] = [:]
    var commits: [GitCommit] = []
}

/// git 도구(보기 전용): 포커스 화면의 저장소 — 위에 바뀐 파일(충돌·스테이징됨·바뀜·새 파일), 아래에 커밋 이력.
/// 파일을 두 번 누르거나 Enter = 비교 창(좌우), 커밋을 펼치면 그 커밋의 파일. 보이는 동안만 FSEvents 로 바뀔 때 다시 읽는다.
final class GitToolController: NSViewController, ToolContent, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    static let historyLimit = 200

    let model: TermModel
    /// 편집기로 열기
    var onOpenFile: ((String) -> Void)?
    /// 머리 줄 오른쪽 클릭 메뉴(옮기기·숨기기)
    var dockMenu: (() -> NSMenu)?

    private let header = GitHeaderView()
    private let outline = FilesOutlineView()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private let watcher = FilesWatcher()
    private var roots: [GitNode] = []
    private var expanded: Set<String> = ["g:changes", "g:history",
                                         "s:conflicted", "s:staged", "s:unstaged", "s:untracked"]
    /// 펼친 커밋의 파일(커밋은 바뀌지 않으므로 다시 읽지 않는다)
    private var commitFiles: [String: [GitNode]] = [:]
    private(set) var root: String?
    private(set) var state = GitRepoState()
    private var toolVisible = false
    private var generation = 0
    private var loading = false
    private var reloadPending = false
    private var subscriptions: Set<AnyCancellable> = []
    private let io = DispatchQueue(label: "AgentDeck.git.io", qos: .userInitiated)

    init(model: TermModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        watcher.onStatus = { [weak self] _ in self?.refresh() }
        Publishers.CombineLatest(model.$workspace, model.$rows)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRoot() }
            .store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = BackgroundView(frame: NSRect(x: 0, y: 0, width: 260, height: 600))
        root.color = TermAppearance.chrome
        header.menuProvider = { [weak self] in self?.dockMenu?() }
        header.onRefresh = { [weak self] in self?.refresh() }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.backgroundColor = TermAppearance.chrome
        outline.rowHeight = TermAppearance.scaled(22)
        outline.indentationPerLevel = TermAppearance.scaled(10)
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onEnter = { [weak self] in self?.openSelected() }
        outline.onEscape = { [weak self] in self?.view.window?.makeFirstResponder(nil) }
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = TermAppearance.chrome
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay

        empty.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
        empty.textColor = TermAppearance.textSecondary
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        empty.lineBreakMode = .byWordWrapping

        for view in [header, scroll, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: TerminalHostController.tabBarHeight),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: -40),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        view = root
    }

    // MARK: - 보임·숨김

    func setToolVisible(_ visible: Bool) {
        guard visible != toolVisible else { return }
        toolVisible = visible
        if visible {
            updateRoot(force: true)
        } else {
            watcher.stop()
            generation += 1
            loading = false
            root = nil
            state = GitRepoState()
            roots = []
            if isViewLoaded { outline.reloadData() }
        }
    }

    func scaleChanged() {
        guard isViewLoaded else { return }
        outline.rowHeight = TermAppearance.scaled(22)
        outline.indentationPerLevel = TermAppearance.scaled(10)
        header.applyScale()
        outline.reloadData()
        restoreExpansion()
    }

    func focusList() {
        view.window?.makeFirstResponder(outline)
        if outline.selectedRow < 0, outline.numberOfRows > 0 { outline.selectRowIndexes([0], byExtendingSelection: false) }
    }

    // MARK: - 루트

    private func updateRoot(force: Bool = false) {
        guard toolVisible, isViewLoaded else { return }
        let target: FilesRoot?
        if let id = model.selectedId, let path = model.workspace.editors[id]?.path {
            target = FilesRoot.editor(file: path, current: root.map { FilesRoot(path: $0, isGit: true) }, locate: GitWorktrees.locate)
        } else {
            if !force, root != nil, model.selectedId != nil, model.focusedRow == nil { return }
            target = model.focusedRow.map { FilesRoot.folder($0.cwd, git: $0.git) }
        }
        let path = target?.isGit == true ? target?.path : nil
        guard force || path != root else { return }
        watcher.stop()
        generation += 1
        loading = false
        root = path
        state = GitRepoState()
        commitFiles = [:]
        rebuild()
        guard let path else {
            header.update(name: nil, branch: nil, ahead: nil, behind: nil)
            showEmpty(target == nil ? "열린 세션이 없습니다.\n세션을 고르면 그 저장소의 git 정보가 보입니다." : "git 저장소가 아닙니다.")
            return
        }
        header.update(name: (path as NSString).lastPathComponent, branch: nil, ahead: nil, behind: nil)
        showEmpty(nil)
        watcher.start(root: path, isGit: true) // 첫 상태가 오면 refresh
    }

    private func showEmpty(_ text: String?) {
        empty.stringValue = text ?? ""
        empty.isHidden = text == nil
        scroll.isHidden = text != nil
    }

    // MARK: - 읽기

    /// 저장소 상태를 다시 읽는다(백그라운드). 읽는 중이면 끝난 뒤 한 번 더.
    func refresh() {
        guard let root else { return }
        if loading { reloadPending = true; return }
        loading = true
        let generation = self.generation
        io.async { [weak self] in
            let state = Self.read(root: root)
            DispatchQueue.main.async {
                guard let self, generation == self.generation else { return }
                self.loading = false
                self.apply(state)
                if self.reloadPending {
                    self.reloadPending = false
                    self.refresh()
                }
            }
        }
    }

    static func read(root: String) -> GitRepoState {
        var state = GitRepoState()
        state.branch = GitWorktrees.branch(worktreeRoot: root)
        if let result = GitRunner.run(["-C", root, "rev-list", "--left-right", "--count", "HEAD...@{upstream}"]), result.status == 0,
           let counts = GitOutput.aheadBehind(result.output) {
            state.ahead = counts.ahead
            state.behind = counts.behind
        }
        if let result = GitRunner.run(["-C", root, "status", "--porcelain=v1", "-z", "--untracked-files=normal"]), result.status == 0 {
            state.changes = GitOutput.changes(result.output)
        }
        if !state.changes.isEmpty {
            if let result = GitRunner.run(["-C", root, "diff", "--numstat", "-z", "-M"]), result.status == 0 {
                state.unstaged = GitOutput.numstat(result.output)
            }
            if state.changes.contains(where: \.isStaged),
               let result = GitRunner.run(["-C", root, "diff", "--cached", "--numstat", "-z", "-M"]), result.status == 0 {
                state.staged = GitOutput.numstat(result.output)
            }
        }
        if let result = GitRunner.run(["-C", root, "log", "-n", "\(historyLimit)", "--format=" + GitOutput.logFormat],
                                      limit: 4 << 20), result.status == 0 {
            state.commits = GitOutput.commits(result.output)
        }
        return state
    }

    private func apply(_ state: GitRepoState) {
        self.state = state
        header.update(name: root.map { ($0 as NSString).lastPathComponent }, branch: state.branch, ahead: state.ahead, behind: state.behind)
        rebuild()
    }

    /// 줄 나무를 다시 만들고 펼침·고른 줄·스크롤을 잇는다
    private func rebuild() {
        guard isViewLoaded else { return }
        let selectedIds = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? GitNode)?.id }
        let top = scroll.contentView.bounds.origin
        roots = makeTree()
        outline.reloadData()
        restoreExpansion()
        let rows = selectedIds.compactMap { id in (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? GitNode)?.id == id } }
        outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        scroll.contentView.scroll(to: top)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func makeTree() -> [GitNode] {
        guard root != nil else { return [] }
        let sections = GitOutput.sections(state.changes)
        var changeChildren = sections.map { entry -> GitNode in
            let files = entry.changes.map { change -> GitNode in
                let counts = entry.section == .staged ? state.staged[change.path] : state.unstaged[change.path]
                return GitNode(id: "c:\(entry.section.rawValue):\(change.path)", kind: .change(entry.section, change, counts))
            }
            return GitNode(id: "s:\(entry.section.rawValue)", kind: .section(entry.section, count: entry.changes.count), children: files)
        }
        if changeChildren.isEmpty { changeChildren = [GitNode(id: "m:clean", kind: .message("바뀐 파일이 없습니다"))] }
        let changeCount = Set(state.changes.map(\.path)).count
        let commits = state.commits.map { commit in
            GitNode(id: "h:" + commit.hash, kind: .commit(commit), children: commitFiles[commit.hash])
        }
        return [
            GitNode(id: "g:changes", kind: .group(.changes), children: changeChildren),
            GitNode(id: "g:history", kind: .group(.history),
                    children: commits.isEmpty ? [GitNode(id: "m:nolog", kind: .message("커밋이 없습니다"))] : commits),
        ].map { node in
            if case .group(.changes) = node.kind { node.count = changeCount } else { node.count = state.commits.count }
            return node
        }
    }

    private func restoreExpansion() {
        func walk(_ nodes: [GitNode]) {
            for node in nodes where node.isExpandable && expanded.contains(node.id) {
                outline.expandItem(node)
                if let children = node.children { walk(children) }
            }
        }
        restoring = true
        walk(roots)
        restoring = false
    }

    private var restoring = false

    /// 커밋을 펼치면 그 커밋의 파일을 읽는다
    private func loadCommitFiles(_ node: GitNode, _ commit: GitCommit) {
        guard let root, node.children == nil else { return }
        node.children = [GitNode(id: "m:loading:" + commit.hash, kind: .message("불러오는 중…"))]
        let generation = self.generation
        io.async { [weak self] in
            var files: [GitCommitFile] = []
            var counts: [String: LineCounts] = [:]
            if let result = GitRunner.run(["-C", root, "diff-tree", "-r", "-z", "-M", "--root", "--no-commit-id", "--name-status", commit.hash]),
               result.status == 0 {
                files = GitOutput.commitFiles(result.output)
            }
            if let result = GitRunner.run(["-C", root, "diff-tree", "-r", "-z", "-M", "--root", "--no-commit-id", "--numstat", commit.hash]),
               result.status == 0 {
                counts = GitOutput.numstat(result.output)
            }
            DispatchQueue.main.async {
                guard let self, generation == self.generation else { return }
                var children = files.map { file in
                    GitNode(id: "f:\(commit.hash):\(file.path)", kind: .commitFile(commit, file, counts[file.path]))
                }
                if children.isEmpty { children = [GitNode(id: "m:empty:" + commit.hash, kind: .message("바뀐 파일 없음(병합 커밋일 수 있습니다)"))] }
                self.commitFiles[commit.hash] = children
                node.children = children
                self.outline.reloadItem(node, reloadChildren: true)
                if self.expanded.contains(node.id) { self.outline.expandItem(node) }
            }
        }
    }

    // MARK: - 열기

    /// 그 줄의 비교(파일 줄만)
    func diffRequest(for node: GitNode) -> GitDiffRequest? {
        guard let root else { return nil }
        switch node.kind {
        case .change(let section, let change, _):
            let leftPath = change.origPath ?? change.path
            switch section {
            case .staged:
                return GitDiffRequest(root: root, path: change.path, leftPath: leftPath, left: .head, right: .index, note: nil)
            case .unstaged:
                return GitDiffRequest(root: root, path: change.path, leftPath: change.path, left: .index, right: .worktree, note: nil)
            case .untracked:
                return GitDiffRequest(root: root, path: change.path, leftPath: change.path, left: .none, right: .worktree, note: nil)
            case .conflicted:
                return GitDiffRequest(root: root, path: change.path, leftPath: leftPath, left: .head, right: .worktree, note: nil)
            }
        case .commitFile(let commit, let file, _):
            return GitDiffRequest(root: root, path: file.path, leftPath: file.origPath ?? file.path,
                                  left: file.status == "A" ? .none : .parent(commit.hash),
                                  right: file.status == "D" ? .none : .commit(commit.hash), note: commit.subject)
        default:
            return nil
        }
    }

    @objc private func doubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? GitNode else { return }
        open(node)
    }

    private func openSelected() {
        for row in outline.selectedRowIndexes {
            if let node = outline.item(atRow: row) as? GitNode { open(node) }
        }
    }

    private func open(_ node: GitNode) {
        if let request = diffRequest(for: node) {
            GitDiffWindowController.show(request)
        } else if node.isExpandable {
            if outline.isItemExpanded(node) { outline.animateExpansion { $0.collapseItem(node) } } else { outline.animateExpansion { $0.expandItem(node) } }
        }
    }

    private func absolutePath(_ node: GitNode) -> String? {
        guard let root else { return nil }
        switch node.kind {
        case .change(_, let change, _): return (root as NSString).appendingPathComponent(change.path)
        case .commitFile(_, let file, _): return (root as NSString).appendingPathComponent(file.path)
        default: return nil
        }
    }

    // MARK: - 오른쪽 클릭

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? GitNode else { return }
        if let request = diffRequest(for: node) {
            menu.addItem(ClosureMenuItem(title: "비교 창 열기") { GitDiffWindowController.show(request) })
        }
        if let path = absolutePath(node) {
            let item = ClosureMenuItem(title: "편집기로 열기") { [weak self] in self?.onOpenFile?(path) }
            item.isEnabled = FileManager.default.fileExists(atPath: path)
            menu.addItem(item)
            menu.addItem(ClosureMenuItem(title: "경로 복사") { Self.copy(path) })
        }
        if case .commit(let commit) = node.kind {
            menu.addItem(ClosureMenuItem(title: "커밋 해시 복사") { Self.copy(commit.hash) })
            menu.addItem(ClosureMenuItem(title: "커밋 제목 복사") { Self.copy(commit.subject) })
        }
        if case .commitFile(let commit, _, _) = node.kind {
            menu.addItem(ClosureMenuItem(title: "커밋 해시 복사") { Self.copy(commit.hash) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "새로 고침") { [weak self] in self?.refresh() })
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - NSOutlineView

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? GitNode else { return roots.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? GitNode else { return roots[index] }
        return node.children?[index] ?? roots[0]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? GitNode)?.isExpandable ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        outlineView.makeView(withIdentifier: FileRowView.identifier, owner: nil) as? FileRowView ?? FileRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let node = item as? GitNode else { return false }
        if !restoring { expanded.insert(node.id) }
        if case .commit(let commit) = node.kind, node.children == nil { loadCommitFiles(node, commit) }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        if let node = item as? GitNode, !restoring { expanded.remove(node.id) }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? GitNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: GitCellView.identifier, owner: nil) as? GitCellView ?? GitCellView()
        cell.configure(node)
        return cell
    }

    // MARK: - 시험용

    var debugSummary: String {
        var lines = ["gittool root=\(root ?? "-") branch=\(state.branch ?? "-") ahead=\(state.ahead.map(String.init) ?? "-") "
            + "behind=\(state.behind.map(String.init) ?? "-") changes=\(state.changes.count) commits=\(state.commits.count) rows=\(outline.numberOfRows)"]
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? GitNode else { continue }
            lines.append("  \(row) " + String(repeating: " ", count: outline.level(forRow: row) * 2) + GitCellView.text(node))
        }
        return lines.joined(separator: "\n")
    }

    /// git-open <줄 번호>: 두 번 누르기와 같다(파일이면 비교 창, 묶음·커밋이면 펴고 접기)
    func debugOpen(row: Int) {
        guard row >= 0, row < outline.numberOfRows, let node = outline.item(atRow: row) as? GitNode else { return }
        open(node)
    }
}

/// git 탭의 한 줄: [상태 글자] 이름 · 흐린 덧말 …… 오른쪽 글(+3 −1 / 해시 · 시간)
final class GitCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("GitCell")
    private let badge = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private var badgeWidth: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        badge.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingHead
        detail.textColor = TermAppearance.textSecondary
        trailing.alignment = .right
        for view in [badge, label, detail, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        label.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(300), for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        badgeWidth = badge.widthAnchor.constraint(equalToConstant: 14)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeWidth,
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: detail.trailingAnchor, constant: 6),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }

    static func color(_ letter: Character) -> NSColor {
        switch letter {
        case "A", "U", "?": return FileStatusColors.added
        case "D": return EditorStyle.deleted
        case "!": return FileStatusColors.conflicted
        default: return FileStatusColors.modified
        }
    }

    /// 시험용 한 줄 글
    static func text(_ node: GitNode) -> String {
        switch node.kind {
        case .group(let group): return (group == .changes ? "변경 사항" : "이력") + " \(node.count)"
        case .section(let section, let count): return "\(section.title) \(count)"
        case .change(let section, let change, let counts):
            return "[\(section.letter(change))] \(change.path)" + (countsText(counts).map { " " + $0 } ?? "")
        case .commit(let commit): return "\(commit.short) \(commit.subject)"
        case .commitFile(_, let file, let counts): return "[\(file.status)] \(file.path)" + (countsText(counts).map { " " + $0 } ?? "")
        case .message(let text): return "(\(text))"
        }
    }

    static func countsText(_ counts: LineCounts?) -> String? {
        guard let counts else { return nil }
        guard let added = counts.added, let deleted = counts.deleted else { return "바이너리" }
        return added == 0 && deleted == 0 ? nil : "+\(added) −\(deleted)"
    }

    private func countsString(_ counts: LineCounts?) -> NSAttributedString {
        let font = TermAppearance.scaledUIFont(TypeSize.caption)
        guard let counts else { return NSAttributedString() }
        guard let added = counts.added, let deleted = counts.deleted else {
            return NSAttributedString(string: "바이너리", attributes: [.font: font, .foregroundColor: TermAppearance.textSecondary])
        }
        let result = NSMutableAttributedString()
        if added > 0 { result.append(NSAttributedString(string: "+\(added)", attributes: [.font: font, .foregroundColor: FileStatusColors.added])) }
        if deleted > 0 {
            if result.length > 0 { result.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            result.append(NSAttributedString(string: "−\(deleted)", attributes: [.font: font, .foregroundColor: EditorStyle.deleted]))
        }
        return result
    }

    func configure(_ node: GitNode) {
        let rowFont = TermAppearance.scaledUIFont(TypeSize.row)
        let small = TermAppearance.scaledUIFont(TypeSize.caption)
        label.font = rowFont
        detail.font = small
        badge.font = TermAppearance.scaledUIFont(TypeSize.caption, bold: true)
        badgeWidth.constant = TermAppearance.scaled(14)
        label.textColor = TermAppearance.textPrimary
        badge.stringValue = ""
        detail.stringValue = ""
        trailing.attributedStringValue = NSAttributedString()
        toolTip = nil
        switch node.kind {
        case .group(let group):
            label.font = TermAppearance.scaledUIFont(TypeSize.caption, bold: true)
            label.textColor = TermAppearance.textSecondary
            label.stringValue = group == .changes ? "변경 사항" : "이력"
            trailing.attributedStringValue = NSAttributedString(string: node.count > 0 ? "\(node.count)" : "",
                                                                attributes: [.font: small, .foregroundColor: TermAppearance.textSecondary])
        case .section(let section, let count):
            label.font = small
            label.textColor = TermAppearance.textSecondary
            label.stringValue = section.title
            trailing.attributedStringValue = NSAttributedString(string: "\(count)", attributes: [.font: small, .foregroundColor: TermAppearance.textSecondary])
        case .change(let section, let change, let counts):
            let letter = section.letter(change)
            badge.stringValue = String(letter)
            badge.textColor = Self.color(letter)
            label.stringValue = (change.path as NSString).lastPathComponent
            label.textColor = letter == "D" ? TermAppearance.textSecondary : TermAppearance.textPrimary
            let folder = (change.path as NSString).deletingLastPathComponent
            detail.stringValue = change.origPath.map { "← " + $0 } ?? folder
            trailing.attributedStringValue = countsString(counts)
            toolTip = change.path + (change.origPath.map { "\n이전 이름: " + $0 } ?? "") + "\n두 번 눌러 비교"
        case .commit(let commit):
            label.stringValue = commit.subject
            let refs = commit.refs.first.map { "  " + $0.replacingOccurrences(of: "HEAD -> ", with: "") } ?? ""
            trailing.attributedStringValue = NSAttributedString(string: "\(commit.short) · \(RelativeTime.short(commit.date))",
                                                                attributes: [.font: small, .foregroundColor: TermAppearance.textSecondary])
            detail.stringValue = refs.trimmingCharacters(in: .whitespaces)
            detail.textColor = TermAppearance.accent
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            toolTip = "\(commit.subject)\n\(commit.hash)\n\(commit.author) · \(formatter.string(from: commit.date))"
                + (commit.refs.isEmpty ? "" : "\n" + commit.refs.joined(separator: ", "))
            return
        case .commitFile(_, let file, let counts):
            badge.stringValue = String(file.status)
            badge.textColor = Self.color(file.status)
            label.stringValue = (file.path as NSString).lastPathComponent
            label.textColor = file.status == "D" ? TermAppearance.textSecondary : TermAppearance.textPrimary
            detail.stringValue = file.origPath.map { "← " + $0 } ?? (file.path as NSString).deletingLastPathComponent
            trailing.attributedStringValue = countsString(counts)
            toolTip = file.path + "\n두 번 눌러 비교"
        case .message(let text):
            label.font = small
            label.textColor = TermAppearance.textSecondary
            label.stringValue = text
        }
        detail.textColor = TermAppearance.textSecondary
    }
}

/// git 머리 줄: 저장소 이름 · ⎇ 브랜치 ↑올릴 ↓받을, 오른쪽에 새로 고침. 오른쪽 클릭 = 옮기기·숨기기.
final class GitHeaderView: NSView {
    var onRefresh: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    private let title = NSTextField(labelWithString: "git")
    private let branch = NSTextField(labelWithString: "")
    private let refresh = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.textColor = TermAppearance.textPrimary
        title.lineBreakMode = .byTruncatingMiddle
        branch.textColor = TermAppearance.textSecondary
        branch.lineBreakMode = .byTruncatingTail
        refresh.isBordered = false
        refresh.contentTintColor = TermAppearance.textSecondary
        refresh.toolTip = "새로 고침"
        refresh.target = self
        refresh.action = #selector(refreshClicked)
        for view in [title, branch, refresh] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(300), for: .horizontal)
        branch.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: TermAppearance.scaled(Space.md)),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            branch.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: TermAppearance.scaled(Space.sm)),
            branch.centerYAnchor.constraint(equalTo: centerYAnchor),
            refresh.leadingAnchor.constraint(greaterThanOrEqualTo: branch.trailingAnchor, constant: 6),
            refresh.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            refresh.centerYAnchor.constraint(equalTo: centerYAnchor),
            refresh.widthAnchor.constraint(equalToConstant: 20),
        ])
        applyScale()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        TermAppearance.chrome.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    func applyScale() {
        title.font = TermAppearance.scaledUIFont(TypeSize.row, bold: true)
        branch.font = TermAppearance.scaledUIFont(TypeSize.caption)
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "새로 고침")?
            .withSymbolConfiguration(.init(pointSize: TermAppearance.scaled(10), weight: .medium))
    }

    func update(name: String?, branch value: String?, ahead: Int?, behind: Int?) {
        title.stringValue = name ?? "git"
        var parts: [String] = []
        if let value { parts.append("⎇ " + value) }
        if let ahead, ahead > 0 { parts.append("↑\(ahead)") }
        if let behind, behind > 0 { parts.append("↓\(behind)") }
        branch.stringValue = parts.joined(separator: " ")
        branch.toolTip = [value.map { "브랜치 \($0)" }, ahead.map { "올릴 커밋 \($0)개" }, behind.map { "받을 커밋 \($0)개" }]
            .compactMap { $0 }.joined(separator: "\n")
        refresh.isHidden = name == nil
    }

    @objc private func refreshClicked() { onRefresh?() }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}
