import Darwin
import Foundation

/// abx 세션(브라우저) 하나를 가리키는 값. 상태 파일은 `name` 으로 읽고, 명령은 `environment` 로 부른다.
public struct AbxSession: Codable, Equatable, Sendable {
    /// `ABX_SESSION`
    public var name: String
    /// `ABX_SOCKET_DIR` — 엔진 소켓·잠금 소켓이 있는 곳
    public var socketDir: String
    /// `ABX_STATE_DIR` — abx 상태 파일(활성 탭·handoff·잠금)
    public var stateDir: String
    /// `ABX_PROFILE_DIR`
    public var profileDir: String

    /// 추가 브라우저면 그 id 와 기본 브라우저의 이름·프로필(기본 브라우저는 nil)
    public var extra: Extra?

    public struct Extra: Codable, Equatable, Sendable {
        public var id: String
        public var baseName: String
        public var baseProfileDir: String

        public init(id: String, baseName: String, baseProfileDir: String) {
            self.id = id
            self.baseName = baseName
            self.baseProfileDir = baseProfileDir
        }
    }

    public init(name: String, socketDir: String, stateDir: String, profileDir: String, extra: Extra? = nil) {
        self.extra = extra
        self.name = name
        self.socketDir = socketDir
        self.stateDir = stateDir
        self.profileDir = profileDir
    }

    /// 이 브라우저에 abx 를 부를 때의 환경. 추가 브라우저는 기본 브라우저의 환경에 `ABX_USE_BROWSER` 를 더한다
    /// (추가 브라우저의 세션 이름을 `ABX_SESSION` 으로 주면 abx 가 거절한다).
    public var environment: [String: String] {
        var env = ["ABX_SESSION": extra?.baseName ?? name, "ABX_SOCKET_DIR": socketDir,
                   "ABX_PROFILE_DIR": extra?.baseProfileDir ?? profileDir, "ABX_STATE_DIR": stateDir]
        env["ABX_USE_BROWSER"] = extra?.id
        return env
    }
}

/// `abx status --json` 의 결과(abx `runtime.ts` 의 `Status` 와 같은 모양)
public struct AbxStatus: Codable, Equatable, Sendable {
    public enum Control: String, Codable, Sendable {
        /// 에이전트가 입력을 쥐고 있다(잠금)
        case agent
        /// 사용자에게 넘겼다(handoff)
        case user
        /// 넘기기를 요청했고 진행 중인 abx 동작이 끝나길 기다리는 중
        case switching
        /// 아무도 쥐고 있지 않다(`abx done`·쉬다 풀림)
        case idle
    }

    public struct Tab: Codable, Equatable, Sendable {
        public var id: String
        public var targetId: String
        public var url: String
        public var title: String
        public var active: Bool
        /// 에이전트가 붙인 이름(`abx tab new --label`)
        public var label: String?
        /// "agent"(abx·AI 동작이 연 탭) | "user"(사람이 연 탭·AI 가 남겨 준 탭). 없으면 작업 공간 이전 abx — AI 탭
        public var openedBy: String?
        /// 사람 탭인데 AI 가 맡아 쓰는 중(`abx tab adopt`)
        public var adopted: Bool?
        /// 작업 공간(`abx space`) — 없으면 main(AI 탭) 또는 사람 탭
        public var space: Space?
        /// 흉내 내는 기기(`abx device` — 폰·태블릿·창 크기). 없으면 보통 창(데스크톱)
        public var device: Device? = nil
        /// 그 작업(공간·main)의 현재 탭. 없으면 아니거나 예전 abx
        public var current: Bool? = nil
        /// 에이전트가 이 탭을 마지막으로 쓴 때(ms). 긴 명령 중에는 5초 안에 갱신된다. 예전 abx 면 없다
        public var usedAt: Double? = nil

