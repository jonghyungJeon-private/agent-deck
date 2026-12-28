import Foundation

/// 별도 창을 저절로 다시 열 때 놓을 곳. 사용자가 누른 것이 아니므로 앱을 앞으로 가져오거나 키 창을 뺏지 않고,
/// 다른 앱을 쓰는 중이면 그 앱의 창을 가리지 않는다 — "항상 위"로 정한 창도 AgentDeck 으로 돌아온 뒤에 띄운다.
public enum BrowserQuietOpen {
    public struct Place: Equatable, Sendable {
        public var floating: Bool
        /// 모든 창의 뒤에
        public var behind: Bool
    }

    public static func place(level: BrowserDisplay.Level, appActive: Bool) -> Place {
        Place(floating: appActive && level != .normal, behind: !appActive)
    }
}

/// 머리 줄의 제목·주소를 보일지. 줄이 모자라면 주소가 먼저 줄어드는데(제목이 자리를 먼저 받는다), 받을 자리가 최소 폭보다 좁으면
/// 글자 조각만 남으므로 숨긴다. 줄의 너비와 글의 너비만 보므로 숨긴 뒤에도 답이 바뀌지 않는다(깜빡이지 않는다).
public enum BrowserHeaderFit {
    public static let minimumWidth: Double = 44

    /// available: 줄의 너비, title·address: 글 전체의 너비(보일 것이 없으면 nil), scale: 글꼴 배율
    public static func fit(available: Double, title: Double?, address: Double?, spacing: Double, scale: Double = 1) -> (title: Bool, address: Bool) {
        func fits(_ ideal: Double, in room: Double) -> Bool { room > 0 && room >= min(ideal, minimumWidth * scale) }
        let showsTitle = title.map { fits($0, in: available) } ?? false
        let left = showsTitle ? available - min(title ?? 0, available) - spacing : available
        return (showsTitle, address.map { fits($0, in: left) } ?? false)
    }
}
