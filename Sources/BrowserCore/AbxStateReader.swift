import Darwin
import Foundation

/// abx 세션의 상태를 abx 를 띄우지 않고 파일로 읽는다(`abx status --json` 과 같은 규칙 — abx `runtime.ts` 의 `status()`).
/// 화면이 여럿이어도 세션마다 프로세스를 띄우지 않으려는 것이다. abx 의 파일 형식이 바뀌면 같이 고친다
/// (시험: 같은 폴더를 `abx status --json` 결과와 비교).
/// - 실행 중: 엔진 소켓(`<socketDir>/<세션>.sock`)이 연결을 받아야 한다(남은 소켓 파일은 아님)
/// - CDP 주소: 실행 옵션(`<세션>.launch.json`)의 프로필 폴더에 Chrome 이 쓰는 `DevToolsActivePort`
/// - 제어: handoff 파일 → 사용자(진행 중인 writer 가 살아 있으면 넘기는 중), 잠금 소켓 + 살아 있는 잠금 pid → 에이전트, 아니면 쉼
/// - 탭: abx 가 탭 목록을 볼 때마다 쓰는 `<stateDir>/<세션>.tabs.json`
/// - 탭 단위로 넘긴 것: `<stateDir>/<세션>.handoff.<targetId>.json`
/// - 추가 브라우저: `<stateDir>/<세션>.browsers.json`
/// - 쉬는 중(꺼져 있을 때만): `abx rest` 가 남긴 `<stateDir>/<세션>.rest.json`(쉬게 한 때·다시 열 탭)
public struct AbxStateReader {
    public init() {}

    public func status(_ session: AbxSession) -> AbxStatus {
        let socketDir = URL(fileURLWithPath: session.socketDir)
        let stateDir = URL(fileURLWithPath: session.stateDir)
        let name = session.name
        let launch = (try? Data(contentsOf: socketDir.appendingPathComponent("\(name).launch.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let running = Self.accepts(socketDir.appendingPathComponent("\(name).sock").path)
        var cdpUrl: String?
        if running, let profile = launch?["profileDir"] as? String,
           let port = try? String(contentsOfFile: (profile as NSString).appendingPathComponent("DevToolsActivePort"), encoding: .utf8) {
            let lines = port.split(separator: "\n").map(String.init)
            if lines.count >= 2, !lines[0].isEmpty { cdpUrl = "ws://127.0.0.1:\(lines[0])\(lines[1])" }
        }
        let handoff = try? String(contentsOfFile: stateDir.appendingPathComponent("\(name).handoff").path, encoding: .utf8)
        let control: AbxStatus.Control
        if handoff != nil {
            control = Self.writerBusy(stateDir.appendingPathComponent("\(name).writer").path) ? .switching : .user
        } else if FileManager.default.fileExists(atPath: socketDir.appendingPathComponent("\(name).lock.sock").path),
                  let pid = (try? String(contentsOfFile: socketDir.appendingPathComponent("\(name).lock.pid").path, encoding: .utf8))
                    .flatMap({ Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }), Self.alive(pid) {
            control = .agent
        } else {
            control = .idle
        }
        let tabs = (try? Data(contentsOf: stateDir.appendingPathComponent("\(name).tabs.json")))
            .flatMap { try? JSONDecoder().decode([AbxStatus.Tab].self, from: $0) } ?? []
        var resting: AbxStatus.Resting?
        if !running, let rest = (try? Data(contentsOf: stateDir.appendingPathComponent("\(name).rest.json")))
            .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
            resting = AbxStatus.Resting(at: (rest["at"] as? Double) ?? 0, tabs: (rest["tabs"] as? [Any])?.count ?? 0)
        }
        // 기기 홀더가 쓰는 파일(없으면 흉내 내는 탭이 없다 — 새 브라우저는 지우고 시작한다). 기기를 모르는 예전 abx 면 탭 목록의 것
        let devicesFile = stateDir.appendingPathComponent("\(name).devices.json")
        let devices: [String: AbxStatus.Tab.Device]? = FileManager.default.fileExists(atPath: devicesFile.path)
            ? ((try? Data(contentsOf: devicesFile)).flatMap { Self.decodeDevices($0, fallback: tabs) } ?? [:]) : nil
        return AbxStatus(session: name, running: running, headless: (launch?["headed"] as? Bool).map { !$0 },
                         cdpUrl: cdpUrl, control: control, handoff: handoff, tabs: tabs, resting: resting, devices: devices,
                         handoffs: handoffs(session), browsers: browserEntries(session))
    }

    /// 탭마다의 handoff 파일(탭 번호가 아니라 targetId 순). 읽을 수 없거나 이름과 내용의 targetId 가 다른 파일은 뺀다
    func handoffs(_ session: AbxSession) -> [AbxHandoff] {
        let stateDir = URL(fileURLWithPath: session.stateDir)
        let writerBusy = Self.writerBusy(stateDir.appendingPathComponent("\(session.name).writer").path)
        return Self.files(in: session.stateDir, prefix: "\(session.name).handoff.", suffix: ".json").compactMap { target, url in
            guard let data = try? Data(contentsOf: url), var handoff = try? JSONDecoder().decode(AbxHandoff.self, from: data),
                  handoff.targetId == target else { return nil }
            handoff.switching = handoff.state == .requested && (writerBusy || handoff.pid.map(Self.alive) == true)
            return handoff
        }
    }

    /// 폴더에서 `<prefix><가운데><suffix>` 인 파일들(가운데 이름 순)
    static func files(in dir: String, prefix: String, suffix: String) -> [(middle: String, url: URL)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.count > prefix.count + suffix.count && $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .sorted()
            .map { (String($0.dropFirst(prefix.count).dropLast(suffix.count)), URL(fileURLWithPath: dir).appendingPathComponent($0)) }
    }

    /// `{ "<target>": {id, landscape?, name, width, height, scale, kind} }`. 이름·크기가 없는 기록(홀더가 바꿔 쓰기 전의 예전 꼴)은
    /// 탭 목록(fallback)에 그 탭의 기기가 있으면 그것, 없으면 뺀다
    static func decodeDevices(_ data: Data, fallback: [AbxStatus.Tab] = []) -> [String: AbxStatus.Tab.Device]? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] else { return nil }
        var out: [String: AbxStatus.Tab.Device] = [:]
        for (target, d) in raw {
            if let device = decodeDevice(d) ?? fallback.first(where: { $0.targetId == target })?.device { out[target] = device }
        }
        return out
    }

