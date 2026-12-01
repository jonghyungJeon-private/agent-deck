import EditorCore
import XCTest

final class FileNameSearchTests: XCTestCase {
    private let paths = [
        "Sources/AgentDeck/FilesToolController.swift",
        "Sources/AgentDeck/FilesWatcher.swift",
        "Sources/AgentDeck/CodeNavigator.swift",
        "Sources/EditorCore/SymbolIndex.swift",
        "packages/abx/skill/SKILL.md",
        "docs/skill-notes.md",
        "docs/회의록.md",
        "README.md",
        "Package.swift",
    ]

    private func names(_ query: String) -> [String] { FileNameSearch.search(paths, query: query).map(\.path) }

    func testEmptyQueryFindsNothing() {
        XCTAssertEqual(names(""), [])
        XCTAssertEqual(names("   "), [])
    }

    func testCamelHumps() {
        XCTAssertEqual(names("FTC").first, "Sources/AgentDeck/FilesToolController.swift")
        XCTAssertEqual(names("ftc").first, "Sources/AgentDeck/FilesToolController.swift")
        XCTAssertEqual(names("codenav"), ["Sources/AgentDeck/CodeNavigator.swift"])
    }

    func testExactNameFirst() {
        // 이름 전체가 같으면(확장자 빼고도) 앞으로
        XCTAssertEqual(names("readme.md").first, "README.md")
        XCTAssertEqual(names("package").first, "Package.swift")
    }

    func testSubstringInsideWord() {
        // 낱말 머리가 아닌 곳에서 시작하는 글(한글 이름)도 찾는다
        XCTAssertEqual(names("의록"), ["docs/회의록.md"])
        XCTAssertEqual(names("watcher"), ["Sources/AgentDeck/FilesWatcher.swift"])
    }

    func testFolderPieces() {
        XCTAssertEqual(names("abx/skill"), ["packages/abx/skill/SKILL.md"])
        XCTAssertEqual(names("docs/skill"), ["docs/skill-notes.md"])
        XCTAssertEqual(Set(names("editorcore/")), ["Sources/EditorCore/SymbolIndex.swift"])
        XCTAssertEqual(names("nope/skill"), [])
    }

    func testMatchedPositionsAreUTF16() {
        let hit = FileNameSearch.search(paths, query: "의록").first
        XCTAssertEqual(hit?.matched, [1, 2])
        let ascii = FileNameSearch.search(paths, query: "FTC").first
        XCTAssertEqual(ascii?.matched, [0, 5, 9])
    }

    func testLimit() {
        let many = (0..<500).map { "dir/file\($0).txt" }
        XCTAssertEqual(FileNameSearch.search(many, query: "file", limit: 50).count, 50)
    }
}
