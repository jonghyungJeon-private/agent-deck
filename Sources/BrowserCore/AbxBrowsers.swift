import CryptoKit
import Foundation

/// 추가 브라우저 목록(`<stateDir>/<세션>.browsers.json`)의 한 줄. 로그인이 분리된 브라우저이며 소켓·상태 폴더는 기본 브라우저와 같다.
public struct AbxBrowserEntry: Codable, Equatable, Sendable {
    /// `b2`, `b3` … (다시 쓰지 않는다)
    public var id: String
    public var name: String
    /// `x<n>-<기본 세션 이름의 SHA-256 앞 10자>`(`sessionName`)
    public var session: String
    /// `<기본 profileDir>-<id>`
    public var profileDir: String
    public var createdAt: Double?
    /// `none` | `copied`
    public var logins: String?

    public init(id: String, name: String, session: String, profileDir: String, createdAt: Double? = nil, logins: String? = nil) {
        self.id = id
        self.name = name
        self.session = session
        self.profileDir = profileDir
        self.createdAt = createdAt
        self.logins = logins
    }

    /// 추가 브라우저의 세션 이름: "x<n>-" + SHA-256(기본 세션 이름) 16진 앞 10자. id 가 `b<n>` 이 아니면 nil.
    /// 기본 이름("ad-<12자>")보다 짧아 같은 소켓 폴더에서 소켓 경로 한도를 넘지 않는다. abx 와 같은 규칙
    public static func sessionName(base: String, id: String) -> String? {
        guard id.range(of: "^b[1-9][0-9]*$", options: .regularExpression) != nil else { return nil }
        let hash = SHA256.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
        return "x\(id.dropFirst())-\(hash.prefix(10))"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        self.init(id: id, name: (try? c.decode(String.self, forKey: .name)) ?? id,
                  session: (try? c.decode(String.self, forKey: .session)) ?? "",
                  profileDir: (try? c.decode(String.self, forKey: .profileDir)) ?? "",
                  createdAt: try? c.decode(Double.self, forKey: .createdAt), logins: try? c.decode(String.self, forKey: .logins))
    }
}

/// 추가 브라우저 하나와 그것을 가리키는 abx 세션
public struct AbxExtraBrowser: Equatable, Sendable {
    public var id: String
    public var name: String
    public var logins: String?
    public var session: AbxSession
}

extension AbxStateReader {
    /// 목록에서 쓸 수 있는 줄만. 깨진 파일은 빈 목록이고, id 가 `b<n>` 이 아니거나 세션·프로필 경로가
    /// 기본 브라우저에서 나온 이름(`AbxBrowserEntry.sessionName`, `<profileDir>-<id>`)이 아닌 줄은 버린다.
    public func browserEntries(_ session: AbxSession) -> [AbxBrowserEntry] {
        let file = URL(fileURLWithPath: session.stateDir).appendingPathComponent("\(session.name).browsers.json")
        guard let data = try? Data(contentsOf: file),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = json["browsers"] as? [Any] else { return [] }
        var seen: Set<String> = []
        return list.compactMap { raw -> AbxBrowserEntry? in
            guard let object = raw as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: object),
                  let entry = try? JSONDecoder().decode(AbxBrowserEntry.self, from: data),
                  let name = AbxBrowserEntry.sessionName(base: session.name, id: entry.id), entry.session == name,
                  entry.profileDir == "\(session.profileDir)-\(entry.id)",
                  seen.insert(entry.id).inserted else { return nil }
            return entry
        }
    }

    /// 추가 브라우저들(만든 순서)
    public func browsers(_ session: AbxSession) -> [AbxExtraBrowser] {
        browserEntries(session).map {
            AbxExtraBrowser(id: $0.id, name: $0.name.isEmpty ? $0.id : $0.name, logins: $0.logins,
                            session: AbxSession(name: $0.session, socketDir: session.socketDir, stateDir: session.stateDir,
                                                profileDir: $0.profileDir,
                                                extra: .init(id: $0.id, baseName: session.name, baseProfileDir: session.profileDir)))
        }
    }
}
