@testable import EditorCore
import Foundation
import XCTest

final class MermaidBlocksTests: XCTestCase {
    private let image = MermaidImage(svg: "<svg xmlns=\"http://www.w3.org/2000/svg\"/>", width: 120.2, height: 40)

    private func renderer() throws -> MarkdownRenderer {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Markdown/marked.umd.js")
        return try XCTUnwrap(MarkdownRenderer(script: String(contentsOf: url, encoding: .utf8)))
    }

    func testFindsMermaidFencesInSanitizedMarkdown() throws {
        let markdown = """
        # 흐름

        ```mermaid
        flowchart TD
          A[시작<br/>"따옴표" & 'a'] --> B{끝?}
        ```

        ```swift
        let a = 1
        ```

        ```mermaid
        stateDiagram-v2
          [*] --> A
        ```
        """
        let html = try renderer().html(markdown)
        let sources = MermaidBlocks.sources(in: html)
        XCTAssertEqual(sources, [
            "flowchart TD\n  A[시작<br/>\"따옴표\" & 'a'] --> B{끝?}\n",
            "stateDiagram-v2\n  [*] --> A\n",
        ])
    }

    func testSubstituteReplacesOnlyRenderedBlocks() throws {
        let html = try renderer().html("a\n\n```mermaid\ngraph LR\n  A-->B\n```\n\n```mermaid\ngraph LR\n  C-->D\n```\n\nz")
        let out = MermaidBlocks.substitute(html) { $0.contains("A-->B") ? .diagram(light: self.image, dark: self.image) : nil }
        XCTAssertTrue(out.hasPrefix("<p>a</p>\n<figure class=\"mermaid\"><img class=\"mermaid-light\" alt=\"Mermaid 다이어그램\" width=\"121\" height=\"40\" "
            + "src=\"data:image/svg+xml;base64,"), out)
        XCTAssertTrue(out.contains("<img class=\"mermaid-dark\""))
        XCTAssertFalse(out.contains("A--&gt;B"))
        XCTAssertTrue(out.contains("<pre><code class=\"language-mermaid\">graph LR\n  C--&gt;D\n</code></pre>"), out)
        XCTAssertTrue(out.hasSuffix("<p>z</p>\n"))
        let base64 = try XCTUnwrap(out.components(separatedBy: "base64,").dropFirst().first?.components(separatedBy: "\"").first)
        XCTAssertEqual(Data(base64Encoded: base64).map { String(decoding: $0, as: UTF8.self) }, image.svg)
    }

    func testFailureKeepsCodeAndEscapesMessage() throws {
        let html = try renderer().html("```mermaid\ngraph ((\n```")
        let out = MermaidBlocks.substitute(html) { _ in .failure("Parse error <script>alert(1)</script>") }
        XCTAssertTrue(out.contains("<div class=\"mermaid-error\"><p>Mermaid 다이어그램을 그리지 못했습니다</p>"
            + "<pre>Parse error &lt;script&gt;alert(1)&lt;/script&gt;</pre></div><pre><code class=\"language-mermaid\">graph ((\n</code></pre>"), out)
    }

    func testNoBlocksAndLimits() {
        XCTAssertEqual(MermaidBlocks.substitute("<p>x</p>") { _ in .failure("x") }, "<p>x</p>")
        XCTAssertEqual(MermaidBlocks.sources(in: "<pre><code class=\"language-mermaid\">  \n</code></pre>"), [])
        XCTAssertEqual(MermaidBlocks.sources(in: "<pre><code class=\"language-mermaid\">never closed"), [])
        let big = String(repeating: "a", count: MermaidBlocks.maxSource + 1)
        XCTAssertEqual(MermaidBlocks.sources(in: "<pre><code class=\"language-mermaid\">\(big)</code></pre>"), [])
        let many = String(repeating: "<pre><code class=\"language-mermaid\">graph LR</code></pre>", count: MermaidBlocks.maxBlocks + 5)
        XCTAssertEqual(MermaidBlocks.sources(in: many).count, MermaidBlocks.maxBlocks)
    }

    func testRawHTMLLookalikeIsOnlyDiagramText() throws {
        // 날 HTML 로 같은 모양을 만들어도 안의 글은 이스케이프된 다이어그램 글일 뿐이다
        let html = try renderer().html("<pre><code class=\"language-mermaid\">graph LR\n<img src=x onerror=alert(1)></code></pre>")
        XCTAssertFalse(html.contains("onerror"))
        let sources = MermaidBlocks.sources(in: html)
        XCTAssertEqual(sources.count, 1)
        XCTAssertFalse(sources[0].contains("onerror"))
    }
}