    private static func decodeDevice(_ d: [String: Any]) -> AbxStatus.Tab.Device? {
        guard let id = d["id"] as? String, let name = d["name"] as? String,
              let width = (d["width"] as? NSNumber)?.doubleValue, let height = (d["height"] as? NSNumber)?.doubleValue else { return nil }
        return AbxStatus.Tab.Device(id: id, name: name, width: width, height: height, scale: (d["scale"] as? NSNumber)?.doubleValue ?? 0,
                                    landscape: d["landscape"] as? Bool ?? false, kind: d["kind"] as? String ?? "phone")
    }

    /// abx 가 이 브라우저를 마지막으로 쓴 때: 엔진을 부를 때마다 쓰는 `<stateDir>/<세션>.used`, 그 전 abx 면
    /// 띄운 때(`launch.json`)·탭 목록을 쓴 때 중 가장 늦은 것. 아무것도 없으면 nil
    public func lastUsed(_ session: AbxSession) -> Date? {
        let fm = FileManager.default
        // .used 는 상태 폴더에 — 상태 폴더에 못 쓰는 샌드박스 안 에이전트는 소켓 폴더에 남긴다
        let paths = [(session.stateDir as NSString).appendingPathComponent("\(session.name).used"),
                     (session.socketDir as NSString).appendingPathComponent("\(session.name).used"),
                     (session.socketDir as NSString).appendingPathComponent("\(session.name).launch.json"),
                     (session.stateDir as NSString).appendingPathComponent("\(session.name).tabs.json")]
        return paths.compactMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }.max()
    }

    /// 살아 있는 프로세스인가(EPERM = 남의 프로세스지만 살아 있음)
    static func alive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func writerBusy(_ path: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let lease = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (lease["pid"] as? NSNumber)?.int32Value else { return false }
        return alive(pid)
    }

    /// 유닉스 소켓이 연결을 받는가(서버가 죽고 남은 소켓 파일이면 false). 막히지 않게 짧게.
    static func accepts(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        // 로컬 소켓의 connect 는 바로 끝난다(받는 쪽이 없으면 ECONNREFUSED)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }
}

/// abx 의 writer 자리(`<stateDir>/<세션>.writer`, abx `runtime.ts` 의 withWriter 와 같은 규칙): 한 번에 한 쪽만 브라우저를 바꾼다.
/// 임시 파일을 만들어 link() 로 놓으므로 반쯤 쓴 파일이 보이지 않고, 주인이 죽었거나 오래된(120초) 자리는 되찾는다.
/// 앱은 페이지 크기를 바꾸는 짧은 동안만 잡는다(그동안 에이전트 동작은 기다린다).
public final class AbxWriterLease {
    private let path: String
    private let token: String

    private init(path: String, token: String) {
        self.path = path
        self.token = token
    }

    /// 잡으면 돌려준다. 다른 쪽(에이전트 동작)이 잡고 있으면 `wait` 동안 기다리다 nil.
    /// `forView`: 그림 크기만 맞추려는 것(할 일이 있는 명령이 아님) — 마지막 `abx done` 이 이것 때문에 브라우저를 켜 두지 않는다.
    public static func acquire(stateDir: String, session: String, wait: TimeInterval = 1.5, forView: Bool = false) -> AbxWriterLease? {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        let path = (stateDir as NSString).appendingPathComponent(session + ".writer")
        let token = UUID().uuidString.lowercased()
        let tmp = path + "." + token
        let body = #"{"pid":\#(getpid()),"token":"\#(token)"\#(forView ? #","for":"view""# : "")}"#
        guard fm.createFile(atPath: tmp, contents: Data(body.utf8)) else { return nil }
        defer { unlink(tmp) }
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if link(tmp, path) == 0 { return AbxWriterLease(path: path, token: token) }
            guard errno == EEXIST else { return nil }
            if let owner = owner(path) {
                let age = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? 0
                if !AbxStateReader.alive(owner.pid) || age > 120 {
                    releaseIfOwner(path, token: owner.token) // 판단한 그 자리만 되찾는다
                    continue
                }
            }
            if Date() >= deadline { return nil }
            usleep(50_000)
        }
    }

    public func release() { Self.releaseIfOwner(path, token: token) }

    private static func owner(_ path: String) -> (pid: Int32, token: String)? {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (json["pid"] as? NSNumber)?.int32Value, let token = json["token"] as? String else { return nil }
        return (pid, token)
    }

    private static func releaseIfOwner(_ path: String, token: String) {
        if owner(path)?.token == token { unlink(path) }
    }
}
