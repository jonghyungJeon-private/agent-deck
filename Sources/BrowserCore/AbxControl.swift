import Foundation

/// 제어 가져오기·돌려주기를 abx 에 부르는 말. 탭 단위로 넘기지 못하는 예전 abx 는 `--tab … --by-user` 를 넘기는 글로 받아
/// "에이전트가 넘김"으로 남기므로, 새 abx 인지 보고 예전 방식(브라우저 전체)으로 부른다.
public enum AbxControl {
    /// `abx status --json` 에서: 탭 단위 넘김을 아는 abx 는 `handoffs` 를 늘 적는다. 읽을 수 없으면 nil
    public static func handsOverTabs(statusJSON data: Data) -> Bool? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], json["control"] != nil else { return nil }
        return json["handoffs"] is [Any]
    }

    public static func take(_ targetId: String, tabs: Bool) -> [String] {
        tabs ? ["handoff", "--tab", targetId, "--by-user", AbxHandoff.takeMessage] : ["handoff", AbxHandoff.takeMessage]
    }

    /// `whole`: 브라우저 전체를 넘긴 것이 남아 있다
    public static func giveBack(_ targetIds: [String], whole: Bool, tabs: Bool) -> [[String]] {
        guard tabs else { return [["resume"]] }
        return whole ? [["resume", "--all", "--by-user"]] : targetIds.map { ["resume", "--tab", $0, "--by-user"] }
    }
}
