import Foundation

/// Mermaid 로 그린 그림 한 장(SVG 글과 크기, CSS px).
public struct MermaidImage: Equatable {
    public var svg: String
    public var width: Double
    public var height: Double

    public init(svg: String, width: Double, height: Double) {
        self.svg = svg
        self.width = width
        self.height = height
    }
}

/// 다이어그램 하나를 그린 결과. 라이트·다크 두 벌을 그려 두고 미리보기의 CSS 가 화면 모양에 맞는 것을 보인다.
public enum MermaidResult: Equatable {
    case diagram(light: MermaidImage, dark: MermaidImage)
    case failure(String)
}

/// 거른 미리보기 HTML(`HTMLSanitizer` 결과) 속 mermaid 코드 블록(```mermaid)을 찾고 그림으로 바꾼다.
/// 거른 HTML 의 `<` 는 모두 거르개가 만든 태그라, marked 가 만든 `<pre><code class="language-mermaid">` 모양 그대로 찾으면 된다
/// (Markdown 속 날 HTML 로 같은 모양을 만들어도 결과는 그 글을 다이어그램으로 그리는 것뿐이다).
public enum MermaidBlocks {
    static let open = "<pre><code class=\"language-mermaid\">"
    static let close = "</code></pre>"
    /// 한 문서에서 그릴 블록 수·블록 하나의 글 크기 상한(넘으면 코드 블록 그대로 둔다)
    public static let maxBlocks = 50
    public static let maxSource = 50_000

    /// 블록들의 원문(문서 순서, 중복 포함). 상한을 넘는 블록은 뺀다.
    public static func sources(in html: String) -> [String] {
        blocks(in: html).map(\.source)
    }

    /// 그린 결과가 있는 블록을 그림(또는 오류 안내 + 원래 코드 블록)으로 바꾼다. 결과가 없으면(아직 그리는 중) 코드 블록 그대로.
    public static func substitute(_ html: String, results: (String) -> MermaidResult?) -> String {
        let found = blocks(in: html)
        guard !found.isEmpty else { return html }
        var out = ""
        out.reserveCapacity(html.utf8.count)
        var cursor = html.startIndex
        for block in found {
            out += html[cursor..<block.range.lowerBound]
            let original = String(html[block.range])
            switch results(block.source) {
            case .diagram(let light, let dark)?:
                out += figure(light: light, dark: dark)
            case .failure(let message)?:
                out += "<div class=\"mermaid-error\"><p>Mermaid 다이어그램을 그리지 못했습니다</p><pre>"
                    + HTMLSanitizer.escape(message) + "</pre></div>" + original
            case nil:
                out += original
            }
            cursor = block.range.upperBound
        }
        out += html[cursor...]
        return out
    }

    /// 그림 두 벌(라이트·다크). SVG 는 `data:` 그림으로만 넣는다 — 그림으로 읽은 SVG 는 스크립트를 돌리지 않고 바깥 자원을 읽지 않는다.
    static func figure(light: MermaidImage, dark: MermaidImage) -> String {
        "<figure class=\"mermaid\">" + image(light, theme: "light") + image(dark, theme: "dark") + "</figure>"
    }

    static func image(_ image: MermaidImage, theme: String) -> String {
        let width = max(1, Int(image.width.rounded(.up)))
        let height = max(1, Int(image.height.rounded(.up)))
        return "<img class=\"mermaid-\(theme)\" alt=\"Mermaid 다이어그램\" width=\"\(width)\" height=\"\(height)\" "
            + "src=\"data:image/svg+xml;base64,\(Data(image.svg.utf8).base64EncodedString())\">"
    }

    struct Block {
        var range: Range<String.Index>
        var source: String
    }

    static func blocks(in html: String) -> [Block] {
        var result: [Block] = []
        var searchStart = html.startIndex
        while result.count < maxBlocks, let start = html.range(of: open, range: searchStart..<html.endIndex) {
            guard let end = html.range(of: close, range: start.upperBound..<html.endIndex) else { break }
            searchStart = end.upperBound
            let escaped = html[start.upperBound..<end.lowerBound]
            guard escaped.utf8.count <= maxSource * 6 else { continue }
            let source = HTMLSanitizer.decodeEntities(String(escaped))
            guard source.count <= maxSource, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result.append(Block(range: start.lowerBound..<end.upperBound, source: source))
        }
        return result
    }
}
