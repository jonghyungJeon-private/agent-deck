import Foundation

/// Claude Code 의 PreToolUse(Bash): 서브에이전트가 자기 작업 공간을 정하지 않고 abx 로 페이지를 쓰면 거절한다.
/// 서브에이전트 셸의 환경 변수에는 메인과 구별할 값이 없어, 대상을 적지 않은 명령은 메인·다른 서브에이전트의 탭에 닿는다.
/// 셸을 흉내 내는 정도는 "실제로 실행되는 abx 호출"을 찾는 데까지만이다. 판단이 안 되면 통과시키고, 명령을 고쳐 쓰지 않는다.
public enum AbxHookGuard {
    /// 대상을 정해야 하는 abx 하위 명령(abx 고유 명령 + 페이지를 쓰는 엔진 통과 명령). 여기 없는 것은 통과.
    /// space·browser·status·help·skill·doctor·up·down·rest 는 페이지를 쓰지 않고, tab 은 아래에서 따로 본다.
    static let pageCommands: Set<String> = [
        "open", "view", "snap", "query", "do", "read", "look", "device", "done", "handoff", "resume",
        "goto", "navigate", "back", "forward", "reload", "pushstate", "snapshot", "screenshot", "pdf", "eval", "get", "is",
        "find", "click", "dblclick", "hover", "focus", "fill", "type", "press", "key", "keyboard", "keydown", "keyup",
        "check", "uncheck", "select", "drag", "upload", "download", "scroll", "scrollintoview", "scrollinto", "swipe", "tap",
        "mouse", "wait", "frame", "dialog", "console", "errors", "highlight", "set", "network", "cookies", "storage",
        "trace", "record", "profiler", "inspect", "clipboard", "diff", "batch", "vitals", "react",
    ]

    /// 이보다 긴 명령은 따져 보지 않고 통과시킨다(훅은 모든 Bash 호출마다 돈다)
    static let maxLength = 100_000

    /// 거절하면 모델에게 보일 이유, 통과면 nil. agentId 가 없으면(메인) 언제나 통과.
    /// environment 는 claude 가 셸에 물려주는 환경(훅 프로세스의 환경)이다.
    public static func denyReason(command: String, agentId: String?, environment: [String: String] = [:]) -> String? {
        guard let agentId, !agentId.isEmpty, command.utf8.count <= maxLength, command.contains("abx") else { return nil }
        var scan = Scan(exported: !(environment["ABX_SPACE"] ?? "").isEmpty)
        if let call = scan.run(command, nesting: 0) { return reason(call) }
        // 인자가 펼쳐지는 호출은, abx 호출이 아닌 곳(대입·배열·함수 인자)에 --space·--tab 이 적혀 있으면 그것일 수 있어 통과
        if let call = scan.unsure, !scan.named { return reason(call) }
        return nil
    }

    static func reason(_ call: String) -> String {
        "AgentDeck: 서브에이전트가 자기 작업 공간을 정하지 않고 '\(call)' 를 실행하려 했습니다. "
            + "브라우저는 메인·다른 서브에이전트와 함께 쓰므로 남의 탭을 읽거나 누를 수 있습니다. "
            + "먼저 abx space --new \"<작업 이름>\" 으로 자기 공간을 만들고, 출력된 id(sN)를 페이지를 쓰는 모든 abx 명령에 "
            + "--space sN 으로 붙이세요. 예: abx open --space sN <url>, abx done --space sN"
    }

    /// sh -c·eval 의 글자를 다시 읽는 깊이
    static let maxNesting = 3

    /// 셸 글 하나를 앞에서부터 따라가며 abx 호출을 본다
    private struct Scan {
        /// 뒤 명령에 이어지는 ABX_SPACE 가 있는지(알 수 없게 된 뒤에도 true: 통과)
        var exported: Bool
        /// abx 호출이 아닌 곳에 --space·--tab 이 적혀 있는지
        var named = false
        /// 인자가 펼쳐져 그 안에 대상이 들어 있을 수도 있는 첫 호출
        var unsure: String?

        /// 대상 없이 페이지를 쓰는 것이 분명한 첫 호출("abx <하위 명령>")
        mutating func run(_ script: String, nesting: Int) -> String? {
            var shell = Shell(script)
            guard shell.parse() else { return nil }
            if shell.namedInBraces { named = true }
            note(shell.literalWords[...])
            for words in shell.commands {
                if let call = command(words, nesting: nesting) { return call }
            }
            return nil
        }

        mutating func note(_ words: ArraySlice<Word>) {
            if !named, words.contains(where: \.namesScope) { named = true }
        }

