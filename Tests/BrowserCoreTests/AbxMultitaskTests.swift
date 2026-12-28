import XCTest
@testable import BrowserCore

/// 여러 작업·추가 브라우저의 abx 파일 읽기
final class AbxMultitaskTests: XCTestCase {
    private var dir: URL!
    private var session: AbxSession!
    private let reader = AbxStateReader()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("abxm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        session = AbxSession(name: "ad-0123456789ab", socketDir: dir.path, stateDir: dir.path,
                             profileDir: dir.appendingPathComponent("p/ad-0123456789ab").path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ suffix: String, _ text: String, of name: String? = nil) throws {
        try text.write(to: dir.appendingPathComponent("\(name ?? session.name).\(suffix)"), atomically: true, encoding: .utf8)
    }

    private func tab(_ target: String, space: Int? = nil, users: Bool = false, url: String = "https://a", current: Bool? = nil,
                     usedAt: Double? = nil, active: Bool = false) -> AbxStatus.Tab {
        AbxStatus.Tab(id: target, targetId: target, url: url, title: target, active: active, openedBy: users ? "user" : "agent",
                      space: space.map { .init(id: $0, name: "공간\($0)") }, current: current, usedAt: usedAt)
    }

    private func status(_ tabs: [AbxStatus.Tab], control: AbxStatus.Control = .agent) -> AbxStatus {
        AbxStatus(session: "s", running: true, headless: true, cdpUrl: nil, control: control, handoff: nil, tabs: tabs)
    }

    func testTabsAndTasks() throws {
        try write("tabs.json", """
            [{"id":"t1","targetId":"A","url":"about:blank","title":"","active":false,"openedBy":"agent"},
             {"id":"t2","targetId":"B","url":"https://b","title":"B","active":true,"openedBy":"agent","space":{"id":2,"name":"uat"},"usedAt":1000},
             {"id":"t3","targetId":"C","url":"https://c","title":"C","active":false,"openedBy":"agent","space":{"id":2,"name":"uat"},"current":true,"usedAt":500},
             {"id":"t4","targetId":"D","url":"https://d","title":"D","active":false,"openedBy":"agent","space":{"id":10,"name":"uat"}},
             {"id":"t5","targetId":"U","url":"https://u","title":"U","active":false,"openedBy":"user"}]
            """)
        var s = reader.status(session)
        XCTAssertEqual(s.tabs[2].current, true)
        XCTAssertEqual(s.tabs[1].usedAt, 1000)
        XCTAssertNil(s.tabs[4].taskKey)
        s.running = true
        s.control = .agent
        let tasks = s.tasks(at: 20_000)
        XCTAssertEqual(tasks.map(\.key), ["s2", "s10"]) // 빈 자리표시뿐인 main 과 사람의 탭은 작업이 아니다
        XCTAssertEqual(tasks[0].currentTab?.targetId, "C")
        XCTAssertEqual(tasks[0].usedAt, 1000)
        XCTAssertEqual(tasks.map(\.working), [true, false])
        XCTAssertFalse(s.tasks(at: 31_000)[0].working) // 30초가 지났다
        s.control = .idle
        XCTAssertFalse(s.tasks(at: 20_000)[0].working) // 잠금 홀더가 없다
    }

