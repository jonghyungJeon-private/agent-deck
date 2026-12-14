import XCTest
@testable import BrowserCore

final class PageNavigationTests: XCTestCase {
    private let google = AddressInput.searchPrefix

    /// 스킴이 있으면 그대로(대소문자도)
    func testKeepsExplicitSchemes() {
        XCTAssertEqual(AddressInput.destination("https://example.com/a?b=1#c"), "https://example.com/a?b=1#c")
        XCTAssertEqual(AddressInput.destination("http://localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(AddressInput.destination("HTTPS://Example.com"), "HTTPS://Example.com")
        XCTAssertEqual(AddressInput.destination("about:blank"), "about:blank")
        XCTAssertEqual(AddressInput.destination("chrome://version"), "chrome://version")
        XCTAssertEqual(AddressInput.destination("file:///tmp/a.html"), "file:///tmp/a.html")
        XCTAssertEqual(AddressInput.destination("view-source:https://example.com"), "view-source:https://example.com")
    }

    /// 앞뒤 공백은 지우고, 빈 글은 이동하지 않는다
    func testTrimsAndIgnoresEmpty() {
        XCTAssertNil(AddressInput.destination(""))
        XCTAssertNil(AddressInput.destination("   \n"))
        XCTAssertEqual(AddressInput.destination("  example.com  "), "https://example.com")
    }

    /// 도메인처럼 생긴 스킴 없는 글은 https://(경로·포트·질의·하위 도메인·하이픈·국제 도메인)
    func testAddsHttpsToDomains() {
        XCTAssertEqual(AddressInput.destination("example.com"), "https://example.com")
        XCTAssertEqual(AddressInput.destination("www.example.co.kr/path?q=1#x"), "https://www.example.co.kr/path?q=1#x")
        XCTAssertEqual(AddressInput.destination("my-site.dev:8443/x"), "https://my-site.dev:8443/x")
        XCTAssertEqual(AddressInput.destination("github.com/anthropics"), "https://github.com/anthropics")
        XCTAssertEqual(AddressInput.destination("네이버.com"), "https://네이버.com")
        XCTAssertEqual(AddressInput.destination("example.xn--3e0b707e"), "https://example.xn--3e0b707e")
    }

    /// 내 컴퓨터(localhost·IP)는 http://
    func testLocalHostsUseHttp() {
        XCTAssertEqual(AddressInput.destination("localhost"), "http://localhost")
        XCTAssertEqual(AddressInput.destination("localhost:3000/login"), "http://localhost:3000/login")
        XCTAssertEqual(AddressInput.destination("app.localhost:5173"), "http://app.localhost:5173")
        XCTAssertEqual(AddressInput.destination("127.0.0.1:8080"), "http://127.0.0.1:8080")
        XCTAssertEqual(AddressInput.destination("192.168.0.10"), "http://192.168.0.10")
        XCTAssertEqual(AddressInput.destination("[::1]:8080/x"), "http://[::1]:8080/x")
    }

    /// 공백이 있거나 도메인 같지 않으면 검색(검색어는 인코딩, 공백은 +)
    func testSearchesOtherwise() {
        XCTAssertEqual(AddressInput.destination("swift concurrency"), google + "swift+concurrency")
        XCTAssertEqual(AddressInput.destination("example.com is down"), google + "example.com+is+down")
        XCTAssertEqual(AddressInput.destination("hello"), google + "hello")
        XCTAssertEqual(AddressInput.destination("한글 검색"), google + "%ED%95%9C%EA%B8%80+%EA%B2%80%EC%83%89")
        XCTAssertEqual(AddressInput.destination("c++&a=b?#"), google + "c%2B%2B%26a%3Db%3F%23")
        XCTAssertEqual(AddressInput.destination("1.5"), google + "1.5")               // 최상위 도메인이 숫자
        XCTAssertEqual(AddressInput.destination("v1.2.3"), google + "v1.2.3")
        XCTAssertEqual(AddressInput.destination("999.1.1.1"), google + "999.1.1.1")   // IP 같지만 범위 밖
        XCTAssertEqual(AddressInput.destination("example.com:99999"), google + "example.com%3A99999") // 포트 범위 밖
        XCTAssertEqual(AddressInput.destination("me@example.com"), google + "me%40example.com")
        XCTAssertEqual(AddressInput.destination("-bad-.com"), google + "-bad-.com")
        XCTAssertEqual(AddressInput.destination("example."), google + "example.")
        XCTAssertEqual(AddressInput.destination("javascript:alert(1)"), google + "javascript%3Aalert%281%29")
    }

    /// Page.getNavigationHistory 의 답: 지금 자리에서 뒤로·앞으로 갈 기록
    func testNavigationHistory() throws {
        let result: [String: Any] = [
            "currentIndex": 1,
            "entries": [
                ["id": 3, "url": "https://a", "title": "A"],
                ["id": 7, "url": "https://b", "title": "B"],
                ["id": 9, "url": "https://c"],
            ],
        ]
        let history = try XCTUnwrap(NavigationHistory(cdp: result))
        XCTAssertTrue(history.canGoBack)
        XCTAssertTrue(history.canGoForward)
        XCTAssertEqual(history.entry(offset: -1), .init(id: 3, url: "https://a", title: "A"))
        XCTAssertEqual(history.entry(offset: 1)?.id, 9)
        XCTAssertNil(history.entry(offset: 2))

        let first = NavigationHistory(currentIndex: 0, entries: [.init(id: 1, url: "about:blank")])
        XCTAssertFalse(first.canGoBack)
        XCTAssertFalse(first.canGoForward)
        // 지금 자리가 목록 밖이면(이상한 답) 어디로도 가지 않는다
        XCTAssertNil(NavigationHistory(currentIndex: 5, entries: [.init(id: 1, url: "x"), .init(id: 2, url: "y")]).entry(offset: -1))
        // 모양이 다르면 nil
        XCTAssertNil(NavigationHistory(cdp: ["entries": []]))
        XCTAssertNil(NavigationHistory(cdp: ["currentIndex": 0, "entries": [["url": "x"]]]))
    }
}
