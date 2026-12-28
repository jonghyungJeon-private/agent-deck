import Foundation

/// 탭 하나를 넘긴 것(abx `<stateDir>/<세션>.handoff.<targetId>.json`).
public struct AbxHandoff: Codable, Equatable, Sendable {
    /// 예전 abx 에서 앱이 "제어 가져오기"로 브라우저 전체를 넘길 때 쓰는 말 — 에이전트가 넘긴 것과 구분한다.
    /// 앱의 `BrowserIndicator.takeMessage` 와 같은 글이어야 한다
    public static let takeMessage = "사용자가 브라우저를 직접 조작하는 중 — 끝나면 abx resume"

    /// 넘긴 쪽. agent = 에이전트가 사용자에게 넘김(조작 필요), user = 사용자가 가져감(조작 중)
    public enum By: String, Codable, Sendable { case agent, user }
    /// requested = 그 탭의 진행 중 동작이 멈추길 기다림, held = 사용자가 조작할 수 있음
    public enum State: String, Codable, Sendable { case requested, held }

    public var targetId: String
    /// abx 탭 id(t3)
    public var tab: String?
    /// 작업 key(`main`·`s<id>`) — 작업에 속하지 않으면 nil
    public var space: String?
    public var message: String
    public var by: By
    public var state: State
    public var pid: Int32?
    public var at: Double
    /// 아직 넘기는 중인가(파일 값이 아니다). 파일로 읽으면 requested 이면서 요청한 pid 가 살아 있거나 writer 가 바쁠 때만 true,
    /// 죽은 요청은 사용자에게 넘어간 것으로 본다. JSON 만으로는 requested 면 true
    public var switching: Bool

    private enum CodingKeys: String, CodingKey { case targetId, tab, space, message, by, state, pid, at }

    public init(targetId: String, tab: String? = nil, space: String? = nil, message: String = "", by: By = .agent,
                state: State = .held, pid: Int32? = nil, at: Double = 0) {
        self.targetId = targetId
        self.tab = tab
        self.space = space
        self.message = message
        self.by = by
        self.state = state
        self.pid = pid
        self.at = at
        switching = state == .requested
    }

    /// `targetId` 만 꼭 있어야 한다. 나머지는 빠지거나 모르는 값이면 기본값
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(targetId: try c.decode(String.self, forKey: .targetId),
                  tab: try? c.decode(String.self, forKey: .tab),
                  space: try? c.decode(String.self, forKey: .space),
                  message: (try? c.decode(String.self, forKey: .message)) ?? "",
                  by: (try? c.decode(By.self, forKey: .by)) ?? .agent,
                  state: (try? c.decode(State.self, forKey: .state)) ?? .held,
                  pid: try? c.decode(Int32.self, forKey: .pid),
                  at: (try? c.decode(Double.self, forKey: .at)) ?? 0)
    }
}

/// 작업 = 브라우저 하나 안의 공간 하나(main 포함)
public struct AbxTask: Equatable, Sendable {
    public static let mainKey = "main"

    /// `main` 또는 `s<id>`
    public var key: String
    /// 공간 이름. main 은 "메인"
    public var name: String
    public var tabs: [AbxStatus.Tab]
    /// abx 가 표시한 현재 탭 → 마지막으로 쓴 탭 → 활성 탭 → 마지막 탭
    public var currentTab: AbxStatus.Tab?
    /// 이 작업의 탭을 에이전트가 마지막으로 쓴 때(ms)
    public var usedAt: Double?
    /// 잠금 홀더가 살아 있고 30초 안에 일했다
    public var working: Bool

    /// 마지막으로 쓴 지 이만큼(ms) 안이면 일하는 중
    public static let workingWindow: Int64 = 30_000

    public static func usedRecently(_ usedAt: Double?, at now: Int64) -> Bool {
        usedAt.map { Double(now) - $0 < Double(workingWindow) } ?? false
    }

    /// 이 done 뒤로 다시 쓰지 않았는가. abx 는 작업이 다시 일하면 done 파일을 지우지만, 지우기 전에 읽었거나 지우지 못한
    /// 경우를 위해 탭의 `usedAt` 도 본다(done 을 적으면서 갱신한 것은 다시 쓴 것으로 치지 않게 여유를 둔다)
    static func covered(usedAt: Double?, by done: AbxDone) -> Bool {
        (usedAt ?? 0) <= Double(done.at) + 2_000
    }