        /// 한 단순 명령
        private mutating func command(_ words: [Word], nesting: Int) -> String? {
            var rest = words[...]
            while let first = rest.first, first.isKeyword { rest.removeFirst() }
            // 이 명령에만 걸리는 ABX_SPACE(앞붙임 대입·env)
            var local: Bool?
            func takeAssignments() {
                while let (name, value) = rest.first?.assignment {
                    if name == "ABX_SPACE" { local = !value.isEmpty }
                    rest.removeFirst()
                }
            }
            takeAssignments()
            guard let head = rest.first else {
                // 대입만 있는 명령(ABX_SPACE=s2)은 뒤에도 남는다
                if let local { exported = local }
                note(words[...])
                return nil
            }
            switch head.text {
            case "export", "declare", "typeset", "readonly", "local":
                for word in rest.dropFirst() {
                    if let (name, value) = word.assignment {
                        if name == "ABX_SPACE" { exported = !value.isEmpty }
                    } else if word.text == "ABX_SPACE" {
                        exported = true  // 값을 여기서 알 수 없다
                    }
                }
                note(words[...])
                return nil
            case "unset":
                if rest.dropFirst().contains(where: { $0.text == "ABX_SPACE" }) { exported = false }
                note(words[...])
                return nil
            default: break
            }
            // 다른 명령을 대신 실행하는 앞말. 모르는 옵션이 나오면 그대로 두어 아래에서 통과된다.
            wrappers: while let word = rest.first {
                switch word.text {
                case "env":
                    rest.removeFirst()
                    while let option = rest.first, option.text.hasPrefix("-") {
                        rest.removeFirst()
                        if option.text == "-i" || option.text == "-" { local = false }
                        if option.text == "-u", let name = rest.popFirst(), name.text == "ABX_SPACE" { local = false }
                    }
                    takeAssignments()
                case "command", "builtin", "exec", "nohup", "time", "rtk":
                    rest.removeFirst()
                    if word.text == "time", rest.first?.text == "-p" { rest.removeFirst() }
                    if word.text == "rtk", rest.first?.text == "proxy" { rest.removeFirst() }
                case "nice":
                    rest.removeFirst()
                    if rest.first?.text == "-n" { rest = rest.dropFirst(2) }
                case "timeout", "gtimeout":
                    rest.removeFirst()
                    while let option = rest.first, option.text.hasPrefix("-") {
                        rest.removeFirst()
                        if ["-s", "-k", "--signal", "--kill-after"].contains(option.text) { rest = rest.dropFirst() }
                    }
                    rest = rest.dropFirst()  // 시간
                default: break wrappers
                }
            }
            guard let program = rest.first else {
                note(words[...])
                return nil
            }
            switch program.text {
            case "source", ".": exported = true  // 읽어 들인 파일이 ABX_SPACE 를 정했을 수 있다
            case "read":
                if rest.contains(where: { $0.text == "ABX_SPACE" }) { exported = true }
            case "eval":
                let args = rest.dropFirst()
                // 펼친 글을 실행하면 무엇이 정해지는지 알 수 없다
                if args.contains(where: \.expanded) { exported = true; break }
                guard nesting < AbxHookGuard.maxNesting else { break }
                note(words[..<rest.startIndex])
                let outer = exported
                if let local { exported = local }
                let call = run(args.map(\.text).joined(separator: " "), nesting: nesting + 1)
                if local != nil { exported = outer }
                return call
            default:
                switch (program.text as NSString).lastPathComponent {
                case "abx":
                    note(words[..<rest.startIndex])
                    return local ?? exported ? nil : call(rest.dropFirst())
                case "sh", "bash", "zsh":
                    guard nesting < AbxHookGuard.maxNesting, let index = Self.scriptIndex(rest.dropFirst()),
                          !words[index].expanded else { break }
                    note(words[..<index])
                    note(words[(index + 1)...])
                    let outer = exported
                    exported = local ?? exported
                    let call = run(words[index].text, nesting: nesting + 1)
                    exported = outer
                    return call
                default: break
                }
            }
            note(words[...])
            return nil
        }

        /// 셸의 -c 뒤에 오는 글의 자리
        private static func scriptIndex(_ args: ArraySlice<Word>) -> Int? {
            var index = args.startIndex
            var command = false
            while index < args.endIndex {
                let text = args[index].text
                if text == "--" {
                    index += 1
                    break
                }
                guard text.count > 1, text.hasPrefix("-") || text.hasPrefix("+") else { break }
                if !text.hasPrefix("--") {
                    if text.hasPrefix("-"), text.contains("c") { command = true }
                    if text.hasSuffix("o") || text.hasSuffix("O") { index += 1 }  // -o pipefail
                }
                index += 1
            }
            return command && index < args.endIndex ? index : nil
        }

