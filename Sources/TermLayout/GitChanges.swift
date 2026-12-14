import Foundation

/// git 탭이 읽는 git 출력(보기 전용). 모두 -z(NUL 구분) 출력을 받는다 — 경로에 공백·한글·따옴표가 있어도 그대로.

/// 작업 트리의 바뀐 파일 하나(`git status --porcelain=v1 -z`). x = 스테이징 쪽, y = 작업 트리 쪽 글자.
public struct GitChange: Equatable, Hashable, Sendable {
    public var path: String
    /// 이름을 바꾼·복사한 원래 경로
    public var origPath: String?
    public var x: Character
    public var y: Character

    public init(path: String, origPath: String? = nil, x: Character, y: Character) {
        self.path = path
        self.origPath = origPath
        self.x = x
        self.y = y
    }

    public var isUntracked: Bool { x == "?" && y == "?" }
    public var isIgnored: Bool { x == "!" && y == "!" }
    /// 병합 충돌(DD AU UD UA DU AA UU)
    public var isConflicted: Bool {
        x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D")
    }
    /// 스테이징된 변경이 있다
    public var isStaged: Bool { !isUntracked && !isIgnored && !isConflicted && x != " " }
    /// 스테이징 안 한 작업 트리 변경이 있다
    public var isUnstaged: Bool { !isUntracked && !isIgnored && !isConflicted && y != " " }
}

/// git 탭의 변경 묶음
public enum GitChangeSection: String, CaseIterable, Sendable {
    case conflicted, staged, unstaged, untracked

    public var title: String {
        switch self {
        case .conflicted: return "충돌"
        case .staged: return "스테이징됨"
        case .unstaged: return "바뀜"
        case .untracked: return "새 파일"
        }
    }

    /// 이 묶음에서 그 파일의 상태 글자(M·A·D·R·C·T·U·?)
    public func letter(_ change: GitChange) -> Character {
        switch self {
        case .conflicted: return "!"
        case .staged: return change.x
        case .unstaged: return change.y
        case .untracked: return "U"
        }
    }
}

public enum GitOutput {
    /// `git status --porcelain=v1 -z` → 바뀐 파일(무시된 파일은 뺀다). 이름 바꿈은 "XY 새\0옛\0".
    public static func changes(_ data: Data) -> [GitChange] {
        let fields = split(data)
        var result: [GitChange] = []
        var index = 0
        while index < fields.count {
            let field = fields[index]
            index += 1
            let chars = Array(field)
            guard chars.count >= 4, chars[2] == " " else { continue }
            let x = chars[0], y = chars[1]
            let path = String(chars[3...])
            var orig: String?
            if x == "R" || x == "C" || y == "R" || y == "C", index < fields.count {
                orig = fields[index]
                index += 1
            }
            let change = GitChange(path: path, origPath: orig, x: x, y: y)
            if !change.isIgnored { result.append(change) }
        }
        return result
    }

    /// 묶음별로 나눈다(한 파일이 스테이징됨·바뀜 둘 다에 들 수 있다). 묶음 안은 경로 순.
    public static func sections(_ changes: [GitChange]) -> [(section: GitChangeSection, changes: [GitChange])] {
        GitChangeSection.allCases.compactMap { section in
            let list = changes.filter { change in
                switch section {
                case .conflicted: return change.isConflicted
                case .staged: return change.isStaged
                case .unstaged: return change.isUnstaged
                case .untracked: return change.isUntracked
                }
            }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            return list.isEmpty ? nil : (section, list)
        }
    }

    /// 줄 수(`git diff --numstat -z`). 바이너리는 nil. 이름 바꿈은 "더\t뺌\t\0옛\0새\0" → 새 경로로.
    public static func numstat(_ data: Data) -> [String: LineCounts] {
        let fields = split(data)
        var result: [String: LineCounts] = [:]
        var index = 0
        while index < fields.count {
            let parts = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            index += 1
            guard parts.count == 3 else { continue }
            var path = parts[2]
            if path.isEmpty, index + 1 < fields.count {
                path = fields[index + 1]
                index += 2
            }
            result[path] = LineCounts(added: Int(parts[0]), deleted: Int(parts[1]))
        }
        return result
    }

