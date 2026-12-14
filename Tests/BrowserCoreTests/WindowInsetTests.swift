import XCTest
@testable import BrowserCore

/// 창 테두리(창 − 페이지): 기기를 흉내 내는 탭에서 잰 값은 버린다 — 더해 맞출 때마다 창이 줄어 Chrome 최소 창(500×143)이 됐다
final class WindowInsetTests: XCTestCase {
    func testPlausibleInsetIsUsed() {
        let inset = ScreencastStream.plausibleInset([0, 87])
        XCTAssertEqual(inset?.width, 0)
        XCTAssertEqual(inset?.height, 87)
    }

    func testEmulatedPageGivesNoInset() {
        // 1440×900 을 흉내 내는 탭, 창 1000×787: 차이가 음수
        XCTAssertNil(ScreencastStream.plausibleInset([-440, -113]))
        // 폰(412 폭)을 흉내 내는 탭, 창 1440: 차이가 터무니없이 크다
        XCTAssertNil(ScreencastStream.plausibleInset([1028, 72]))
        XCTAssertNil(ScreencastStream.plausibleInset(nil))
        XCTAssertNil(ScreencastStream.plausibleInset([87]))
    }

    func testTooSmallToShow() {
        XCTAssertTrue(ScreencastStream.tooSmallToShow(width: 500, height: 143))
        XCTAssertTrue(ScreencastStream.tooSmallToShow(width: 500, height: 900))
        XCTAssertTrue(ScreencastStream.tooSmallToShow(width: 1440, height: 187))
        XCTAssertFalse(ScreencastStream.tooSmallToShow(width: 1280, height: 887))
        XCTAssertFalse(ScreencastStream.tooSmallToShow(width: 800, height: 400))
    }
}
