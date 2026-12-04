import AppKit
import EditorCore
import WebKit

/// Mermaid 다이어그램 → SVG 두 벌(라이트·다크). 미리보기 하나에 하나씩, 그릴 블록이 생길 때 만들고 미리보기를 닫으면 버린다.
///
/// 안전: 다이어그램 글은 믿을 수 없는 글이다.
/// 1. mermaid 는 미리보기 화면이 아니라 따로 띄운 보이지 않는 웹 화면에서, 페이지 스크립트를 끈 채 앱 전용 스크립트 세계(`world`)에서 돈다.
///    mermaid 의 `securityLevel: 'strict'`(라벨 속 HTML 을 DOMPurify 로 거름, 클릭 동작 끔)을 쓴다.
/// 2. 이 화면은 디스크·쿠키를 남기지 않고(`.nonPersistent`), CSP 로 네트워크·틀·폼을 막고, 처음 페이지 말고는 어디로도 이동하지 않는다.
/// 3. 결과 SVG 는 미리보기에 `data:` 그림(`<img>`)으로만 넣는다 — 그림으로 읽은 SVG 는 스크립트를 돌리지 않고 바깥 자원을 읽지 않는다.
/// 4. 한 장이 `timeout` 을 넘기면(끝나지 않는 배치 등) 웹 화면째 버리고 그 다이어그램은 실패로 남긴다(다시 그리지 않게 `MermaidCache` 에 둔다).
final class MermaidRenderer: NSObject, WKNavigationDelegate {
    /// 넣어 둔 mermaid(앱 묶음 Resources/Mermaid). 한 번 읽어 둔다.
    static let script: String? = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Mermaid/mermaid.min.js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    static let world = WKContentWorld.world(name: "AgentDeckMermaid")
    static let timeout: TimeInterval = 10
    /// 그림 한 장(SVG 글) 상한
    static let maxSVGBytes = 8 << 20

    private var webView: WKWebView?
    private var ready = false
    private var queue: [(source: String, done: (MermaidResult?) -> Void)] = []
    private var current: (source: String, done: (MermaidResult?) -> Void, watchdog: DispatchWorkItem)?
    /// 시험용: 그린 수·실패 수
    private(set) var rendered = 0
    private(set) var failed = 0

    /// 아직 결과가 없는 다이어그램들을 그려 `MermaidCache` 에 넣고, 다 끝나면 done. 그리지 못하면(mermaid 없음 등) 결과 없이 끝난다.
    func render(_ sources: [String], done: @escaping () -> Void) {
        var left = sources.count
        guard left > 0 else { return done() }
        for source in sources {
            enqueue(source) { result in
                if let result { MermaidCache.shared.store(source, result) }
                left -= 1
                if left == 0 { done() }
            }
        }
    }

    /// 웹 화면을 놓는다. 기다리던 것은 결과 없이 끝낸다.
    func close() {
        tearDown()
    }

    private func enqueue(_ source: String, _ done: @escaping (MermaidResult?) -> Void) {
        guard Self.script != nil else { return done(nil) }
        queue.append((source, done))
        if webView == nil { start() }
        pump()
    }

