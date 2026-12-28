import Foundation

/// 브라우저 하나가 연 탭들. 붙어 있는 동안은 CDP 알림으로 알고, 끊은 뒤에도 같은 브라우저(CDP 주소)면 마지막으로 안 것을 기억한다 —
/// 잊으면 이미 닫힌 탭의 넘김 파일이 되살아나 화면이 한 화면 ↔ 격자, 연결 ↔ 끊김을 되풀이한다.
public struct BrowserPages: Equatable, Sendable {
    /// 붙어 있는 동안의 탭들(CDP 순서)
    public private(set) var pages: [BrowserTabs.Page] = []
    /// 이미 열려 있던 탭까지 다 받았다
    public private(set) var known = false

    /// 끊을 때 안 것
    private struct Memory: Equatable, Sendable {
        /// abx 의 탭 목록에 없던 탭(사람이 연 것)
        var unlisted: [BrowserTabs.Page]
        /// 탭 목록에 적혀 있지만 이미 닫힌 탭
        var gone: Set<String>
    }
    private var memory: Memory?
    private var url: String?

    public init() {}

    /// 브라우저에 붙었다. 주소가 다르면 다른 브라우저라 기억을 버린다
    public mutating func connected(to url: String) {
        if url != self.url { memory = nil }
        self.url = url
        pages = []
        known = false
    }

    /// 이미 열려 있던 탭을 다 받았다
    public mutating func listed() { known = true }

    /// 새 탭이면 `.added`, 주소·제목이 바뀌었으면 `.changed`, 그대로면 nil
    public enum Change: Equatable, Sendable { case added, changed }
    public mutating func update(_ page: BrowserTabs.Page) -> Change? {
        guard let i = pages.firstIndex(where: { $0.targetId == page.targetId }) else { pages.append(page); return .added }
        guard pages[i] != page else { return nil }
        pages[i] = page
        return .changed
    }

    /// 없던 탭이면 false
    public mutating func close(_ targetId: String) -> Bool {
        guard let i = pages.firstIndex(where: { $0.targetId == targetId }) else { return false }
        pages.remove(at: i)
        return true
    }

    /// 연결을 끊는다. `tabs`: 그때 abx 가 적은 탭들
    public mutating func disconnected(tabs: [AbxStatus.Tab]) {
        if known {
            let listed = Set(tabs.map(\.targetId))
            memory = Memory(unlisted: pages.filter { !listed.contains($0.targetId) }, gone: listed.subtracting(pages.map(\.targetId)))
        }
        pages = []
        known = false
    }

    /// 지금 열린 탭들: 붙어 있으면 브라우저가 아는 것, 아니면 abx 의 탭 목록에서 닫힌 것을 알면 뺀 것(+ 목록에 없던 탭)
    public func list(_ status: AbxStatus) -> [BrowserTabs.Page] {
        if known { return pages }
        let memory = remembered(status)
        let tabs = status.tabs.filter { memory?.gone.contains($0.targetId) != true }
        let listed = Set(status.tabs.map(\.targetId))
        return tabs.map { BrowserTabs.Page(targetId: $0.targetId, url: $0.url, title: $0.title) }
            + (memory?.unlisted.filter { !listed.contains($0.targetId) } ?? [])
    }

    /// 열린 탭의 targetId 들. 이 브라우저에 붙은 적이 없어 모르면 nil(abx 의 탭 목록으로 판단한다)
    public func open(_ status: AbxStatus) -> Set<String>? {
        known || remembered(status) != nil ? Set(list(status).map(\.targetId)) : nil
    }

    private func remembered(_ status: AbxStatus) -> Memory? { status.running && status.cdpUrl == url ? memory : nil }
}