        /// abx 뒤의 인자. 대상 없이 페이지를 쓰면 "abx <하위 명령>", 인자가 펼쳐져 확실하지 않으면 unsure 에 둔다.
        private mutating func call(_ args: ArraySlice<Word>) -> String? {
            var positional: [String] = []
            var skipValue = false
            var all = false
            var splits = false
            for word in args {
                if word.splits { splits = true }
                let text = word.text
                if skipValue { skipValue = false; continue }
                if ["--help", "-h", "--tab", "--space"].contains(text) || text.hasPrefix("--tab=") || text.hasPrefix("--space=") {
                    return nil
                }
                if ["--browser", "--device", "--label", "--keep"].contains(text) { skipValue = true; continue }
                if text == "--all" { all = true }
                if !text.hasPrefix("-") { positional.append(text) }
            }
            guard let command = positional.first, let call = Self.pageCall(command, positional.dropFirst().first, all: all)
            else { return nil }
            guard splits else { return call }
            if unsure == nil { unsure = call }
            return nil
        }

        private static func pageCall(_ command: String, _ next: String?, all: Bool) -> String? {
            switch command {
            case "tab":
                // 목록·tN 을 짚는 것(close·adopt·tN …)은 통과, 새 탭은 어느 공간인지 정해야 한다
                return next == "new" ? "abx tab new" : nil
            case "device" where next == "list": return nil
            case "handoff" where all, "resume" where all: return nil
            default: return AbxHookGuard.pageCommands.contains(command) ? "abx \(command)" : nil
            }
        }
    }