    private func start() {
        guard let script = Self.script else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: script + "\n" + Self.glue, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        // 글자 재기·배치에 쓰는 크기(화면에는 붙이지 않는다)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1200), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        ready = false
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    private func pump() {
        guard ready, current == nil, let webView, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, let current = self.current else { return }
            self.current = nil
            self.failed += 1
            current.done(.failure("시간 안에 그리지 못했습니다(\(Int(Self.timeout))초)"))
            self.tearDown() // 멈춘 스크립트째 버린다. 남은 것은 다음에 새 화면에서
        }
        current = (job.source, job.done, watchdog)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout, execute: watchdog)
        webView.callAsyncJavaScript("return await agentDeckMermaid(src)", arguments: ["src": job.source],
                                    in: nil, in: Self.world) { [weak self] result in
            guard let self, let current = self.current, current.watchdog === watchdog else { return }
            watchdog.cancel()
            self.current = nil
            let parsed = Self.parse(result)
            if case .failure? = parsed { self.failed += 1 } else if parsed != nil { self.rendered += 1 }
            current.done(parsed)
            self.pump()
        }
    }

    private static func parse(_ result: Result<Any, Error>) -> MermaidResult? {
        guard case .success(let value) = result, let object = value as? [String: Any] else { return nil }
        if (object["ok"] as? Bool) != true {
            return .failure((object["error"] as? String) ?? "알 수 없는 오류")
        }
        func image(_ key: String) -> MermaidImage? {
            guard let item = object[key] as? [String: Any], let svg = item["svg"] as? String, svg.utf8.count <= maxSVGBytes,
                  let width = (item["width"] as? NSNumber)?.doubleValue, let height = (item["height"] as? NSNumber)?.doubleValue,
                  width > 0, height > 0 else { return nil }
            return MermaidImage(svg: svg, width: width, height: height)
        }
        guard let light = image("light"), let dark = image("dark") else { return .failure("그림이 너무 크거나 비었습니다") }
        return .diagram(light: light, dark: dark)
    }

    private func tearDown() {
        current?.watchdog.cancel()
        let pending = (current.map { [($0.source, $0.done)] } ?? []) + queue
        current = nil
        queue = []
        ready = false
        if let webView {
            webView.navigationDelegate = nil
            webView.stopLoading()
        }
        webView = nil
        for job in pending { job.1(nil) }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // 처음 읽는 빈 페이지만(라벨 속 링크 등으로 다른 곳에 가지 않는다)
        let first = !ready && navigationAction.targetFrame?.isMainFrame == true
            && navigationAction.request.url?.absoluteString == "about:blank"
        decisionHandler(first ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        ready = true
        pump()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView { tearDown() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView { tearDown() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { tearDown() }
    }

    // MARK: - 페이지·스크립트

    /// 스크립트(앱 세계 것은 CSP 와 상관없이 돈다)·네트워크·틀·폼은 막고, mermaid 가 넣는 스타일만 허용
    static let page = "<!doctype html><html><head><meta charset=\"utf-8\">"
        + "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; "
        + "base-uri 'none'; form-action 'none'\"></head><body></body></html>"

    /// 라이트(default)·다크(dark) 테마로 한 번씩 그려 SVG 글과 크기를 돌려준다.
    /// - HTML 라벨(foreignObject)을 쓴다: WebKit 은 그림으로 읽은 SVG 의 foreignObject 도 그리고, `<br/>` 줄바꿈·글자 폭이 정확하다.
    ///   mermaid 가 준 SVG 글은 HTML 로 읽어(라벨의 `<br>`) XML 로 다시 써야 그림으로 읽힌다.
    /// - 그림 크기는 viewBox 그대로(px) 정해 둔다(mermaid 는 width 100% 라 그림으로는 크기가 없다).
    /// - 한글은 낱말 중간에서 줄을 바꾸지 않는다(`word-break: keep-all`, 재는 때와 보이는 때 모두 SVG 안 스타일로).
    static let glue = #"""
    (function () {
      var font = '-apple-system, BlinkMacSystemFont, "Apple SD Gothic Neo", "Helvetica Neue", sans-serif';
      var css = 'foreignObject div, foreignObject span, foreignObject p { word-break: keep-all; overflow-wrap: break-word; }';
      var counter = 0;
      function config(theme) {
        return { startOnLoad: false, securityLevel: 'strict', theme: theme, fontFamily: font, themeCSS: css,
                 flowchart: { wrappingWidth: 320 } };
      }
      async function draw(src, theme) {
        mermaid.initialize(config(theme));
        var id = 'agentdeck-mermaid-' + (++counter);
        try {
          var out = await mermaid.render(id, src);
          var box = document.createElement('div');
          box.innerHTML = out.svg;
          var svg = box.querySelector('svg');
          if (!svg) throw new Error('mermaid 가 SVG 를 내지 않았습니다');
          var vb = (svg.getAttribute('viewBox') || '').trim().split(/[\s,]+/).map(Number);
          var w = vb.length === 4 ? vb[2] : 0, h = vb.length === 4 ? vb[3] : 0;
          if (!(w > 0 && h > 0)) throw new Error('그림 크기를 알 수 없습니다');
          svg.setAttribute('width', String(Math.ceil(w)));
          svg.setAttribute('height', String(Math.ceil(h)));
          svg.removeAttribute('style');
          return { svg: new XMLSerializer().serializeToString(svg), width: w, height: h };
        } finally {
          [id, 'd' + id, 'i' + id].forEach(function (left) {
            var node = document.getElementById(left);
            if (node) node.remove();
          });
        }
      }
      globalThis.agentDeckMermaid = async function (src) {
        try {
          var light = await draw(src, 'default');
          var dark = await draw(src, 'dark');
          return { ok: true, light: light, dark: dark };
        } catch (e) {
          return { ok: false, error: String((e && e.message) || e) };
        }
      };
    })();
    """#
}

/// 그린 다이어그램(원문 → 결과). 미리보기를 닫았다 열거나 다른 문서에서 같은 다이어그램이면 다시 그리지 않는다. 주 스레드에서만.
final class MermaidCache {
    static let shared = MermaidCache()
    static let limit = 64

    private var entries: [String: MermaidResult] = [:]
    private var order: [String] = []

    subscript(source: String) -> MermaidResult? {
        entries[source]
    }

    func store(_ source: String, _ result: MermaidResult) {
        if entries.updateValue(result, forKey: source) == nil { order.append(source) }
        while order.count > Self.limit { entries.removeValue(forKey: order.removeFirst()) }
    }

    var count: Int { entries.count }
}