    /// 커밋 목록(`git log --format=` + `logFormat`)
    public static let logFormat = "%H%x1f%h%x1f%an%x1f%at%x1f%D%x1f%s%x1e"

    public static func commits(_ data: Data) -> [GitCommit] {
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\u{1e}").compactMap { record in
            let fields = record.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", maxSplits: 5, omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count == 6, !fields[0].isEmpty else { return nil }
            let refs = fields[4].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return GitCommit(hash: fields[0], short: fields[1], author: fields[2],
                             date: Date(timeIntervalSince1970: TimeInterval(fields[3]) ?? 0), refs: refs, subject: fields[5])
        }
    }

    /// 커밋 하나의 바뀐 파일(`git diff-tree -r -z -M --name-status --root <커밋>`). "R100\0옛\0새\0".
    public static func commitFiles(_ data: Data) -> [GitCommitFile] {
        let fields = split(data)
        var result: [GitCommitFile] = []
        var index = 0
        while index < fields.count {
            let code = fields[index]
            index += 1
            guard let letter = code.first, letter.isLetter, index < fields.count else { continue }
            if letter == "R" || letter == "C", index + 1 < fields.count {
                result.append(GitCommitFile(status: letter, path: fields[index + 1], origPath: fields[index]))
                index += 2
            } else {
                result.append(GitCommitFile(status: letter, path: fields[index], origPath: nil))
                index += 1
            }
        }
        return result
    }

    /// `git rev-list --left-right --count HEAD...@{upstream}` → (올릴 것, 받을 것)
    public static func aheadBehind(_ data: Data) -> (ahead: Int, behind: Int)? {
        let parts = String(decoding: data, as: UTF8.self).split(whereSeparator: { $0 == "\t" || $0 == " " || $0.isNewline })
        guard parts.count == 2, let ahead = Int(parts[0]), let behind = Int(parts[1]) else { return nil }
        return (ahead, behind)
    }

    /// NUL 로 나눈 필드(빈 필드도 남긴다 — numstat 의 이름 바꿈 표시). 끝의 NUL 뒤 빈 필드만 뺀다.
    static func split(_ data: Data) -> [String] {
        var fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if fields.last == "" { fields.removeLast() }
        return fields
    }
}

public struct LineCounts: Equatable, Sendable {
    /// nil = 바이너리
    public var added: Int?
    public var deleted: Int?

    public init(added: Int?, deleted: Int?) {
        self.added = added
        self.deleted = deleted
    }
}

public struct GitCommit: Equatable, Hashable, Sendable {
    public var hash: String
    public var short: String
    public var author: String
    public var date: Date
    /// HEAD -> main, origin/main, tag: v1 …
    public var refs: [String]
    public var subject: String

    public init(hash: String, short: String, author: String, date: Date, refs: [String], subject: String) {
        self.hash = hash
        self.short = short
        self.author = author
        self.date = date
        self.refs = refs
        self.subject = subject
    }
}

public struct GitCommitFile: Equatable, Hashable, Sendable {
    /// A·M·D·R·C·T
    public var status: Character
    public var path: String
    public var origPath: String?

    public init(status: Character, path: String, origPath: String?) {
        self.status = status
        self.path = path
        self.origPath = origPath
    }
}

/// "3분 전"·"어제"·"12월 3일" 처럼 짧게
public enum RelativeTime {
    public static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "방금" }
        if seconds < 3600 { return "\(Int(seconds / 60))분 전" }
        if seconds < 86_400, calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600))시간 전" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "어제" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 7 { return "\(days)일 전" }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let nowYear = calendar.component(.year, from: now)
        if parts.year == nowYear { return "\(parts.month ?? 0)월 \(parts.day ?? 0)일" }
        return "\(parts.year ?? 0).\(parts.month ?? 0).\(parts.day ?? 0)"
    }
}
