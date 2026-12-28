import XCTest
@testable import BrowserCore

final class BrowserScreenRulesTests: XCTestCase {
    /// 저절로 여는 별도 창: 다른 앱을 쓰는 중이면 "항상 위"여도 맨 뒤에 놓는다
    func testQuietWindowNeverCoversAnotherApp() {
        for level in BrowserDisplay.Level.allCases {
            XCTAssertEqual(BrowserQuietOpen.place(level: level, appActive: false), .init(floating: false, behind: true))
        }
        XCTAssertEqual(BrowserQuietOpen.place(level: .normal, appActive: true), .init(floating: false, behind: false))
        XCTAssertEqual(BrowserQuietOpen.place(level: .always, appActive: true), .init(floating: true, behind: false))
    }

    func testHeaderTextIsHiddenRatherThanCutToPieces() {
        func shown(_ available: Double, title: Double?, address: Double?, scale: Double = 1) -> String {
            let fit = BrowserHeaderFit.fit(available: available, title: title, address: address, spacing: 8, scale: scale)
            return (fit.title ? "T" : "-") + (fit.address ? "A" : "-")
        }
        XCTAssertEqual(shown(500, title: 60, address: 200), "TA")
        XCTAssertEqual(shown(112, title: 60, address: 200), "TA") // 주소가 먼저 줄어든다
        XCTAssertEqual(shown(111, title: 60, address: 200), "T-")
        XCTAssertEqual(shown(44, title: 60, address: 200), "T-")
        XCTAssertEqual(shown(43, title: 60, address: 200), "--")
        XCTAssertEqual(shown(-20, title: 60, address: 200), "--")
        XCTAssertEqual(shown(20, title: 20, address: nil), "T-") // 짧은 제목은 다 들어가면 보인다
        XCTAssertEqual(shown(12, title: 20, address: nil), "--")
        XCTAssertEqual(shown(60, title: nil, address: 200), "-A")
        XCTAssertEqual(shown(60, title: 80, address: nil, scale: 1.5), "--")
    }
}