    /// main 먼저, 그다음 공간 번호 순
    static func precedes(_ a: String, _ b: String) -> Bool {
        func rank(_ key: String) -> Int { key == mainKey ? 0 : Int(key.dropFirst()) ?? Int.max }
        return rank(a) != rank(b) ? rank(a) < rank(b) : a < b
    }
}

extension AbxStatus.Tab {
    /// 이 탭이 속한 작업. 사람의 탭(넘겨받지 않은 것)은 nil
    public var taskKey: String? {
        if let space { return "s\(space.id)" }
        return isUsers && adopted != true ? nil : AbxTask.mainKey
    }

    /// abx 가 다음 `open` 에 다시 쓰는 빈 자리표시 탭
    var isPlaceholder: Bool {
        BrowserTabs.blank(url) && (label ?? "").isEmpty && adopted != true && usedAt == nil
    }
}

extension AbxStatus {
    public func handoff(of targetId: String) -> AbxHandoff? { handoffs?.first { $0.targetId == targetId } }

    /// 유효한 넘김: 켜진 브라우저에 없는 탭의 것은 닫힌 탭이 남긴 파일이라 뺀다(꺼졌으면 다시 열 탭의 것일 수 있어 그대로)
    func liveHandoffs(hasTab: (String) -> Bool) -> [AbxHandoff] {
        (handoffs ?? []).filter { !running || hasTab($0.targetId) }
    }

    /// 그 탭의 제어: 그 탭을 넘겼거나 브라우저 전체를 넘겼으면 user·switching, 아니면 입력 잠금이 살아 있으면 agent, 아니면 idle
    public func control(of targetId: String) -> Control {
        if let handoff = handoff(of: targetId) { return handoff.switching ? .switching : .user }
        return control
    }

    /// 탭이 있는 작업들(main 먼저, 그다음 공간 번호 순). 빈 자리표시 탭뿐인 main 은 뺀다.
    /// 예전 abx(어느 탭에도 `usedAt` 이 없음)면 잠금이 살아 있을 때 활성 탭의 작업을 일하는 중으로 본다.
    public func tasks(at now: Int64) -> [AbxTask] {
        var grouped: [String: [Tab]] = [:]
        for tab in tabs {
            if let key = tab.taskKey { grouped[key, default: []].append(tab) }
        }
        if grouped[AbxTask.mainKey]?.allSatisfy(\.isPlaceholder) == true { grouped[AbxTask.mainKey] = nil }
        let timed = tabs.contains { $0.usedAt != nil }
        return grouped.keys.sorted(by: AbxTask.precedes).map { key in
            let own = grouped[key] ?? []
            let usedAt = own.compactMap(\.usedAt).max()
            let lastUsed = usedAt.flatMap { at in own.first { $0.usedAt == at } }
            let current = own.first { $0.current == true } ?? lastUsed ?? own.first(where: \.active) ?? own.last
            let recent = timed ? AbxTask.usedRecently(usedAt, at: now) : own.contains(where: \.active)
            return AbxTask(key: key, name: key == AbxTask.mainKey ? "메인" : own.first?.space?.name ?? key,
                           tabs: own, currentTab: current, usedAt: usedAt, working: running && control == .agent && recent)
        }
    }
}

/// 앱이 쓰는 `<stateDir>/<세션>.watch.json`: 사람이 보는 탭(abx 는 그 탭의 커서를 적고, `done` 이 닫지 않는다)
public struct AbxWatch: Codable, Equatable, Sendable {
    /// 크게 보는 탭. 격자(모두 보기)거나 이 브라우저를 보지 않으면 빈 글자
    public var targetId: String
    /// 사람이 탭을 골랐다. 아니면 `space` 작업을 따라가는 중
    public var pinned: Bool
    public var space: String?
    /// "모두 보기"에서 지금 그리는 탭들
    public var shown: [String]?

    public init(targetId: String, pinned: Bool, space: String? = nil, shown: [String]? = nil) {
        self.targetId = targetId
        self.pinned = pinned
        self.space = space
        self.shown = shown
    }

    /// 파일 내용
    public func data() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    public static func file(_ session: AbxSession) -> URL {
        URL(fileURLWithPath: session.stateDir).appendingPathComponent("\(session.name).watch.json")
    }
}
