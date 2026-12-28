import Foundation

/// 사람 입력을 어느 탭에 보낼지(순수 로직 — 보내기는 `post` 가 한다). 한 줄(queue)에서만 부른다.
/// 입력은 지금 보는 탭이면서 사람이 쥔 탭에만 간다. 누르던 버튼과 조합 중인 글자는 보낸 탭을 기억했다가, 보는 탭이 바뀌거나
/// 제어를 돌려주기 **전에** 그 탭에서 정리한다 — 늦게 정리하면 옮겨 간 탭(에이전트의 탭일 수 있다)에 가거나 버려진다.
public final class BrowserInputGate {
    public typealias Tab = BrowserOverview.TabRef

    private let control: (Tab) -> AbxStatus.Control?
    private let post: (Tab, String, [String: Any]) -> Void
    /// 지금 보는 탭
    private var tab: Tab?
    /// 그 탭에서 누르고 있는 버튼과 마지막 자리
    private var pressed: [BrowserInput.Button] = []
    private var point = CGPoint.zero
    /// 그 탭에 조합 중인 글자를 보냈다
    private var composing = false
    /// 누르거나 조합하던 중에 "넘기는 중"이 됐다: 다시 내 차례가 되면 정리한다
    private var interrupted = false

    /// control: 그 탭의 제어(돌려주는 중이면 user 가 아닌 것으로)
    public init(control: @escaping (Tab) -> AbxStatus.Control?, post: @escaping (Tab, String, [String: Any]) -> Void) {
        self.control = control
        self.post = post
    }

    /// 보는 탭을 정한다(격자·닫힌 탭이면 nil). 실제로 옮기기 전에 부른다. 같은 탭이면 제어가 넘어갔는지만 본다
    public func look(at next: Tab?) {
        guard next == tab else {
            release()
            tab = next
            return
        }
        guard let tab, !pressed.isEmpty || composing else { return }
        switch control(tab) {
        case .user: if interrupted { release() }
        case .switching: interrupted = true
        default: forget()
        }
    }

    /// `target`: 사람이 입력할 때 보던 탭. 그새 다른 탭으로 옮겼거나 내가 쥐지 않았으면 버리고 false
    @discardableResult
    public func send(_ method: String, _ params: [String: Any], to target: String) -> Bool {
        guard let tab, tab.targetId == target, control(tab) == .user else { return false }
        switch method {
        case "Input.dispatchMouseEvent": guard track(params) else { return false }
        case "Input.imeSetComposition": composing = (params["text"] as? String)?.isEmpty == false
        case "Input.insertText": composing = false
        default: break
        }
        post(tab, method, params)
        return true
    }

    /// 누르던 버튼을 떼고 조합 중인 글자를 지운다(돌려주기 전·화면을 멈추기 전)
    public func release() {
        defer { forget() }
        guard let tab, control(tab) == .user else { return }
        for button in pressed { post(tab, "Input.dispatchMouseEvent", BrowserInput.mouse(.released, at: point, button: button)) }
        if composing { post(tab, "Input.imeSetComposition", ["text": "", "selectionStart": 0, "selectionEnd": 0]) }
    }

    private func forget() {
        pressed = []
        composing = false
        interrupted = false
    }

    /// 이 탭에서 누르지 않은 버튼의 끌기·떼기(다른 탭에서 누른 채 넘어온 것)는 보내지 않는다
    private func track(_ params: [String: Any]) -> Bool {
        guard let kind = (params["type"] as? String).flatMap(BrowserInput.MouseKind.init) else { return true } // 휠
        let button = (params["button"] as? String).flatMap(BrowserInput.Button.init) ?? .none
        if kind != .pressed, button != .none, !pressed.contains(button) { return false }
        if let x = params["x"] as? CGFloat, let y = params["y"] as? CGFloat { point = CGPoint(x: x, y: y) }
        switch kind {
        case .pressed: if button != .none, !pressed.contains(button) { pressed.append(button) }
        case .released: pressed.removeAll { $0 == button }
        case .moved: break
        }
        return true
    }
}
