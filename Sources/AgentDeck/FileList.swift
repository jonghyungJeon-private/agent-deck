import Foundation

/// ⇧⌘O 파일로 이동에 쓰는 프로젝트 파일 목록(루트 기준 상대 경로). 최근 루트 3개만 들고,
/// 10초 넘게 지난 목록은 다음에 열 때 옛 목록을 먼저 보이고 백그라운드에서 다시 읽는다. 감시·타이머 없음.
/// git 저장소면 `git ls-files -co --exclude-standard`(.gitignore 를 따른다), 아니면 폴더를 걷는다(심볼 색인과 같은 폴더를 뺀다).
final class FileListStore {
    struct Listing {
        let paths: [String]
        let truncated: Bool
        let at: Date
    }

    static let maxFiles = 100_000
    static let capacity = 3
    static let staleAfter: TimeInterval = 10

    private var listings: [String: Listing] = [:]
    private var order: [String] = []
    private var loading: [String: [(Listing) -> Void]] = [:]
    private let queue = DispatchQueue(label: "AgentDeck.filelist", qos: .userInitiated)

    /// 들고 있는 목록(없으면 nil). 메인에서.
    func cached(_ root: String) -> Listing? { listings[root] }

    func isStale(_ root: String) -> Bool {
        guard let listing = listings[root] else { return true }
        return Date().timeIntervalSince(listing.at) > Self.staleAfter
    }

    /// 다시 읽는다(이미 읽는 중이면 그 결과를 기다린다). 완료는 메인에서.
    func load(root: String, isGit: Bool, completion: @escaping (Listing) -> Void) {
        if loading[root] != nil {
            loading[root]?.append(completion)
            return
        }
        loading[root] = [completion]
        queue.async { [weak self] in
            let (paths, truncated) = Self.list(root: root, isGit: isGit)
            let listing = Listing(paths: paths, truncated: truncated, at: Date())
            DispatchQueue.main.async {
                guard let self else { return }
                self.listings[root] = listing
                self.order.removeAll { $0 == root }
                self.order.append(root)
                while self.order.count > Self.capacity { self.listings[self.order.removeFirst()] = nil }
                let waiting = self.loading.removeValue(forKey: root) ?? []
                waiting.forEach { $0(listing) }
            }
        }
    }

    static func list(root: String, isGit: Bool) -> ([String], Bool) {
        var result: [String] = []
        if isGit, let listed = GitRunner.run(["-C", root, "ls-files", "-co", "--exclude-standard", "-z"], timeout: 30, limit: 64 << 20),
           listed.status == 0 {
            var seen = Set<String>()
            for piece in listed.output.split(separator: 0) {
                let rel = String(decoding: piece, as: UTF8.self)
                guard seen.insert(rel).inserted else { continue }
                result.append(rel)
                if result.count >= maxFiles { return (result, true) }
            }
            return (result, false)
        }
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        guard let walker = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsPackageDescendants]) else {
            return ([], false)
        }
        let prefix = rootURL.path.count + 1
        var visited = 0
        for case let url as URL in walker {
            visited += 1
            if visited > 200_000 { return (result, true) }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                if ProjectIndex.skippedDirectories.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            if url.lastPathComponent == ".DS_Store" { continue }
            guard url.path.count > prefix else { continue }
            result.append(String(url.path.dropFirst(prefix)))
            if result.count >= maxFiles { return (result, true) }
        }
        return (result, false)
    }
}

/// 백그라운드 찾기를 그만둘 때를 알리는 번호(새 찾기마다 오른다 — 옛 찾기는 도중에 멈춘다)
final class SearchTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int { lock.withLock { value += 1; return value } }
    func isCurrent(_ ticket: Int) -> Bool { lock.withLock { value == ticket } }
}
