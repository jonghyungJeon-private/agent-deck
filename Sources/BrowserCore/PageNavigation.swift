import Foundation

/// 브라우저 칸 머리 줄의 이동(주소창·뒤로·앞으로·새로고침)
public enum PageMove: Equatable, Sendable {
    /// 이 주소로(주소창에서 Enter — `AddressInput.destination` 이 바꾼 주소)
    case open(String)
    case back
    case forward
    case reload
}

/// 주소창에 친 글을 갈 주소로 바꾼다(화면 없는 순수 규칙 — 시험한다).
/// - 스킴이 있으면(http·https·file·about·chrome·data·view-source) 그대로
/// - 공백이 있거나 도메인처럼 생기지 않았으면 검색(Google)
/// - 도메인처럼 생긴 스킴 없는 글은 https:// 를 붙인다. localhost·IP 주소는 http://(내 컴퓨터의 개발 서버는 보통 https 가 없다)
public enum AddressInput {
    public static let searchPrefix = "https://www.google.com/search?q="

    /// 그대로 여는 스킴(소문자)
    static let schemes = ["http://", "https://", "file://", "about:", "chrome://", "data:", "view-source:"]

    /// 갈 주소. 빈 글(공백뿐)이면 nil
    public static func destination(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains(where: { $0.isWhitespace }) { return search(text) }
        let lower = text.lowercased()
        if schemes.contains(where: { lower.hasPrefix($0) }) { return text }
        guard let host = hostLike(text) else { return search(text) }
        return (host.local ? "http://" : "https://") + text
    }

    /// 검색 주소(검색어는 RFC 3986 의 예약되지 않은 글자만 남기고 퍼센트 인코딩, 공백은 +)
    public static func search(_ query: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~ ")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return searchPrefix + encoded.replacingOccurrences(of: " ", with: "+")
    }

    /// 스킴 없는 글의 앞부분(/·?·# 앞)이 호스트[:포트]처럼 생겼는지. local = localhost·IP 주소
    static func hostLike(_ text: String) -> (host: String, local: Bool)? {
        let authority = text.prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.contains("@") else { return nil }
        var host = Substring(authority)
        // [::1]:8080 같은 IPv6
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return nil }
            let rest = host[host.index(after: close)...]
            guard rest.isEmpty || validPort(rest) else { return nil }
            let inner = host[host.index(after: host.startIndex)..<close]
            guard !inner.isEmpty, inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return nil }
            return (String(inner), true)
        }
        if let colon = host.lastIndex(of: ":") {
            guard validPort(host[colon...]) else { return nil }
            host = host[..<colon]
        }
        let name = host.lowercased()
        if name == "localhost" || name.hasSuffix(".localhost") { return (name, true) }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 4, labels.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) && Int($0)! <= 255 }) {
            return (name, true)
        }
        // 이름.최상위도메인: 점이 하나 이상, 이름 조각은 글자·숫자·하이픈(앞뒤 하이픈 없음), 최상위는 글자 2자 이상(xn-- 포함)
        guard labels.count >= 2 else { return nil }
        for label in labels {
            guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        }
        let top = labels.last!
        guard top.count >= 2, top.hasPrefix("xn--") || top.allSatisfy(\.isLetter) else { return nil }
        return (name, false)
    }

    /// ":8080" — 숫자 1~5자리, 65535 이하
    private static func validPort(_ part: Substring) -> Bool {
        guard part.first == ":" else { return false }
        let digits = part.dropFirst()
        guard (1...5).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }), let port = Int(digits) else { return false }
        return port <= 65535
    }
}

/// 탭의 이동 기록(`Page.getNavigationHistory` 의 답)
public struct NavigationHistory: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let id: Int
        public let url: String
        public let title: String
        public init(id: Int, url: String, title: String = "") {
            self.id = id
            self.url = url
            self.title = title
        }
    }

    public let currentIndex: Int
    public let entries: [Entry]

    public init(currentIndex: Int, entries: [Entry]) {
        self.currentIndex = currentIndex
        self.entries = entries
    }

    /// CDP 답을 읽는다(모양이 다르면 nil)
    public init?(cdp result: [String: Any]) {
        guard let index = (result["currentIndex"] as? NSNumber)?.intValue,
              let raw = result["entries"] as? [[String: Any]] else { return nil }
        let entries = raw.compactMap { entry -> Entry? in
            guard let id = (entry["id"] as? NSNumber)?.intValue else { return nil }
            return Entry(id: id, url: entry["url"] as? String ?? "", title: entry["title"] as? String ?? "")
        }
        guard entries.count == raw.count else { return nil }
        self.init(currentIndex: index, entries: entries)
    }

    /// 지금에서 offset 만큼 떨어진 기록(-1 = 뒤로, +1 = 앞으로). 없으면 nil
    public func entry(offset: Int) -> Entry? {
        let i = currentIndex + offset
        return entries.indices.contains(i) && entries.indices.contains(currentIndex) ? entries[i] : nil
    }

    public var canGoBack: Bool { entry(offset: -1) != nil }
    public var canGoForward: Bool { entry(offset: 1) != nil }
}
