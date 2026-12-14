import Foundation
import TermLayout
import XCTest

final class GitChangesTests: XCTestCase {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    func testStatusParsingAndSections() {
        let raw = "M  staged.swift\0 M work.swift\0MM both.swift\0R  new name.swift\0old name.swift\0?? 새 파일.txt\0UU conflict.swift\0!! .build/\0 D gone.swift\0"
        let changes = GitOutput.changes(data(raw))
        XCTAssertEqual(changes.count, 7) // 무시된 것은 뺀다
        XCTAssertEqual(changes[3], GitChange(path: "new name.swift", origPath: "old name.swift", x: "R", y: " "))
        let sections = GitOutput.sections(changes)
        XCTAssertEqual(sections.map(\.section), [.conflicted, .staged, .unstaged, .untracked])
        XCTAssertEqual(sections[0].changes.map(\.path), ["conflict.swift"])
        XCTAssertEqual(sections[1].changes.map(\.path), ["both.swift", "new name.swift", "staged.swift"])
        XCTAssertEqual(sections[2].changes.map(\.path), ["both.swift", "gone.swift", "work.swift"])
        XCTAssertEqual(sections[3].changes.map(\.path), ["새 파일.txt"])
        XCTAssertEqual(GitChangeSection.unstaged.letter(sections[2].changes[1]), "D")
        XCTAssertEqual(GitChangeSection.staged.letter(sections[1].changes[1]), "R")
        XCTAssertTrue(GitOutput.changes(Data()).isEmpty)
    }

    func testNumstat() {
        let raw = "3\t1\ta.swift\0-\t-\timage.png\0" + "2\t0\t\0old.swift\0new.swift\0"
        let counts = GitOutput.numstat(data(raw))
        XCTAssertEqual(counts["a.swift"], LineCounts(added: 3, deleted: 1))
        XCTAssertEqual(counts["image.png"], LineCounts(added: nil, deleted: nil))
        XCTAssertEqual(counts["new.swift"], LineCounts(added: 2, deleted: 0))
        XCTAssertNil(counts["old.swift"])
    }

    func testLogParsing() {
        let raw = "abc123full\u{1f}abc123\u{1f}홍길동\u{1f}1700000000\u{1f}HEAD -> main, origin/main\u{1f}첫 커밋: a\u{1f}b\u{1e}\n"
            + "def456full\u{1f}def456\u{1f}kim\u{1f}1690000000\u{1f}\u{1f}둘째\u{1e}\n"
        let commits = GitOutput.commits(data(raw))
        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(commits[0].refs, ["HEAD -> main", "origin/main"])
        XCTAssertEqual(commits[0].subject, "첫 커밋: a\u{1f}b") // 제목 안의 구분 글자도 제목으로
        XCTAssertEqual(commits[0].date, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(commits[1].refs, [])
        XCTAssertEqual(commits[1].author, "kim")
    }

    func testCommitFilesAndAheadBehind() {
        let raw = "M\0a.swift\0A\0b c.swift\0R087\0old.swift\0new.swift\0D\0gone.swift\0"
        XCTAssertEqual(GitOutput.commitFiles(data(raw)), [
            GitCommitFile(status: "M", path: "a.swift", origPath: nil),
            GitCommitFile(status: "A", path: "b c.swift", origPath: nil),
            GitCommitFile(status: "R", path: "new.swift", origPath: "old.swift"),
            GitCommitFile(status: "D", path: "gone.swift", origPath: nil),
        ])
        XCTAssertEqual(GitOutput.aheadBehind(data("2\t5\n"))?.ahead, 2)
        XCTAssertEqual(GitOutput.aheadBehind(data("2\t5\n"))?.behind, 5)
        XCTAssertNil(GitOutput.aheadBehind(data("")))
    }

    func testRelativeTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15))!
        XCTAssertEqual(RelativeTime.short(now.addingTimeInterval(-30), now: now, calendar: calendar), "방금")
        XCTAssertEqual(RelativeTime.short(now.addingTimeInterval(-600), now: now, calendar: calendar), "10분 전")
        XCTAssertEqual(RelativeTime.short(now.addingTimeInterval(-7200), now: now, calendar: calendar), "2시간 전")
        XCTAssertEqual(RelativeTime.short(now.addingTimeInterval(-86_400), now: now, calendar: calendar), "어제")
        XCTAssertEqual(RelativeTime.short(now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar), "3일 전")
        XCTAssertEqual(RelativeTime.short(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2))!, now: now, calendar: calendar), "3월 2일")
        XCTAssertEqual(RelativeTime.short(calendar.date(from: DateComponents(year: 2025, month: 3, day: 2))!, now: now, calendar: calendar), "2025.3.2")
    }
}