    func testOldFormatFilesStillRead() throws {
        try write("tabs.json", #"[{"id":"t1","targetId":"T","url":"https://a","title":"A","active":true}]"#)
        try write("done.json", #"{"at":5,"space":"s3","remainingAgentTabs":0}"#)
        try write("cursor.json", #"{"seq":1,"t":2,"targetId":"T","x":1,"y":2,"kind":"click"}"#)
        var s = reader.status(session)
        XCTAssertEqual(s.handoffs, [])
        XCTAssertEqual(s.browsers, [])
        s.running = true
        s.control = .agent
        let tasks = s.tasks(at: 1_000_000)
        XCTAssertEqual(tasks.map(\.key), ["main"])
        XCTAssertEqual(tasks[0].name, "메인")
        XCTAssertTrue(tasks[0].working) // usedAt 이 없는 예전 abx: 활성 탭의 작업
        XCTAssertEqual(reader.dones(session).keys.sorted(), ["s3"])
        XCTAssertEqual(reader.done(session)?.at, 5)
        XCTAssertEqual(AgentCursor.read(session, targetId: "T")?.seq, 1)
        XCTAssertNil(AgentCursor.read(session, targetId: "X"))
        // 예전 --json 결과(새 필드 없음)도 읽는다
        let old = try AbxStatus.decode(Data(#"{"session":"s","running":true,"control":"idle","tabs":[]}"#.utf8))
        XCTAssertNil(old.handoffs)
        XCTAssertNil(old.browsers)
    }

    func testDoneAndCursorPerTaskAndTab() throws {
        try write("done.main.json", #"{"at":10}"#)
        try write("done.s2.json", #"{"at":30,"space":"s2","requested":["T"]}"#)
        try write("done.s3.json", "broken")
        try write("done.evil.json", #"{"at":99}"#)
        try write("done.s4.json", #"{"at":50}"#, of: "x2-deec1f2d9f") // 추가 브라우저의 것
        XCTAssertEqual(reader.dones(session).keys.sorted(), ["main", "s2"])
        XCTAssertEqual(reader.done(session)?.requested, ["T"])
        try write("cursor.T.json", #"{"seq":7,"t":2,"targetId":"T","x":1,"y":2,"kind":"click"}"#)
        try write("cursor.V.json", #"{"seq":8,"t":2,"targetId":"V","x":1,"y":2,"kind":"click"}"#)
        XCTAssertEqual(AgentCursor.read(session, targetId: "T")?.seq, 7)
        XCTAssertEqual(AgentCursor.read(session, targetId: "V")?.seq, 8)
        XCTAssertNil(AgentCursor.read(session, targetId: "../T"))
    }

    func testHandoffsAndControlPerTab() throws {
        try write("handoff.A.json", #"{"v":1,"targetId":"A","tab":"t1","space":"s1","message":"로그인","by":"agent","state":"requested","pid":\#(getpid()),"at":1}"#)
        try write("handoff.B.json", #"{"v":1,"targetId":"B","space":null,"message":"","by":"user","state":"requested","pid":999999,"at":2}"#)
        try write("handoff.C.json", #"{"v":1,"targetId":"other","by":"user","state":"held"}"#)
        try write("handoff.D.json", "{")
        var s = reader.status(session)
        XCTAssertNil(s.handoff)
        XCTAssertEqual(s.control, .idle) // 탭 단위 넘김은 전체 제어를 바꾸지 않는다
        XCTAssertEqual(s.handoffs?.map(\.targetId), ["A", "B"])
        XCTAssertEqual(s.handoffs?[0].space, "s1")
        XCTAssertEqual(s.control(of: "A"), .switching) // 요청한 pid 가 살아 있다
        XCTAssertEqual(s.control(of: "B"), .user) // 죽은 요청
        XCTAssertEqual(s.control(of: "Z"), .idle)
        s.control = .agent
        XCTAssertEqual(s.control(of: "Z"), .agent)
        // 죽은 pid 라도 writer 가 바쁘면 넘기는 중
        try write("writer", #"{"pid":\#(getpid()),"token":"x"}"#)
        XCTAssertEqual(reader.status(session).control(of: "B"), .switching)
        // 브라우저 전체(글자 파일)는 모든 탭에
        try write("handoff", "전부")
        XCTAssertEqual(reader.status(session).control(of: "Z"), .switching)
    }

    func testStatusJSONWithNewFields() throws {
        let s = try AbxStatus.decode(Data("""
            {"session":"s","running":true,"control":"agent","tabs":[{"id":"t1","targetId":"T","url":"u","title":"","active":true,"current":true,"usedAt":5}],
             "handoffs":[{"v":1,"targetId":"T","tab":"t1","space":"main","message":"m","by":"user","state":"held","pid":1,"at":2}],
             "browsers":[{"id":"b2","name":"관리자","session":"x2-0123456789","profileDir":"/p-b2","createdAt":1,"logins":"none"}]}
            """.utf8))
        XCTAssertEqual(s.tabs[0].usedAt, 5)
        XCTAssertEqual(s.handoffs?.first?.by, .user)
        XCTAssertEqual(s.control(of: "T"), .user)
        XCTAssertEqual(s.browsers?.first?.name, "관리자")
    }

    func testExtraBrowsersIgnoreBrokenEntriesAndStrangePaths() throws {
        XCTAssertEqual(reader.browsers(session), [])
        try write("browsers.json", "{not json")
        XCTAssertEqual(reader.browsers(session), [])
        // "x<n>-" + SHA-256(기본 세션 이름) 앞 10자
        func entry(_ id: String, session name: String? = nil, profile: String? = nil) -> String {
            #"{"id":"\#(id)","name":"n-\#(id)","session":"\#(name ?? "x\(id.dropFirst())-deec1f2d9f")","profileDir":"\#(profile ?? session.profileDir + "-" + id)","createdAt":1,"logins":"copied"}"#
        }
        let list = [entry("b2"), entry("b3", profile: session.profileDir), entry("b4", profile: "/Users/x/Library"),
                    entry("b5", session: "x5-0123456789"), entry("b9", session: "x2-deec1f2d9f"),
                    entry("b10", session: session.name + "-b10"), entry("../b6"), entry("b7", profile: session.profileDir + "-b7/.."),
                    "3", #"{"name":"no id"}"#, entry("b8"), entry("b8")]
        try write("browsers.json", #"{"v":1,"next":11,"browsers":[\#(list.joined(separator: ","))]}"#)
        let found = reader.browsers(session)
        XCTAssertEqual(found.map(\.id), ["b2", "b8"])
        XCTAssertEqual(found[0].name, "n-b2")
        XCTAssertEqual(found[0].logins, "copied")
        XCTAssertEqual(found[0].session, AbxSession(name: "x2-deec1f2d9f", socketDir: session.socketDir,
                                                    stateDir: session.stateDir, profileDir: session.profileDir + "-b2",
                                                    extra: .init(id: "b2", baseName: session.name, baseProfileDir: session.profileDir)))
    }

    /// 추가 브라우저에 명령할 때: 환경은 기본 브라우저의 것 그대로 두고 ABX_USE_BROWSER 만 더한다(추가 브라우저의 세션 이름을 주면 abx 가 거절한다).
    /// 파일 읽기만 추가 브라우저의 세션 이름으로 한다
    func testExtraBrowserCommandsRunInTheDefaultBrowsersEnvironment() throws {
        try write("browsers.json", #"{"v":1,"next":3,"browsers":[{"id":"b2","name":"n","session":"x2-deec1f2d9f","profileDir":"\#(session.profileDir)-b2"}]}"#)
        let extra = try XCTUnwrap(reader.browsers(session).first).session
        XCTAssertEqual(extra.name, "x2-deec1f2d9f")
        XCTAssertEqual(extra.environment, session.environment.merging(["ABX_USE_BROWSER": "b2"]) { $1 })
        XCTAssertNil(session.environment["ABX_USE_BROWSER"])
        // 앱이 물려받은 값이 기본 브라우저의 명령을 다른 브라우저로 보내지 않는다
        let inherited = ["PATH": "/bin", "ABX_USE_BROWSER": "b9", "ABX_SESSION": "other"]
        XCTAssertEqual(AbxRunner.environment(inherited: inherited, session: session, extra: [:]),
                       session.environment.merging(["PATH": "/bin"]) { $1 })
        XCTAssertEqual(AbxRunner.environment(inherited: inherited, session: extra, extra: ["ABX_X": "1"]),
                       extra.environment.merging(["PATH": "/bin", "ABX_X": "1"]) { $1 })
        XCTAssertEqual(AbxRunner.environment(inherited: inherited, session: nil, extra: [:]), inherited)
    }

    func testExtraBrowserSessionName() {
        XCTAssertEqual(AbxBrowserEntry.sessionName(base: "ad-0123456789ab", id: "b2"), "x2-deec1f2d9f")
        XCTAssertEqual(AbxBrowserEntry.sessionName(base: "ad-0123456789ab", id: "b13"), "x13-deec1f2d9f")
        XCTAssertNotEqual(AbxBrowserEntry.sessionName(base: "ad-0123456789ac", id: "b2"), "x2-deec1f2d9f")
        for id in ["", "b", "b0", "b02", "x2", "b2/..", "main"] {
            XCTAssertNil(AbxBrowserEntry.sessionName(base: "ad-0123456789ab", id: id), id)
        }
    }

    func testWatchContent() {
        XCTAssertEqual(String(data: AbxWatch(targetId: "T", pinned: true).data(), encoding: .utf8), #"{"pinned":true,"targetId":"T"}"#)
        XCTAssertEqual(String(data: AbxWatch(targetId: "", pinned: false, space: "s1", shown: ["A", "B"]).data(), encoding: .utf8),
                       #"{"pinned":false,"shown":["A","B"],"space":"s1","targetId":""}"#)
        XCTAssertEqual(AbxWatch.file(session).lastPathComponent, "ad-0123456789ab.watch.json")
    }
}