    static let keywords: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "!", "{", "}"]

    struct Word {
        var text = ""
        /// 따옴표·백슬래시가 섞였는지
        var quoted = false
        /// 바깥 셸이 값을 바꿔 넣는지($·백틱) — 적힌 글자 그대로가 아니다
        var expanded = false
        /// 펼치면 여러 낱말이 될 수 있는지(따옴표 밖의 $·백틱, "$@", "${a[@]}") — --space 가 그 안에 있을 수 있다
        var splits = false
        /// 앞에서부터 따옴표 없이 적힌 글자 수(이름=값 대입인지 본다)
        var plain = 0

        var isKeyword: Bool { !quoted && text.utf8.count <= 5 && AbxHookGuard.keywords.contains(text) }

        /// 낱말(대입이면 값)에 --space·--tab 이 적혀 있는지
        var namesScope: Bool {
            let value = assignment?.value ?? text
            guard value.contains("--") else { return false }
            return value.split(whereSeparator: \.isWhitespace).contains {
                $0 == "--space" || $0 == "--tab" || $0.hasPrefix("--space=") || $0.hasPrefix("--tab=")
            }
        }

        var assignment: (name: String, value: String)? {
            let scalars = text.unicodeScalars
            guard let equals = scalars.firstIndex(of: "="),
                  scalars.distance(from: scalars.startIndex, to: equals) < plain else { return nil }
            var name = String(scalars[..<equals])
            if name.hasSuffix("+") { name.removeLast() }
            guard let first = name.first, first == "_" || first.isLetter,
                  name.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) else { return nil }
            return (name, String(scalars[scalars.index(after: equals)...]))
        }
    }

    /// 셸 글을 단순 명령들의 낱말 목록으로 나눈다. 따옴표 안·주석·here-document 본문·[[ ]] 안·case 패턴은 명령이 아니고,
    /// $( )·백틱·( )·<( ) 안은 명령이다. 낱말에 붙은 ( )(배열·글롭) 안의 글자도 명령이 아니다.
    /// 따옴표가 안 닫히는 등 읽을 수 없으면 parse 가 false.
    struct Shell {
        private let source: [Unicode.Scalar]
        private var index = 0
        private(set) var commands: [[Word]] = []
        /// 명령이 아닌 괄호 안의 낱말(배열 원소 등)
        private(set) var literalWords: [Word] = []
        /// ${S:+--space $S} 처럼 중괄호 안에 적힌 --space·--tab
        private(set) var namedInBraces = false
        private var broken = false
        private var depth = 0

        init(_ text: String) { source = Array(text.unicodeScalars) }

        mutating func parse() -> Bool {
            list(until: nil)
            return !broken
        }

        private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
            index + offset < source.count ? source[index + offset] : nil
        }

        /// close(")" 나 백틱)를 만날 때까지의 명령들. nil 이면 끝까지. literal 이면 낱말은 명령이 아니다(안의 $( ) 는 명령).
        private mutating func list(until close: Unicode.Scalar?, literal: Bool = false) {
            depth += 1
            defer { depth -= 1 }
            guard depth <= 20 else {
                broken = true
                return
            }
            var words: [Word] = []
            /// words 앞쪽의 셸 예약어 수
            var leading = 0
            var word: Word?
            var redirect = false
            var heredocs: [(delimiter: String, stripTabs: Bool)] = []
            var inTest = false  // [[ … ]] 안
            var cases = 0  // 열린 case 수
            var inPattern = false  // case 의 패턴 자리

            func clearWords() {
                words = []
                leading = 0
            }
            func endWord() {
                guard let finished = word else { return }
                word = nil
                if redirect {
                    redirect = false
                    return
                }
                let bare = !finished.quoted
                if inPattern, words.isEmpty, bare, finished.text == "esac" {
                    cases -= 1
                    inPattern = false
                    return
                }
                if leading == words.count, finished.isKeyword { leading += 1 }
                words.append(finished)
                guard !literal, !inPattern, bare else { return }
                switch finished.text {
                case "[[" where words.count == leading + 1: inTest = true
                case "]]": inTest = false
                case "in" where words.count == leading + 3 && words[leading].text == "case":
                    cases += 1
                    inPattern = true
                    clearWords()
                case "esac" where cases > 0 && words.count == leading + 1: cases -= 1
                default: break
                }
            }
            func endCommand() {
                endWord()
                redirect = false
                if !words.isEmpty {
                    if literal { literalWords.append(contentsOf: words) } else { commands.append(words) }
                }
                clearWords()
            }
            func append(_ scalar: Unicode.Scalar, quoted: Bool) {
                // 낱말을 꺼내 고치고 되넣으면 글자마다 복사돼 긴 인자에서 느려진다. 제자리에서 고친다.
                if word == nil { word = Word() }
                if quoted { word!.quoted = true } else if !word!.quoted { word!.plain += 1 }
                word!.text.unicodeScalars.append(scalar)
            }
            func startQuote() {
                var current = word ?? Word()
                current.quoted = true
                word = current
            }
            /// $·백틱: 값은 모르니 "$" 하나로 적는다
            func expand(quoted: Bool) {
                if word == nil { word = Word() }
                word!.expanded = true
                if !quoted { word!.splits = true }
                append("$", quoted: quoted)
            }

            while !broken, let c = peek() {
                index += 1
                if inPattern {
                    switch c {
                    case ")":
                        endWord()
                        // esac 가 여기서 끝났으면 보통의 ")" 다
                        if inPattern {
                            clearWords()
                            inPattern = false
                            continue
                        }
                    case "(", "|", ";", "&", "\n":
                        endWord()
                        continue
                    default: break
                    }
                }
                // [[ ]] 안의 && || ( ) < > 는 명령을 나누지 않는다
                if inTest, "\n;&|<>()".unicodeScalars.contains(c) {
                    endWord()
                    if inTest { continue }
                }
                if c == close {
                    endCommand()
                    return
                }
                switch c {
                case " ", "\t", "\r": endWord()
                case "\n":
                    endCommand()
                    for heredoc in heredocs { skipHeredoc(heredoc.delimiter, stripTabs: heredoc.stripTabs, close: close) }
                    heredocs = []
                case ";" where cases > 0 && (peek() == ";" || peek() == "&"):
                    endCommand()
                    while let next = peek(), next == ";" || next == "&" { index += 1 }
                    inPattern = true
                case ";", "|": endCommand()
                case "&":
                    if peek() == ">" {
                        endWord()
                        index += 1
                        if peek() == ">" { index += 1 }
                        redirect = true
                    } else {
                        endCommand()
                    }
                case "(":
                    if let current = word, !current.isKeyword {
                        if peek() == ")", current.text.unicodeScalars.last != "=" {
                            // 함수 정의 f()
                            index += 1
                            endCommand()
                        } else {
                            // 배열 대입 a=(…)·글롭: 안의 글자는 명령이 아니다
                            list(until: ")", literal: true)
                        }
                    } else {
                        endCommand()
                        list(until: ")", literal: literal)
                    }
                case ")": endCommand()
                case "#" where word == nil:
                    while let next = peek(), next != "\n" { index += 1 }
                case "<", ">":
                    if peek() == "(" {
                        endWord()
                        index += 1
                        list(until: ")")
                        break
                    }
                    // 2>&1 의 앞 숫자는 인자가 아니다
                    if let current = word, !current.quoted, current.text.allSatisfy(\.isNumber) { word = nil }
                    endWord()
                    if c == "<", peek() == "<", peek(1) != "<" {
                        index += 1
                        heredocs.append(heredocStart())
                        break
                    }
                    while let next = peek(), next == "<" || next == ">" || next == "&" || next == "|" { index += 1 }
                    redirect = true
                case "'":
                    startQuote()
                    while let next = peek(), next != "'" {
                        append(next, quoted: true)
                        index += 1
                    }
                    if peek() == nil { broken = true }
                    index += 1
                case "\"":
                    startQuote()
                    while !broken, let next = peek(), next != "\"" {
                        index += 1
                        if next == "\\", let escaped = peek(), "\"\\$\u{60}\n".unicodeScalars.contains(escaped) {
                            index += 1
                            if escaped != "\n" { append(escaped, quoted: true) }
                        } else if next == "\u{60}" {
                            list(until: "\u{60}")
                            expand(quoted: true)
                        } else if next == "$", peek() == "(" {
                            index += 1
                            list(until: ")")
                            expand(quoted: true)
                        } else {
                            if next == "$", let following = peek(), following.properties.isAlphabetic
                                || following.properties.numericType != nil || "_{@*#?!$-".unicodeScalars.contains(following) {
                                word!.expanded = true
                                if following == "@" || (following == "{" && bracesSplit()) { word!.splits = true }
                            }
                            append(next, quoted: true)
                        }
                    }
                    if peek() == nil { broken = true }
                    index += 1
                case "\u{60}":
                    list(until: "\u{60}")
                    expand(quoted: false)
                case "$":
                    if peek() == "(" {
                        index += 1
                        list(until: ")")
                        expand(quoted: false)
                    } else if peek() == "'" {
                        index += 1
                        startQuote()
                        while let next = peek(), next != "'" {
                            index += 1
                            if next == "\\", let escaped = peek() {
                                append(escaped, quoted: true)
                                index += 1
                            } else {
                                append(next, quoted: true)
                            }
                        }
                        if peek() == nil { broken = true }
                        index += 1
                    } else if peek() == "{" {
                        var inside = ""
                        while let next = peek(), next != "}" {
                            inside.unicodeScalars.append(next)
                            index += 1
                        }
                        if peek() == nil { broken = true }
                        index += 1
                        if inside.contains("--space") || inside.contains("--tab") { namedInBraces = true }
                        expand(quoted: false)
                    } else {
                        expand(quoted: false)
                    }
                case "\\":
                    if let next = peek() {
                        index += 1
                        if next != "\n" { append(next, quoted: true) }
                    }
                default: append(c, quoted: false)
                }
            }
            endCommand()
            if close != nil { broken = true }
        }

        /// 지금 자리의 "{…}" 가 "${@…}"·"${이름[@]…}" 인지(따옴표 안에서도 여러 낱말이 된다)
        private func bracesSplit() -> Bool {
            if peek(1) == "@" { return true }
            var offset = 1
            while let next = peek(offset), next == "_" || next == "!" || next.properties.isAlphabetic
                || next.properties.numericType != nil {
                offset += 1
            }
            return peek(offset) == "[" && peek(offset + 1) == "@" && peek(offset + 2) == "]"
        }

        /// << 뒤의 끝 표시를 읽는다(따옴표는 벗긴다)
        private mutating func heredocStart() -> (delimiter: String, stripTabs: Bool) {
            var stripTabs = false
            if peek() == "-" {
                stripTabs = true
                index += 1
            }
            while peek() == " " || peek() == "\t" { index += 1 }
            var delimiter = ""
            while let next = peek(), !" \t\n;&|<>()".unicodeScalars.contains(next) {
                if !"'\"\\".unicodeScalars.contains(next) { delimiter.unicodeScalars.append(next) }
                index += 1
            }
            return (delimiter, stripTabs)
        }

        private mutating func skipHeredoc(_ delimiter: String, stripTabs: Bool, close: Unicode.Scalar?) {
            while peek() != nil {
                if stripTabs { while peek() == "\t" { index += 1 } }
                var line = ""
                let start = index
                while let next = peek(), next != "\n" {
                    line.unicodeScalars.append(next)
                    index += 1
                }
                if line == delimiter {
                    if peek() != nil { index += 1 }
                    return
                }
                // $( … <<EOF … EOF) 처럼 끝 표시 바로 뒤에서 닫는 경우
                if close == ")", !delimiter.isEmpty, line.hasPrefix(delimiter + ")") {
                    index = start + delimiter.unicodeScalars.count
                    return
                }
                if peek() != nil { index += 1 }
            }
        }
    }
}
