import XCTest
@testable import BrowserCore

final class AbxControlTests: XCTestCase {
    func testDetectsTabHandoffSupport() {
        XCTAssertEqual(AbxControl.handsOverTabs(statusJSON: Data(#"{"session":"x","control":"idle","handoffs":[],"tabs":[]}"#.utf8)), true)
        XCTAssertEqual(AbxControl.handsOverTabs(statusJSON: Data(#"{"session":"x","control":"idle","handoff":null,"tabs":[]}"#.utf8)), false)
        XCTAssertNil(AbxControl.handsOverTabs(statusJSON: Data("error: …".utf8)))
        XCTAssertNil(AbxControl.handsOverTabs(statusJSON: Data()))
    }

    /// 예전 abx 는 `--tab … --by-user` 를 넘기는 글로 받는다: 글이 takeMessage 그대로여야 "내가 조작 중"으로 읽힌다
    func testOldAbxGetsTheOldCommands() {
        XCTAssertEqual(AbxControl.take("T", tabs: true), ["handoff", "--tab", "T", "--by-user", AbxHandoff.takeMessage])
        XCTAssertEqual(AbxControl.take("T", tabs: false), ["handoff", AbxHandoff.takeMessage])
        XCTAssertEqual(AbxControl.giveBack(["T", "U"], whole: false, tabs: true),
                       [["resume", "--tab", "T", "--by-user"], ["resume", "--tab", "U", "--by-user"]])
        XCTAssertEqual(AbxControl.giveBack(["T"], whole: true, tabs: true), [["resume", "--all", "--by-user"]])
        XCTAssertEqual(AbxControl.giveBack(["T"], whole: true, tabs: false), [["resume"]])
    }
}