        public struct Device: Codable, Equatable, Sendable {
            /// abx 기기 목록의 id(`iphone-16-pro`) 또는 직접 준 크기(`390x844@3,mobile`)
            public var id: String
            public var name: String
            /// 화면 CSS 크기(가로로 보기면 이미 바꾼 값)
            public var width: Double
            public var height: Double
            public var scale: Double
            public var landscape: Bool
            /// "phone" | "tablet" | "desktop"
            public var kind: String
            public init(id: String, name: String, width: Double, height: Double, scale: Double, landscape: Bool, kind: String) {
                self.id = id; self.name = name; self.width = width; self.height = height
                self.scale = scale; self.landscape = landscape; self.kind = kind
            }
            /// 폰·태블릿(터치·모바일 화면) — 창 크기만 바꾼 데스크톱 크기는 아니다
            public var isMobile: Bool { kind != "desktop" }
        }

        public struct Space: Codable, Equatable, Sendable {
            public var id: Int
            public var name: String
            public init(id: Int, name: String) { self.id = id; self.name = name }
        }

        public var isUsers: Bool { openedBy == "user" }
    }

    public var session: String
    public var running: Bool
    public var headless: Bool?
    public var cdpUrl: String?
    public var control: Control
    public var handoff: String?
    public var tabs: [Tab]
    /// `abx rest` 로 쉬게 한 브라우저(꺼져 있다 — 다음 abx 호출이나 `abx up` 이 이 탭들을 다시 연다)
    public var resting: Resting? = nil
    /// 탭마다 흉내 내는 기기(CDP target id → 기기, abx 기기 홀더가 쓰는 `<세션>.devices.json`). 파일로 읽을 때만 있다.
    /// 탭 목록(`tabs`)보다 새것: abx 가 아직 적지 않은 탭(사람이 연 팝업 — 연 탭의 기기를 물려받는다)도 있다
    public var devices: [String: Tab.Device]? = nil
    /// 탭 단위로 넘긴 것(`<세션>.handoff.<targetId>.json`). 예전 abx 면 없다. `handoff`(글자)는 브라우저 전체를 넘긴 것
    public var handoffs: [AbxHandoff]? = nil
    /// 로그인이 분리된 추가 브라우저 목록(`<세션>.browsers.json`). 예전 abx 면 없다
    public var browsers: [AbxBrowserEntry]? = nil

    /// 그 탭의 기기(nil = 보통 창)
    public func device(of targetId: String) -> Tab.Device? {
        if let devices { return devices[targetId] }
        return tabs.first(where: { $0.targetId == targetId })?.device
    }

    public struct Resting: Codable, Equatable, Sendable {
        /// 쉬게 한 때(ms, abx 의 Date.now())
        public var at: Double
        /// 다시 열 탭 수
        public var tabs: Int
        public init(at: Double, tabs: Int) { self.at = at; self.tabs = tabs }
    }

    /// abx 가 마지막으로 본 활성 탭(에이전트가 보고 있는 탭)
    public var activeTab: Tab? { tabs.first(where: \.active) }

    public static func decode(_ data: Data) throws -> AbxStatus {
        try JSONDecoder().decode(AbxStatus.self, from: data)
    }
}

/// abx 실행 파일로 상태를 읽는다. `status --json` 은 파일만 읽고 브라우저를 띄우지 않는다.
public struct AbxRunner {
    public var executable: URL
    /// abx 를 소스로 쓸 때(`node …/cli.ts`) 앞에 붙는 인자
    public var leadingArguments: [String]

    public init(executable: URL, leadingArguments: [String] = []) {
        self.executable = executable
        self.leadingArguments = leadingArguments
    }

