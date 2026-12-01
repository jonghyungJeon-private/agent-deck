import Foundation

/// ⇧⌘O 파일로 이동: 파일 이름 맞추기(IntelliJ "Go to File" 식).
/// - 찾는 글은 파일 이름에 맞춘다: 낙타 혹(`FTC` → FilesToolController.swift, `ftc` 도), 아니면 대소문자 무시 부분 글(`록` → 회의록.md).
/// - `/` 가 있으면 앞쪽은 폴더: 폴더 경로에 차례로 들어 있어야 한다(`abx/skill` → packages/abx/skill/SKILL.md).
///   끝이 `/` 면 그 폴더 안 파일 전부.
public enum FileNameSearch {
    public struct Hit: Equatable {
        /// 루트 기준 상대 경로
        public let path: String
        public let score: Int
        /// 파일 이름 안에서 맞춘 글자 위치(UTF-16, 강조용)
        public let matched: [Int]
    }

    public static func search(_ paths: [String], query: String, limit: Int = 200, cancelled: () -> Bool = { false }) -> [Hit] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        var pieces = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let namePattern = pieces.removeLast().trimmingCharacters(in: .whitespaces)
        let folders = pieces.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let matcher = namePattern.isEmpty ? nil : FuzzyMatcher(namePattern)
        let lowerName = namePattern.lowercased()
        var hits: [Hit] = []
        for (index, path) in paths.enumerated() {
            if index & 4095 == 0, cancelled() { return [] }
            let slash = path.lastIndex(of: "/")
            let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            let folder = slash.map { String(path[..<$0]) } ?? ""
            if !folders.isEmpty, !containsInOrder(folder.lowercased(), folders) { continue }
            var score = 0
            var matched: [Int] = []
            if let matcher {
                if let m = matcher.match(name) {
                    score = m.score
                    matched = utf16Positions(name, utf8: m.positions)
                } else if let range = name.range(of: namePattern, options: [.caseInsensitive]) {
                    // 낱말 중간에서 시작하는 글(한글 이름 등): 낙타 혹 맞추기보다 아래
                    let start = name.utf16.distance(from: name.utf16.startIndex, to: range.lowerBound)
                    let length = name.utf16.distance(from: range.lowerBound, to: range.upperBound)
                    score = 500 + (start == 0 ? 200 : 0)
                    matched = Array(start..<start + length)
                } else {
                    continue
                }
                let lower = name.lowercased()
                let stem = (lower as NSString).deletingPathExtension
                if lower == lowerName { score += 3_000 } else if stem == lowerName { score += 2_000 }
            }
            // 얕은 곳이 조금 먼저
            score -= min(path.utf8.reduce(0) { $0 + ($1 == 47 ? 1 : 0) }, 10) * 5
            hits.append(Hit(path: path, score: score, matched: matched))
        }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.path.count != $1.path.count { return $0.path.count < $1.path.count }
            return $0.path < $1.path
        }
        if hits.count > limit { hits.removeSubrange(limit...) }
        return hits
    }

    /// 폴더 조각들이 경로에 차례로(겹치지 않게) 들어 있는지
    static func containsInOrder(_ folder: String, _ pieces: [String]) -> Bool {
        var rest = folder[...]
        for piece in pieces {
            guard let range = rest.range(of: piece) else { return false }
            rest = rest[range.upperBound...]
        }
        return true
    }

    /// FuzzyMatcher 의 UTF-8 위치 → UTF-16 위치(여러 바이트 글자는 한 번만)
    static func utf16Positions(_ name: String, utf8 positions: [Int]) -> [Int] {
        if name.utf8.count == name.utf16.count { return positions }
        var result: [Int] = []
        for p in positions {
            let index = name.utf8.index(name.utf8.startIndex, offsetBy: p)
            let scalar = index.samePosition(in: name.unicodeScalars) ?? name.unicodeScalars.index(before: name.unicodeScalars.index(after: index))
            let offset = name.utf16.distance(from: name.utf16.startIndex, to: scalar)
            if result.last != offset { result.append(offset) }
        }
        return result
    }
}