    /// 찾는 순서: `AGENTDECK_ABX`(실행 파일 경로) → 앱 묶음의 Helpers/abx → PATH 의 `abx`
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                              bundleHelpers: URL? = nil) -> AbxRunner? {
        let fm = FileManager.default
        if let path = environment["AGENTDECK_ABX"], fm.isExecutableFile(atPath: path) {
            return AbxRunner(executable: URL(fileURLWithPath: path))
        }
        if let helpers = bundleHelpers?.appendingPathComponent("abx"), fm.isExecutableFile(atPath: helpers.path) {
            return AbxRunner(executable: helpers)
        }
        let path = environment["PATH"] ?? "/usr/bin:/bin"
        let home = environment["HOME"] ?? NSHomeDirectory()
        for dir in path.split(separator: ":").map(String.init) + ["\(home)/.local/bin"] {
            let candidate = (dir as NSString).appendingPathComponent("abx")
            if fm.isExecutableFile(atPath: candidate) { return AbxRunner(executable: URL(fileURLWithPath: candidate)) }
        }
        return nil
    }

    public enum RunError: Error, Equatable { case timeout }

    /// abx 명령을 돌리고 표준 출력을 돌려준다(메인 스레드에서 부르지 않는다).
    /// 시간을 넘기면 SIGTERM, 그래도 안 끝나면 SIGKILL 로 끝내고 `.timeout`.
    public func run(_ arguments: [String], session: AbxSession?, extraEnvironment: [String: String] = [:],
                    timeout: TimeInterval = 10) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = executable
        process.arguments = leadingArguments + arguments
        process.environment = Self.environment(inherited: ProcessInfo.processInfo.environment, session: session, extra: extraEnvironment)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let reader = DispatchGroup()
        let box = OutputBox()
        reader.enter()
        DispatchQueue.global().async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            reader.leave()
        }
        let deadline = Date().addingTimeInterval(timeout)
        let finished = reader.wait(timeout: .now() + timeout) == .success && Self.waitExit(process, until: deadline)
        if !finished {
            process.terminate()
            if !Self.waitExit(process, until: Date().addingTimeInterval(1)) { kill(process.processIdentifier, SIGKILL) }
            _ = Self.waitExit(process, until: Date().addingTimeInterval(1))
            try? out.fileHandleForReading.close() // 손자 프로세스가 파이프를 쥐고 있어도 읽기를 끝낸다
            _ = reader.wait(timeout: .now() + 1)
            throw RunError.timeout
        }
        return (process.terminationStatus, box.data)
    }

    /// abx 프로세스의 환경: 물려받은 것 위에 그 브라우저의 것, 그 위에 따로 준 것
    static func environment(inherited: [String: String], session: AbxSession?, extra: [String: String]) -> [String: String] {
        var env = inherited
        if session != nil { env["ABX_USE_BROWSER"] = nil }
        for (key, value) in (session?.environment ?? [:]).merging(extra, uniquingKeysWith: { $1 }) { env[key] = value }
        return env
    }

    private final class OutputBox: @unchecked Sendable { var data = Data() }

    /// 끝날 때까지(또는 시각까지) 기다린다. 끝났으면 true
    private static func waitExit(_ process: Process, until deadline: Date) -> Bool {
        while process.isRunning {
            if Date() >= deadline { return false }
            usleep(20_000)
        }
        return true
    }

    /// 이 abx 에 맞는 에이전트 스킬(SKILL.md 전체, `abx skill`). 예전 abx 라 없으면 nil.
    /// 예전 abx 는 모르는 명령을 엔진에 넘기며 브라우저를 띄우므로, 띄우지 않게(ABX_AUTOSTART=0) 빈 세션으로 묻는다.
    public func skill() throws -> String? {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-abx-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let probe = AbxSession(name: "agentdeck-skill", socketDir: scratch.path, stateDir: scratch.appendingPathComponent("state").path,
                               profileDir: scratch.appendingPathComponent("profile").path)
        let result = try run(["skill"], session: probe, extraEnvironment: ["ABX_AUTOSTART": "0"])
        guard result.status == 0, let text = String(data: result.output, encoding: .utf8),
              text.hasPrefix("---\n") else { return nil }
        return text
    }

    /// abx 의 기기 목록(`abx device list --json`). 기기를 모르는 예전 abx 면 nil.
    /// 예전 abx 는 모르는 명령을 엔진에 넘기며 브라우저를 띄울 수 있어 띄우지 않게(ABX_AUTOSTART=0) 묻는다.
    public func deviceCatalog(_ session: AbxSession) throws -> DeviceCatalog? {
        let result = try run(["device", "list", "--json"], session: session, extraEnvironment: ["ABX_AUTOSTART": "0"])
        guard result.status == 0 else { return nil }
        return try? JSONDecoder().decode(DeviceCatalog.self, from: result.output)
    }

    public func status(_ session: AbxSession) throws -> AbxStatus {
        try AbxStatus.decode(run(["status", "--json"], session: session).output)
    }
}
