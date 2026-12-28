import AppKit
import BrowserCore
import ImageIO
import TermWire

/// 브라우저 화면: 에이전트 화면(owner)의 브라우저(abx 세션)를 CDP screencast 로 받아 그린다.
/// 사람은 머리 줄의 "제어 가져오기"(abx handoff)로 제어를 받은 동안에만 클릭·키보드로 조작한다
/// (AI 가 쥐고 있을 때 보낸 입력은 버리고, Chrome 의 입력 잠금도 막는다). "AI에게 돌려주기" = abx resume.
/// 브라우저는 에이전트가 `abx` 를 처음 쓸 때 창 없이 뜬다.
final class BrowserPaneView: NSView {
    let owner: String
    /// 머리 줄 가운데: 페이지 제목(textPrimary)과 주소창(textSecondary — 누르면 편집) — 줄이 모자라면 주소가 먼저 줄어든다
    private let titleLabel = NSTextField(labelWithString: "")
    private let address = BrowserAddressField()
    private let header = NSStackView()
    /// 머리 줄 앞(상태 알약 뒤): 뒤로·앞으로·새로고침. 브라우저가 떠 있을 때만 보인다
    private let navBar = NSStackView()
    private let backButton = FloatIconButton(symbol: "chevron.left", tip: "뒤로")
    private let forwardButton = FloatIconButton(symbol: "chevron.right", tip: "앞으로")
    private let reloadButton = FloatIconButton(symbol: "arrow.clockwise", tip: "새로고침 (⌘R)")
    /// 머리 줄 맨 앞의 상태 알약(화면 제목 줄의 브라우저 칩과 같은 모양·색): AI 제어 중·내가 조작 중·쉬는 중…
    private let statePill = BrowserChipView()
    /// 이동 단추 줄·머리 줄의 앞 자리(알약이 있으면 그 뒤, 이동 단추가 있으면 그 뒤 — placeHeader)
    private var headerLeading: [NSLayoutConstraint] = []
    private let controlButton = PillButton(title: "", target: nil, action: nil)
    /// 별도 창 머리 줄의 "⋯" 메뉴 버튼: 세션 창 안으로 보기와 다른 창 위에 띄우기(일반 창·AgentDeck 쓸 때만 위·항상 위) — 메뉴는 BrowserWindows 가 만든다.
    /// 세션 창 안 작은 창에서는 같은 일을 작은 창 제목 줄 버튼(별도 창으로 떼기·크게·✕)이 하므로 숨긴다.
    private let displayButton = FloatIconButton(symbol: "ellipsis.circle", tip: "보기 설정 — 세션 창 안으로 보기, 다른 창 위에 띄우기")
    var displayMenu: (() -> NSMenu)? {
        didSet { updateDisplayButton() }
    }
    /// 세션 창 안(도크)에 놓였는지 — "칸에 맞춤"이면 페이지를 고정 크기로(도크 폭이 바뀔 때마다 페이지가 흔들리지 않게)
    var docked = false {
        didSet {
            guard docked != oldValue else { return }
            feed?.setDocked(docked)
            updateDisplayButton()
        }
    }

    /// 글꼴 크기 배율이 바뀜: "⋯" 버튼 크기·그림
    func scaleChanged() {
        displayButton.scaleChanged(); deviceButton.scaleChanged(); updateDeviceButton()
        [backButton, forwardButton, reloadButton].forEach { $0.scaleChanged() }
        overview.scaleChanged()
        allButton.invalidateIntrinsicContentSize()
        allButton.needsDisplay = true
    }

    /// 사람이 이 칸 안을 눌렀거나 제어를 가져왔다(작은 창 자동 닫기를 막는다 — 보기만 한 것은 아님)
    var onUserInteraction: (() -> Void)?

    /// 보일 것을 사람이 고른다: 작업(그 작업을 따라간다)·탭(그 탭에 고정)·모두 보기. 스트림이 아직 없으면 시작할 때.
    func choose(_ choice: BrowserOverview.Choice) {
        guard let feed else { pick.choose(choice); return }
        screen.hideCursor()
        feed.choose(choice)
    }
    /// 무엇을 고른 상태인지(규칙은 BrowserPick). 스트림이 있으면 그쪽이 정하고 여기는 받아 둔 것이다
    private var pick = BrowserPick()

    /// 사람이 칩을 눌러 고정한 탭을 보는 중(에이전트가 남긴 결과를 보이려고 앱이 고정한 것은 아님)
    var pinnedByUser: Bool { pick.pinnedByUser }

    /// 에이전트가 남긴 결과 탭을 보인다 — 사람이 고른 것이나 쥔 탭이 있으면 그대로 둔다(🌐 알약과 "모두 보기" 단추가 알린다)
    func showResult(_ tab: BrowserOverview.TabRef) {
        if let feed { feed.offer(tab) } else { pick.offer(tab) }
    }

    /// 새 작업이 시작됐다: 앱이 결과에 고정해 둔 것만 풀어 새 작업을 따라간다(사람이 쥔 화면은 바꾸지 않는다)
    func runStarted() {
        if let feed { feed.runStarted() } else { pick.runStarted(holding: false) }
    }

    /// 사람이 칸 안을 눌렀다
    fileprivate func touched() {
        if let feed { feed.touch() } else { pick.touch() }
        onUserInteraction?()
    }

    /// 답하지 않은 대화상자가 있는 탭(브라우저 id → targetId)과 그것이 바뀌었을 때
    private(set) var dialogs: [String?: Set<String>] = [:]
    var onDialogs: (() -> Void)?
    /// 꺼진 브라우저가 작업이 끝나서 끈 것인가
    var endedOff: (() -> Bool)?

    /// 넘김 알림을 거를 때: 그 작업이 모두 보기의 칸이거나 그 탭을 크게 보는 중
    func shows(_ request: BrowserRequest) -> Bool {
        if isGrid { return true }
        return request.targetId == nil || request.targetId == shownTarget
    }

    // MARK: - 모두 보기

    /// 모두 보기(격자) — 화면 자리에 대신 놓인다
    private let overview = BrowserOverviewView()
    /// 크게 보는 동안 다른 작업이 있으면 탭 칩 줄 맨 앞에: 작업 수와 가장 급한 상태
    private let allButton = AllTasksButton()
    /// "모두 보기" 단추와 칩 줄 사이의 경계: 옆으로 밀린 칩은 이 선에서 잘린다(단추 끝에 걸치지 않는다)
    private let allDivider = NSView()
    private var tabsAfterAll: NSLayoutConstraint!
    private var tabsAtEdge: NSLayoutConstraint!
    /// 지금 배치(BrowserOverview 의 규칙이 정한 것)
    private var arrangement: BrowserOverview.Layout?
    private var isGrid: Bool { arrangement?.mode == .grid }
    /// 탭마다 마지막 그림: 칸이 멈추거나 탭이 닫혀도, 크게 보기로 옮기는 순간에도 검은 화면을 보이지 않으려고
    private var pictures: [String: (image: CGImage, viewport: CGSize)] = [:]

    private func show(_ layout: BrowserOverview.Layout) {
        let wasGrid = isGrid
        let entering = !wasGrid && layout.mode == .grid
        if wasGrid != (layout.mode == .grid) { crossFadeNextChange() }
        arrangement = layout
        let keep = Set(layout.cards.compactMap(\.targetId) + [shownTarget, layout.focus?.targetId].compactMap { $0 })
        pictures = pictures.filter { keep.contains($0.key) }
        allButton.summary = layout.allButton
        if entering { enterGrid() }
        if isGrid {
            overview.update(layout, device: { [weak self] in self?.devices[$0.targetId ?? ""] }, picture: { [weak self] in
                self?.pictures[$0].map { ($0.image, $0.viewport) }
            })
            if entering, gridTakesFocus { window?.makeFirstResponder(overview.focusTarget) }
            gridTakesFocus = false
        } else if wasGrid {
            leaveGrid()
        }
        updateTabRow()
        updateStatusLine()
    }

    /// 화면(크게 보기)에 있던 키보드를 격자의 첫 칸으로 옮긴다
    private var gridTakesFocus = false

    private func enterGrid() {
        gridTakesFocus = window?.firstResponder === screen
        if address.isEditing { leaveAddress(); gridTakesFocus = true }
        screen.releaseInput()
        screen.hideCursor()
        showTabs([], pinned: false)
        lastStatus = nil
        page = nil
        shown = nil
        blankPage = false
        heldFrame = nil
        lastFrame = nil
        pageDialog = nil
        pageUnresponsive = nil
        setPill(nil)
        setHeader(title: "모두 보기", url: nil)
        setNavigation(false)
        setControl(nil)
        updateDeviceButton()
        placeholder.isHidden = true
        wakeButton.isHidden = true
        screen.isHidden = true
        overview.isHidden = false
    }

    private func leaveGrid() {
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: overview) == true
        screen.show(nil, viewport: viewport) // 격자에 오기 전 그림을 보이지 않는다 — 곧 고른 탭의 마지막 그림이 온다(showTabs)
        overview.isHidden = true
        screen.isHidden = false
        if hadFocus { window?.makeFirstResponder(screen) }
    }

    @objc private func showAll() {
        touched()
        gridTakesFocus = true
        feed?.choose(.all)
    }

    /// 탭 칩 줄: 칩이 둘 이상이거나 고정했거나 "모두 보기" 단추가 있으면
    private func updateTabRow() {
        let all = allButton.summary != nil && !isGrid
        allButton.isHidden = !all
        allDivider.isHidden = !all || !showsChips
        tabsAtEdge.isActive = false
        tabsAfterAll.isActive = false
        (all ? tabsAfterAll : tabsAtEdge)?.isActive = true
        let visible = !isGrid && (all || showsChips)
        tabScroll.isHidden = !visible
        tabBarHeight.constant = visible ? BrowserHeader.controlHeight : 0
    }
    /// 보일 칩이 있다
    private var showsChips: Bool { !tabBar.arrangedSubviews.isEmpty }

    private func updateDisplayButton() {
        displayButton.isHidden = displayMenu == nil || docked
        // 기기 버튼은 "⋯" 가 숨으면 그 자리까지 붙는다
        deviceAfterDisplay.isActive = !displayButton.isHidden
        deviceAtControl.isActive = displayButton.isHidden
    }

    /// 머리 줄의 기기 버튼(데스크톱·iPhone 16 Pro…): 보고 있는 탭을 어떤 기기로 볼지 고른다(abx device --user — 그 탭만)
    private let deviceButton = DeviceButton()
    private var deviceAfterDisplay: NSLayoutConstraint!
    private var deviceAtControl: NSLayoutConstraint!
    /// abx 의 기기 목록(앱에 하나 — 처음 칸이 뜰 때 읽는다). 못 읽으면(기기를 모르는 abx) 버튼을 숨긴다
    private static var catalog: DeviceCatalog?
    private static var catalogRequested = false
    private static var catalogWaiters: [() -> Void] = []
    /// 보고 있는 탭의 기기(abx 가 적은 것)
    private var shownDevice: AbxStatus.Tab.Device?
    /// 기기를 바꾸는 중(abx 의 답을 기다림)
    private var deviceBusy = false
    /// 상태 줄에 잠깐 보일 말(기기를 바꾸지 못함 등)
    private var transientNote: (text: String, until: Date)?
    private static let recentsKey = "browser.recentDevices"
    private static var recents: RecentDevices {
        get { RecentDevices(ids: UserDefaults.standard.stringArray(forKey: recentsKey) ?? []) }
        set { UserDefaults.standard.set(newValue.ids, forKey: recentsKey) }
    }
    private let screen = BrowserScreenView()
    /// 탭 칩 줄: 브라우저의 탭들(AI 작업 공간마다 묶음, 사람 탭은 뒤). 누르면 그 탭을 계속 보여 준다.
    private let tabBar = NSStackView()
    private let tabScroll = NSScrollView()
    private var tabBarHeight: NSLayoutConstraint!
    private var chips: [BrowserTabs.Chip] = []
    private let placeholder = NSTextField(wrappingLabelWithString: "")
    /// 쉬게 한 브라우저를 다시 켠다(안내 아래)
    private let wakeButton = PillButton(title: "다시 켜기", target: nil, action: nil)
    /// 화면 아래 상태 줄(늘 있다 — 나타났다 사라지면 브라우저 크기가 바뀌어 페이지가 다시 그려진다):
    /// 지금 누가 쥐고 있고 사람은 무엇을 할 수 있는지 한 줄로
    private let statusBar = NSView()
    private let statusLine = NSTextField(labelWithString: "")
    /// 크게 보는 탭과 그 작업(닫혔는지·에이전트가 여기서 일하는지까지)
    private var shown: BrowserShown?
    /// 폰·태블릿을 흉내 내는 탭(격자의 칸 테두리)
    private var devices: [String: AbxStatus.Tab.Device] = [:]
    /// 보고 있는 탭(바뀌면 그 전 탭의 AI 커서를 지운다)
    private var shownTarget: String?
    /// 보고 있는 페이지가 빈 탭이면 흰 화면 대신 안내를 보인다
    private var blankPage = false
    /// 빈 탭을 보는 동안 온 마지막 그림 — 다음 페이지의 첫 그림이 빈 탭 판정보다 먼저 오면 그것을 버리지 않고 보여 준다
    private var heldFrame: (image: CGImage, size: CGSize, target: String?)?
    /// 마지막으로 보인 그림 — 빈 주소로 바뀌었는데 내용이 있는 페이지였으면 다시 그리길 기다리지 않고 이걸 보인다
    private var lastFrame: (image: CGImage, size: CGSize, target: String?)?
    private var feed: BrowserFeed?
    /// 화면 위 카드: 보는 탭의 대화상자(alert·confirm·prompt — headless 라 Chrome 이 그리지 않는다)나 응답 없는 탭
    private let notice = PageNoticeView()
    private var pageDialog: PageDialog?
    /// 응답 없는 탭(카드에 보이는 그 탭)
    private var pageUnresponsive: String?
    /// 답을 보낸 대화상자(닫힘 알림이 올 때까지 단추를 끈다)
    private var answeredDialog: Int?
    /// 마지막 상태의 제어권(입력을 보낼지 정한다)
    private(set) var control: AbxStatus.Control?
    /// 제어 가져오기·돌려주기를 abx 에 보내 답을 기다리는 중
    private var requesting = false
    /// 마지막 프레임의 페이지 크기(CSS 픽셀) — 칸의 점을 페이지 좌표로 바꿀 때
    private(set) var viewport: CGSize = .zero
    /// 칸에 보이는 탭의 주소·제목(사람이 검색·이동하면 abx 의 기록보다 이것이 새것)
    private var page: (url: String, title: String)?
    private var lastStatus: AbxStatus?

    init(owner: String, frame: NSRect) {
        self.owner = owner
        super.init(frame: frame)
        wantsLayer = true
        refreshLayerColors()

        titleLabel.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row), weight: .medium)
        titleLabel.textColor = TermAppearance.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        // 줄이 모자라면 주소(250) → 제목 → 기기 단추(750) → 상태 알약 → 제어 단추 순으로 줄어든다. 우선순위가 같으면 알약이 눌려
        // 글자가 이동 단추·제목 위에 겹쳐 그려진다
        titleLabel.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        statePill.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        controlButton.setContentCompressionResistancePriority(.defaultHigh + 2, for: .horizontal)
        address.onSubmit = { [weak self] text in self?.submitAddress(text) }
        address.onCancel = { [weak self] in self?.leaveAddress() }
        address.onEditing = { [weak self] editing in
            guard let self else { return }
            if editing { self.touched() }
            // 편집하는 동안은 제목을 접어 주소창을 넓힌다
            self.editingAddress = editing
            self.fitHeader()
        }
        header.orientation = .horizontal
        header.spacing = Space.sm
        header.alignment = .firstBaseline
        header.setViews([titleLabel, address], in: .leading)
        navBar.orientation = .horizontal
        navBar.spacing = 2
        navBar.setViews([backButton, forwardButton, reloadButton], in: .leading)
        backButton.target = self
        backButton.action = #selector(goBack)
        forwardButton.target = self
        forwardButton.action = #selector(goForward)
        reloadButton.target = self
        reloadButton.action = #selector(reloadPage)
        navBar.isHidden = true
        header.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusBar.wantsLayer = true
        statusLine.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
        statusLine.lineBreakMode = .byTruncatingTail
        statusLine.textColor = TermAppearance.textSecondary
        statusLine.translatesAutoresizingMaskIntoConstraints = false
        statusLine.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusBar.addSubview(statusLine)
        statePill.isHidden = true
        // 이 창에서 가장 중요한 버튼: 색을 채운 알약(가져오기 = 주 버튼 색, 돌려주기 = AI 색 — setControl)
        controlButton.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row), weight: .semibold)
        controlButton.target = self
        controlButton.action = #selector(toggleControl)
        controlButton.isHidden = true
        displayButton.target = self
        displayButton.action = #selector(showDisplayMenu)
        displayButton.isHidden = true
        deviceButton.target = self
        deviceButton.action = #selector(showDeviceMenu)
        deviceButton.isHidden = true
        screen.pane = self
        placeholder.alignment = .center
        placeholder.textColor = TermAppearance.textSecondary
        wakeButton.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row), weight: .semibold)
        wakeButton.target = self
        wakeButton.action = #selector(wake)
        wakeButton.isHidden = true
        tabBar.orientation = .horizontal
        tabBar.spacing = Space.xs
        tabBar.edgeInsets = NSEdgeInsets(top: 0, left: Space.sm, bottom: 0, right: Space.sm)
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabScroll.documentView = tabBar
        tabScroll.drawsBackground = false
        tabScroll.hasHorizontalScroller = false
        tabScroll.hasVerticalScroller = false
        tabScroll.horizontalScrollElasticity = .allowed
        tabScroll.verticalScrollElasticity = .none
        tabScroll.isHidden = true
        notice.isHidden = true
        notice.onAnswer = { [weak self] accept, text in self?.answerNotice(accept: accept, text: text) }
        overview.isHidden = true
        overview.onPick = { [weak self] task in self?.touched(); self?.choose(.task(task)) }
        overview.onVisible = { [weak self] width, tasks in self?.feed?.setGrid(width: Double(width), onScreen: tasks) }
        allButton.target = self
        allButton.action = #selector(showAll)
        allButton.isHidden = true
        allDivider.wantsLayer = true
        allDivider.isHidden = true
        for view in [statePill, navBar, header, deviceButton, displayButton, controlButton, allButton, allDivider, tabScroll, screen, overview, statusBar, placeholder, wakeButton, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        tabBarHeight = tabScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            statePill.centerYAnchor.constraint(equalTo: controlButton.centerYAnchor),
            statePill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.sm),
            header.centerYAnchor.constraint(equalTo: controlButton.centerYAnchor),
            navBar.centerYAnchor.constraint(equalTo: controlButton.centerYAnchor),
            header.trailingAnchor.constraint(lessThanOrEqualTo: deviceButton.leadingAnchor, constant: -Space.sm),
            deviceButton.centerYAnchor.constraint(equalTo: controlButton.centerYAnchor),
            displayButton.centerYAnchor.constraint(equalTo: controlButton.centerYAnchor),
            displayButton.trailingAnchor.constraint(equalTo: controlButton.leadingAnchor, constant: -Space.sm),
            controlButton.topAnchor.constraint(equalTo: topAnchor, constant: TermAppearance.scaled(Space.xs)),
            controlButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Space.sm),
            tabScroll.topAnchor.constraint(equalTo: controlButton.bottomAnchor, constant: TermAppearance.scaled(Space.xs)),
            allButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.sm),
            allButton.centerYAnchor.constraint(equalTo: tabScroll.centerYAnchor),
            allButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Space.sm),
            allDivider.leadingAnchor.constraint(equalTo: allButton.trailingAnchor, constant: Space.sm),
            allDivider.widthAnchor.constraint(equalToConstant: 1),
            allDivider.topAnchor.constraint(equalTo: allButton.topAnchor),
            allDivider.bottomAnchor.constraint(equalTo: allButton.bottomAnchor),
            overview.topAnchor.constraint(equalTo: tabScroll.bottomAnchor),
            overview.leadingAnchor.constraint(equalTo: leadingAnchor),
            overview.trailingAnchor.constraint(equalTo: trailingAnchor),
            overview.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            tabScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabBarHeight,
            tabBar.topAnchor.constraint(equalTo: tabScroll.contentView.topAnchor),
            tabBar.bottomAnchor.constraint(equalTo: tabScroll.contentView.bottomAnchor),
            tabBar.leadingAnchor.constraint(equalTo: tabScroll.contentView.leadingAnchor),
            screen.topAnchor.constraint(equalTo: tabScroll.bottomAnchor),
            screen.leadingAnchor.constraint(equalTo: leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: trailingAnchor),
            screen.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: TermAppearance.scaled(24)),
            statusLine.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: Space.sm),
            statusLine.trailingAnchor.constraint(lessThanOrEqualTo: statusBar.trailingAnchor, constant: -Space.sm),
            statusLine.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            placeholder.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -40),
            wakeButton.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            wakeButton.topAnchor.constraint(equalTo: placeholder.bottomAnchor, constant: Space.md),
            notice.topAnchor.constraint(equalTo: screen.topAnchor, constant: Space.md),
            notice.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -2 * Space.md),
            notice.widthAnchor.constraint(lessThanOrEqualToConstant: TermAppearance.scaled(460)),
        ])
        tabsAtEdge = tabScroll.leadingAnchor.constraint(equalTo: leadingAnchor)
        tabsAfterAll = tabScroll.leadingAnchor.constraint(equalTo: allDivider.trailingAnchor)
        tabsAtEdge.isActive = true
        deviceAfterDisplay = deviceButton.trailingAnchor.constraint(equalTo: displayButton.leadingAnchor, constant: -Space.xs)
        deviceAtControl = deviceButton.trailingAnchor.constraint(equalTo: controlButton.leadingAnchor, constant: -Space.sm)
        updateDisplayButton()
        placeHeader()
        show(.waiting("브라우저를 찾는 중…"))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 레이어 색은 값으로 굳으므로 모양(라이트·다크)이 바뀔 때마다 다시 받는다(칸 바탕·상태 줄)
    private func refreshLayerColors() {
        layer?.backgroundColor = TermAppearance.background.cg(in: self)
        statusBar.layer?.backgroundColor = TermAppearance.chrome.cg(in: self)
        allDivider.layer?.backgroundColor = TermAppearance.border.cg(in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshLayerColors()
    }

    /// 키보드를 받을 뷰(TerminalHostController 가 포커스를 줄 곳)
    var focusTarget: NSView { isGrid ? overview.focusTarget : screen }

    /// 칸이 화면에 놓였다(TerminalHostController.render). 창이 실제로 보일 때만 스트림을 돈다.
    func attach() {
        placed = true
        updateFeed()
    }

    /// 칸이 화면에서 빠졌다(창 닫기·도크 숨김·다른 곳으로 옮김). 브라우저·에이전트는 계속 돌고, 칸은 멈췄다가 다시 놓이면 이어 간다.
    func detach() {
        placed = false
        panelGesture = false // 끄는 중에 빠졌으면 끝 알림이 없을 수 있다
        liveResizing = false
        updateFeed()
    }

    /// 세션이 닫혔다: 칸을 끝낸다(다시 쓰지 않는다)
    func dispose() {
        placed = false
        disposed = true
        stopFeed()
    }

    private var disposed = false

    private var placed = false
    private var framesShown = 0

    /// 시험 명령 `browsers` 가 찍는 상태
    var debugState: String {
        "owner=\(owner.prefix(4)) placed=\(placed) visible=\(windowVisible) streaming=\(feed != nil && placed && windowVisible) docked=\(docked) frames=\(framesShown) "
            + "control=\(control?.rawValue ?? "-") viewport=\(Int(viewport.width))x\(Int(viewport.height))"
            + " " + (feed?.debugSize ?? "")
    }
    private var observers: [NSObjectProtocol] = []

    /// 창이 가려지거나(다른 창·최소화) 앱을 숨기면 멈추고, 다시 보이면 이어 받는다
    private var windowVisible: Bool {
        guard let window else { return false }
        return window.occlusionState.contains(.visible) && !NSApp.isHidden
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let window {
            let center = NotificationCenter.default
            let update: (Notification) -> Void = { [weak self] _ in self?.updateFeed() }
            observers = [
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: update),
                center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main, using: update),
                center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main, using: update),
            ]
        }
        updateFeed()
    }

    private func updateFeed() {
        guard !disposed else { return }
        if placed && windowVisible {
            if let feed { feed.resume() } else { startFeed() }
        } else if let feed {
            screen.releaseInput() // 보이지 않는 칸으로 키·마우스가 남아 가지 않게
            feed.pause()
        }
    }

    private func startFeed() {
        guard feed == nil else { return }
        let feed = BrowserFeed(owner: owner)
        feed.onLayout = { [weak self] layout in self?.show(layout) }
        feed.onState = { [weak self] state in self?.show(state) }
        feed.onPage = { [weak self] url, title in
            self?.page = (url, title)
            if let status = self?.lastStatus { self?.show(.live(status, self?.shown)) }
            self?.refreshHistory() // 주소가 바뀌면 뒤로·앞으로 기록도
        }
        feed.onTabs = { [weak self] chips, pinned in self?.showTabs(chips, pinned: pinned) }
        feed.onPick = { [weak self] pick in self?.pick = pick }
        feed.onDialogs = { [weak self] dialogs in
            self?.dialogs = dialogs
            self?.onDialogs?()
        }
        feed.onCursor = { [weak self] cursor in
            guard let self else { return }
            if self.isGrid { self.overview.showCursor(cursor) } else { self.offerCursor(cursor) }
        }
        feed.onNotice = { [weak self] dialog, unresponsive in
            guard let self, !self.isGrid else { return } // 격자에서는 칸의 글로
            self.pageDialog = dialog
            self.pageUnresponsive = unresponsive
            self.updateNotice()
        }
        feed.onImage = { [weak self] image, viewport, target in
            guard let self else { return }
            self.pictures[target] = (image, viewport)
            self.framesShown += 1
            guard !self.isGrid else { self.overview.show(image, viewport: viewport, target: target); return }
            guard target == self.shownTarget else { return } // 막 떠난 탭의 늦은 그림
            self.viewport = viewport
            guard !self.blankPage else { // 빈 탭: 흰 그림 대신 안내
                self.heldFrame = (image, viewport, target)
                self.checkBlank(target)
                return
            }
            self.frameTarget = target
            self.heldFrame = nil // 더 새 그림
            self.lastFrame = (image, viewport, target)
            self.screen.show(image, viewport: viewport)
            self.placeholder.isHidden = true
            self.retryCursor() // 첫 그림을 기다리던 커서
        }
        self.feed = feed
        feed.setDocked(docked)
        feed.start(pick: pick)
        loadCatalog(feed)
        feed.fit(to: screen.bounds.size)
    }

    /// 브라우저 크기를 칸에 맞춘다(크기가 바뀌면 0.3초 모았다가 한 번).
    /// 끌어서 크기를 바꾸는 동안(작은 창 끌기·창 크기 조절)은 맞추지 않는다 — 그림만 칸에 맞춰 줄이고 늘리고(placeImage),
    /// 끝나면 한 번 맞춘다. 크기가 안 바뀌는 옮기기는 맞추지 않는다.
    private var fitWork: DispatchWorkItem?
    private var panelGesture = false
    private var liveResizing = false
    /// 끄는 동안 크기가 바뀌어 맞추기를 미뤘다
    private var fitDeferred = false
    private var resizeGestureActive: Bool { panelGesture || liveResizing }

    func screenResized() {
        fitWork?.cancel()
        guard !resizeGestureActive else { fitDeferred = true; return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.feed?.fit(to: self.screen.bounds.size)
        }
        fitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 작은 창을 끌기 시작/끝(ToolWindows). 끝나면 크기가 바뀌었을 때만 바로 맞춘다.
    func beginResizeGesture() { panelGesture = true; deferPendingFit() }
    func endResizeGesture() { panelGesture = false; fitAfterGesture() }

    /// 창 크기 조절(live resize) 시작/끝 — 화면 뷰가 알려 준다
    func setLiveResizing(_ on: Bool) {
        liveResizing = on
        if on { deferPendingFit() } else { fitAfterGesture() }
    }

    /// 끌기가 시작될 때 기다리던 맞춤(0.3초 모으기)은 버리지 않고 끝난 뒤로 미룬다 — 크기만 바꾸고 곧바로 옮기면
    /// 옮기기는 크기 변화가 없어 다시 맞출 일이 생기지 않는다
    private func deferPendingFit() {
        if let work = fitWork, !work.isCancelled { fitDeferred = true }
        fitWork?.cancel()
        fitWork = nil
    }

    private func fitAfterGesture() {
        guard !resizeGestureActive, fitDeferred else { return }
        fitDeferred = false
        layoutSubtreeIfNeeded()
        feed?.fit(to: screen.bounds.size)
    }

    private func stopFeed() {
        screen.releaseInput()
        feed?.stop()
        feed = nil
        pageDialog = nil
        pageUnresponsive = nil
        updateNotice()
    }

    /// 화면 위 카드: 대화상자가 먼저, 없으면 응답 없는 탭. 대화상자는 사람이 제어를 가진 동안만 답한다(페이지 입력과 같은 규칙)
    private func updateNotice() {
        if let dialog = pageDialog {
            notice.show(dialog: dialog, canAnswer: acceptsInput, sending: answeredDialog == dialog.id)
        } else if pageUnresponsive != nil {
            notice.showUnresponsive()
        } else {
            notice.hide()
        }
    }

    private func answerNotice(accept: Bool, text: String?) {
        touched()
        if let dialog = pageDialog {
            guard acceptsInput, answeredDialog != dialog.id, let feed else { return }
            answeredDialog = dialog.id // 한 번만(두 번 눌러도, 닫힘 알림이 오기 전에 다시 Return 을 눌러도)
            updateNotice()
            // 보내지 못했으면(그새 제어가 넘어갔거나 연결이 끊김) 다시 누를 수 있게 되돌린다
            feed.answerDialog(dialog, accept: accept, text: text) { [weak self] in
                guard let self, self.answeredDialog == dialog.id else { return }
                self.answeredDialog = nil
                self.updateNotice()
            }
        } else if let target = pageUnresponsive {
            // 카드의 그 탭에(그새 다른 탭으로 옮겼어도 다른 탭을 닫거나 새로고침하지 않게)
            if accept { feed?.reloadTab(target) } else { feed?.closeTab(target) }
        }
    }

    /// 시험 명령 `browser-notice`
    var debugNotice: String { notice.debugText }
    func debugAnswerNotice(accept: Bool, text: String?) { answerNotice(accept: accept, text: text) }

    private func show(_ state: BrowserFeed.State) {
        guard !isGrid else { return }
        if case .resting = state {} else { wakeButton.isHidden = true }
        switch state {
        case .resting(let rest, let headless):
            show(.waiting(""))
            let minutes = max(1, Int((Date().timeIntervalSince1970 * 1000 - rest.at) / 60_000))
            let ago = minutes < 60 ? "\(minutes)분" : "\(minutes / 60)시간"
            let tabs = rest.tabs > 0 ? " · 탭 \(rest.tabs)개는 켜면 그대로 열립니다" : ""
            let ended = endedOff?() == true
            placeholder.attributedStringValue = Self.placeholderText(ended ? "작업이 끝나서 껐습니다" : "브라우저를 쉬게 했습니다",
                detail: ended ? "로그인은 남아 있습니다\(tabs)\n에이전트가 abx를 쓰면 저절로 켜집니다"
                    : "쓰지 않아 \(ago) 전에 껐습니다(메모리 절약)\(tabs)\n에이전트가 abx를 쓰면 저절로 켜집니다")
            restingHeadless = headless
            deviceButton.isHidden = true
            wakeButton.isHidden = false
            if !waking { wakeButton.title = wakeFailed ? "켜지 못함 · 다시 시도" : "다시 켜기"; wakeButton.isEnabled = true }
        case .waiting(let text):
            setPill(nil)
            shownDevice = nil
            screen.deviceKind = nil
            updateDeviceButton()
            setHeader(title: "브라우저", url: nil)
            setNavigation(false)
            blankPage = false
            // 브라우저가 없다: 예전 상태(AI 가 쓰는 중 등)를 상태 줄에 남기지 않는다
            lastStatus = nil
            page = nil
            shown = nil
            shownTarget = nil
            placeholder.attributedStringValue = Self.placeholderText(text)
            placeholder.isHidden = false
            screen.show(nil, viewport: viewport)
            setControl(nil)
        case .live(let status, let tab):
            lastStatus = status
            self.shown = tab
            // 누가 쥐고 있는지는 앞의 알약이, 넘긴 이유·기다리는 까닭은 아래 상태 줄이 말한다(updateStatusLine)
            setPill(pillContent)
            if let tab, tab.closed { showClosed(tab.tab.targetId); return }
            let shown = page ?? (status.tabs.first { $0.targetId == tab?.tab.targetId } ?? status.activeTab).map { ($0.url, $0.title) }
            // 보고 있는 페이지가 빈 탭(작업이 끝나고 남은 탭 등): 흰 화면 대신 어두운 안내
            if let url = shown?.0, !BrowserTabs.blank(url) { populatedBlank = nil }
            let populated = populatedBlank != nil && populatedBlank == shownTarget
            let blank = !populated && (shown.map { BrowserTabs.blank($0.0) } ?? false)
            if blank != blankPage {
                blankPage = blank
                if blank {
                    // 이 탭이 보낸 마지막 그림은 들고 있다가, 내용이 있는 페이지로 밝혀지면 바로 보인다
                    if heldFrame == nil, let last = lastFrame, last.target != nil, last.target == shownTarget { heldFrame = last }
                    screen.show(nil, viewport: viewport)
                    screen.hideCursor()
                    checkBlank(shownTarget)
                    placeholder.attributedStringValue = Self.placeholderText("열린 페이지가 없습니다", detail: "에이전트가 브라우저를 쓰면 여기에 보입니다")
                }
                placeholder.isHidden = !blank
                // 빈 탭에서 나왔다: 그사이 온 새 페이지 그림을 바로(멈춘 페이지는 다음 그림이 늦게 올 수 있다)
                // 그 탭이 보낸 그림만(옮기기 직전 빈 탭의 흰 그림이면 다음 그림을 기다린다)
                if !blank { showHeldFrame() }
                if !blank { retryCursor() }
            }
            // 제목이 없는 페이지는 Chrome 이 주소를 제목으로 준다 — 같으면 한 번만
            let title = shown.flatMap { $0.0.contains($0.1) ? nil : $0.1 }
            // 탭이 여럿이면 아래 탭 칩 줄이 그 수를 보인다(머리 줄에는 제목과 주소만)
            if blank { setHeader(title: "빈 탭", url: nil) } else { setHeader(title: title, url: shown?.0) }
            setNavigation(true)
            setControl(tab.map { status.control(of: $0.tab.targetId) } ?? status.control)
            updateDeviceButton()
        }
    }

    /// 머리 줄 알약: 보는 탭의 제어. 아무도 쥐지 않았는데 그 작업이 방금 끝났으면 "끝남"·"결과 있음"
    private var pillContent: BrowserChipView.Content? {
        guard let status = lastStatus else { return nil }
        let indicator = shown?.closed == true ? nil : BrowserIndicator(status, tab: shown?.tab.targetId)
        let card = arrangement?.cards.first { $0.id == shown?.task }
        if let card, card.state == .finished || card.state == .result, indicator == .idle || indicator == nil || shown?.agentHere != true,
           indicator != .user, indicator != .switching, indicator?.needsAttention != true { return .init(card.state) }
        return indicator.map { .init($0) } ?? card.map { .init($0.state) }
    }

    /// 크게 보던 작업의 탭이 닫혔다: 마지막 그림을 남긴다(다른 작업의 탭으로 옮겨 가지 않는다)
    private func showClosed(_ target: String) {
        blankPage = false
        let picture = pictures[target]
        if let picture { viewport = picture.viewport; screen.show(picture.image, viewport: picture.viewport) } else { screen.show(nil, viewport: viewport) }
        placeholder.attributedStringValue = Self.placeholderText("탭이 닫혔습니다", detail: "이 작업이 다른 탭을 쓰면 여기에 보입니다")
        placeholder.isHidden = picture != nil
        setHeader(title: arrangement?.cards.first { $0.id == shown?.task }.map { $0.title.isEmpty ? $0.name : $0.title } ?? "닫힌 탭", url: nil)
        setNavigation(false)
        setControl(nil)
        updateDeviceButton()
    }

    /// 화면 가운데 안내(제목 13pt + 설명 12pt)
    private static func placeholderText(_ title: String, detail: String? = nil) -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 6
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.emphasis), weight: .semibold),
            .foregroundColor: TermAppearance.textPrimary, .paragraphStyle: center])
        if let detail {
            text.append(NSAttributedString(string: "\n" + detail, attributes: [
                .font: TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row)),
                .foregroundColor: TermAppearance.textSecondary, .paragraphStyle: center]))
        }
        return text
    }

    /// 아래 상태 줄: 지금 누가 쥐고 있고, 사람이 무엇을 할 수 있는지
    private func updateStatusLine() {
        let indicator = lastStatus.flatMap { BrowserIndicator($0, tab: shown?.tab.targetId) }
        let agentHere = shown?.agentHere == true
        // 지금 다른 작업에서도 일하는 중이면 그 이름들
        let others = (arrangement?.cards ?? []).filter { $0.state == .working && $0.id != shown?.task }.map(\.name)
        let otherNames = others.count > 1 ? "\(others[0]) 외 \(others.count - 1)개" : others.first
        // 누가 쥐고 있는지는 머리 줄 알약이 말한다 — 여기는 다음에 할 일이나 예외만
        var text: String
        var color = TermAppearance.textSecondary
        switch indicator {
        case _ where isGrid:
            let cards = arrangement?.cards ?? []
            let waiting = cards.filter { $0.state == .needsUser }.count
            text = "작업 \(cards.count)개" + (waiting > 0 ? " · 내 조작 필요 \(waiting)개" : "") + " · 칸을 누르면 크게 봅니다"
        case _ where shown?.closed == true:
            text = "이 작업의 탭이 닫혔습니다 — 마지막 화면입니다"
        case _ where requesting:
            // 누른 뒤 답을 기다리는 중: 입력은 이미 막혔거나 아직이다 — 그렇다고 말한다
            text = givingBack ? "에이전트에게 넘기는 중…" : "제어 가져오는 중… 에이전트가 하던 동작이 끝나면 넘어옵니다"
                + (pendingMove != nil ? " · 받으면 이동합니다" : "")
        case .agent?:
            if !agentHere, let otherNames {
                text = "에이전트가 \u{201C}\(otherNames)\u{201D} 작업에서 일하는 중 · 이 탭을 조작하려면 \u{201C}제어 가져오기\u{201D}"
            } else {
                text = "보기만 할 수 있습니다 — 직접 하려면 \u{201C}제어 가져오기\u{201D}"
            }
        case .user?:
            text = "끝나면 \u{201C}에이전트에게 돌려주기\u{201D}" + othersContinue(otherNames)
        case .waiting(let message)?:
            text = (message.isEmpty ? "" : message + " — ") + "끝나면 \u{201C}에이전트에게 돌려주기\u{201D}" + othersContinue(otherNames)
        case .switching?:
            text = "에이전트가 하던 동작이 끝나기를 기다립니다" + (pendingMove != nil ? " · 제어를 받으면 이동합니다" : "")
        case .idle?:
            text = "페이지를 눌러 보려면 \u{201C}제어 가져오기\u{201D}"
        case nil:
            text = ""
        }
        if let note = transientNote {
            if note.until > Date() { text = note.text; color = TermAppearance.warnText } else { transientNote = nil }
        }
        if statusLine.stringValue != text { statusLine.crossFadeNextChange() }
        statusLine.stringValue = text
        statusLine.textColor = color
        statusLine.toolTip = text
        // 초록 테두리는 AI 가 바로 이 탭에서 일할 때만(다른 탭에서 일하면 이 페이지에 그리면 헷갈린다)
        screen.setAgentActive(control == .agent && agentHere && !blankPage)
    }

    /// 이 탭만 쥔 동안 다른 작업은 계속된다(예전 방식으로 브라우저 전체를 넘겼으면 모두 멈춰 있다)
    private func othersContinue(_ names: String?) -> String {
        if lastStatus?.handoff != nil { return " · 그동안 이 브라우저의 다른 작업도 멈춥니다" }
        return names.map { " · \u{201C}\($0)\u{201D} 작업은 계속됩니다" } ?? " · 다른 작업은 계속할 수 있습니다"
    }

    /// 머리 줄 가운데: 제목은 textPrimary, 주소는 textSecondary 로 따로(줄이 모자라면 주소가 먼저 줄어든다)
    private func setHeader(title: String?, url: String?) {
        let title = title?.isEmpty == false ? title : nil
        let url = url?.isEmpty == false ? url : nil
        titleLabel.stringValue = title ?? ""
        titleLabel.toolTip = title
        // 주소창은 브라우저가 떠 있으면 늘 있다(빈 탭이면 비어 있고 "주소 또는 검색어") — 편집 중이면 끝난 뒤에 보인다
        address.address = url ?? ""
        hasAddress = !navBar.isHidden || url != nil // 이동 단추가 없으면(모두 보기·닫힌 탭) 빈 주소창도 없다
        // 제목이 없고 주소만 있으면 주소가 머리 줄의 이름이다
        address.idleColor = title == nil ? TermAppearance.textPrimary : TermAppearance.textSecondary
        fitHeader()
    }

    private var hasAddress = false
    private var editingAddress = false

    /// 제목·주소를 보일지(좁아서 글자 조각만 남을 것은 숨긴다 — 규칙은 BrowserHeaderFit). 편집하는 동안은 주소창만
    private func fitHeader() {
        let title = titleLabel.stringValue.isEmpty || editingAddress ? nil : Double(titleLabel.intrinsicContentSize.width)
        let fit = BrowserHeaderFit.fit(available: Double(deviceButton.frame.minX - Space.sm - header.frame.minX), title: title,
                                       address: hasAddress ? Double(address.intrinsicContentSize.width) : nil,
                                       spacing: Double(Space.sm), scale: Double(TermAppearance.scaled(100)) / 100)
        if titleLabel.isHidden == fit.title { titleLabel.isHidden = !fit.title }
        let showsAddress = editingAddress || fit.address
        if address.isHidden == showsAddress { address.isHidden = !showsAddress }
    }

    override func layout() {
        super.layout()
        fitHeader()
    }

    private func setPill(_ content: BrowserChipView.Content?) {
        statePill.isHidden = content == nil
        if let content { statePill.content = content }
        placeHeader()
    }

    /// 이동 단추 줄은 알약 뒤(알약이 없으면 칸 앞), 머리 줄은 이동 단추 뒤(단추가 없으면 그 자리)
    private var placedHeader: (pill: Bool, nav: Bool)?

    private func placeHeader() {
        let state = (pill: !statePill.isHidden, nav: !navBar.isHidden)
        guard placedHeader.map({ $0 != state }) ?? true else { return }
        placedHeader = state
        let start = state.pill ? statePill.trailingAnchor : leadingAnchor
        // 나가는 제약을 먼저 끈다(둘이 함께 켜진 순간이 없게)
        NSLayoutConstraint.deactivate(headerLeading)
        headerLeading = [
            navBar.leadingAnchor.constraint(equalTo: start, constant: Space.sm),
            state.nav ? header.leadingAnchor.constraint(equalTo: navBar.trailingAnchor, constant: Space.sm)
                : header.leadingAnchor.constraint(equalTo: start, constant: Space.sm),
        ]
        NSLayoutConstraint.activate(headerLeading)
    }

    // MARK: - 탭 칩

    /// 탭이 둘 이상이거나 사람이 고른 탭을 보고 있으면 칩 줄을 보인다
    /// AI 커서: AI 가 쥐고 있을 때, 지금 그림이 나오는 그 탭의 것만(탭을 옮기는 사이 새 탭 커서가 옛 그림 위에 뜨지 않게).
    /// 아직 보여 줄 수 없으면(첫 그림이 오는 중, 빈 탭에서 넘어오는 중, 그 탭으로 옮기는 중) 들고 있다가 준비되면 —
    /// feed 는 같은 커서를 다시 보내지 않으니 여기서 놓치면 그 단계의 커서는 영영 안 보인다.
    private var pendingCursor: AgentCursor?
    /// 지금 칸에 있는 그림을 보낸 탭 — 탭을 옮긴 직후엔 아직 옛 탭 그림이다
    private var frameTarget: String?

    private func offerCursor(_ cursor: AgentCursor) {
        guard control == .agent, Date().timeIntervalSince1970 * 1000 - cursor.t < 3000 else { pendingCursor = nil; return }
        let shown = !blankPage && cursor.targetId == shownTarget && cursor.targetId == frameTarget && screen.showCursor(cursor)
        pendingCursor = shown ? nil : cursor
    }

    /// 빈 탭에 있는 동안 온 그림: 그 그림을 보낸 탭이 보이는 탭이 되면 바로 보인다(가만한 페이지는 다음 그림이 늦다).
    /// 옮기기 직전 빈 탭의 흰 그림이면 보이지 않고 그 탭의 그림을 기다린다.
    private func showHeldFrame() {
        guard let held = heldFrame, held.target != nil, held.target == shownTarget else { return }
        heldFrame = nil
        frameTarget = held.target
        screen.show(held.image, viewport: held.size)
        placeholder.isHidden = true
        retryCursor()
    }

    private func retryCursor() {
        if let cursor = pendingCursor { offerCursor(cursor) }
    }

    /// 주소만 about:blank 인데 내용이 있는 페이지(document.write·스타일 등 — 빈 문서의 틀 말고 무엇이든 있으면): 빈 페이지는 다시 그리지 않으니, 빈 탭에 그림이
    /// 오면 그때 문서가 정말 비었는지 본다. 내용이 있으면 그 탭은 보통 페이지처럼 보인다.
    private var populatedBlank: String?
    private var checkingBlank = false
    /// 확인하는 동안 다른 확인이 왔다(탭을 옮겼다 등): 끝나면 지금 탭을 다시 본다
    private var blankRecheck = false

    private func checkBlank(_ target: String?) {
        guard let target, target == shownTarget, populatedBlank != target, let feed else { return }
        guard !checkingBlank else { blankRecheck = true; return }
        checkingBlank = true
        blankRecheck = false
        feed.evaluate("document.documentElement.outerHTML.replace(/\\s/g, '') !== '<html><head></head><body></body></html>'") { [weak self] value in
            guard let self else { return }
            self.checkingBlank = false
            guard value as? Bool == true, self.blankPage, self.shownTarget == target else {
                if self.blankRecheck, self.blankPage { self.checkBlank(self.shownTarget) }
                return
            }
            self.populatedBlank = target
            self.feed?.keepBlank(target)
            if let status = self.lastStatus { self.show(.live(status, self.shown)) }
        }
    }

    private func revealShownChip() {
        guard !tabScroll.isHidden, let i = chips.firstIndex(where: \.shown),
              let chip = tabBar.arrangedSubviews.first(where: { $0.identifier?.rawValue == "chip" && $0.tag == i }) else { return }
        layoutSubtreeIfNeeded()
        chip.scrollToVisible(chip.bounds.insetBy(dx: -Space.md, dy: 0))
    }

    private func showTabs(_ chips: [BrowserTabs.Chip], pinned: Bool) {
        let shown = chips.first(where: \.shown)?.targetId
        let device = chips.first(where: \.shown)?.device
        if device != shownDevice || shown != shownTarget {
            shownDevice = device
            screen.deviceKind = device?.isMobile == true ? device?.kind : nil
        }
        if shown != shownTarget {
            screen.releaseInput() // 앞 탭에서 누르던 버튼·조합 중 글자를 이 탭에 잇지 않는다
            shownTarget = shown
            history = nil
            refreshHistory() // 뒤로·앞으로는 그 탭의 기록
            populatedBlank = nil
            screen.hideCursor() // 커서는 그 탭의 것
            // 칩이 많으면 보는 탭의 칩이 가려질 수 있다(다시 짜고 배치한 뒤에)
            DispatchQueue.main.async { [weak self] in self?.revealShownChip() }
            // 그 탭의 마지막 그림(격자에서 받던 것 등)부터 — 가만한 페이지는 새 그림이 늦다
            if !blankPage, let shown, let picture = pictures[shown] {
                viewport = picture.viewport
                frameTarget = shown
                lastFrame = (picture.image, picture.viewport, shown)
                screen.show(picture.image, viewport: picture.viewport)
                placeholder.isHidden = true
            }
            // 빈 주소인 탭으로 옮겼다: 내용이 있는지 이제 본다 — 가만한 페이지는 다시 그리지 않는다
            if blankPage { checkBlank(shown) }
            if !blankPage { showHeldFrame() }
            retryCursor() // 이 탭으로 옮기길 기다리던 커서
        }
        for chip in chips { devices[chip.targetId] = chip.device }
        updateStatusLine()
        updateDeviceButton()
        guard chips != self.chips || tabBar.arrangedSubviews.last?.identifier?.rawValue != (pinned ? "follow" : "chip") else { return }
        // 칩 줄을 다시 짠다. 새로 생긴 칩은 서서히 나타나고, 사라진 칩은 있던 자리에서 서서히 걷힌다(처음 그릴 때·동작 줄이기·창 밖은 바로)
        let previous = self.chips
        let animate = !previous.isEmpty && window != nil && !Motion.reduced
        var leaving: [(view: NSView, frame: NSRect)] = []
        if animate {
            for view in tabBar.arrangedSubviews where view.identifier?.rawValue == "chip" && previous.indices.contains(view.tag) {
                let old = previous[view.tag]
                if !chips.contains(where: { $0.targetId == old.targetId }) { leaving.append((view, view.frame)) }
            }
        }
        self.chips = chips
        for view in tabBar.arrangedSubviews {
            if leaving.contains(where: { $0.view === view }) { tabBar.removeArrangedSubview(view) } else { view.removeFromSuperview() }
        }
        for ghost in leaving {
            // 칩 줄이 다시 짜이는 동안 있던 자리에 남아 서서히 사라진다
            ghost.view.translatesAutoresizingMaskIntoConstraints = true
            ghost.view.frame = ghost.frame
            (ghost.view as? NSControl)?.isEnabled = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.exit
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ghost.view.animator().alphaValue = 0
            } completionHandler: { ghost.view.removeFromSuperview() }
        }
        defer { updateTabRow() }
        guard chips.count > 1 || pinned else { return }
        var group: String?? = .none
        for (i, chip) in chips.enumerated() {
            if group != .some(chip.group) {
                // 묶음 사이는 조금 더 띄운다
                if let last = tabBar.arrangedSubviews.last { tabBar.setCustomSpacing(10, after: last) }
                group = .some(chip.group)
                let label = NSTextField(labelWithString: chip.group.map { $0 == BrowserTabs.main ? "메인" : $0 } ?? "내 탭")
                label.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.caption), weight: .semibold)
                label.textColor = TermAppearance.textSecondary
                tabBar.addArrangedSubview(label)
            }
            let text = chip.text.count > 22 ? String(chip.text.prefix(21)) + "…" : chip.text
            let button = NSButton(title: text, target: self, action: #selector(chipClicked(_:)))
            // 폰·태블릿으로 보는 탭은 이름 앞에 기기 그림(iphone·ipad), AI 가 마지막으로 일한 탭은 초록 점(agent)
            if let device = chip.device, device.isMobile {
                button.image = NSImage(systemSymbolName: DeviceButton.symbol(device), accessibilityDescription: device.name)?
                    .withSymbolConfiguration(.init(pointSize: TermAppearance.scaled(TypeSize.secondary), weight: .regular))
                button.imagePosition = .imageLeading
                button.imageHugsTitle = true
            }
            if chip.agentHere { Self.markAgent(button, text: text) }
            button.identifier = NSUserInterfaceItemIdentifier("chip")
            button.tag = i
            button.bezelStyle = .recessed
            button.setButtonType(.pushOnPushOff)
            button.controlSize = .small
            button.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
            button.state = chip.shown ? .on : .off
            let owner = chip.users ? "직접 연 탭" + (chip.group != nil ? " · 에이전트가 맡아 쓰는 중" : "") : "에이전트 탭 · 작업 공간 \(chip.group ?? BrowserTabs.main)"
            button.toolTip = [chip.title, chip.url, [chip.tabId, owner].compactMap { $0 }.joined(separator: " · "),
                              chip.agentHere ? "에이전트가 마지막으로 일한 탭" : nil,
                              chip.device.map { "기기: \($0.name)\($0.landscape ? " · 가로" : "") · \(Int($0.width))×\(Int($0.height))" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            let menu = NSMenu()
            let close = NSMenuItem(title: "탭 닫기", action: #selector(closeChip(_:)), keyEquivalent: "")
            close.target = self
            close.tag = i
            menu.addItem(close)
            button.menu = menu
            tabBar.addArrangedSubview(button)
            if animate, !previous.contains(where: { $0.targetId == chip.targetId }) {
                // 새 탭: 자리를 잡은 채 서서히
                button.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.standard
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    button.animator().alphaValue = 1
                }
            }
        }
        if pinned {
            let follow = NSButton(title: "에이전트 따라가기", target: self, action: #selector(followAgent))
            follow.identifier = NSUserInterfaceItemIdentifier("follow")
            follow.bezelStyle = .inline
            follow.controlSize = .small
            follow.font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.secondary))
            follow.toolTip = "이 탭에 고정하지 않고, 이 작업에서 에이전트가 일하는 탭을 따라가며 보기"
            tabBar.addArrangedSubview(follow)
        }
    }

    /// AI 가 마지막으로 일한 탭: 칩 이름 앞에 AI 색(agent) 작은 점 — 회색 글자 사이에서도 바로 보이게
    private static func markAgent(_ button: NSButton, text: String) {
        let size = TermAppearance.scaled(TypeSize.secondary)
        let dot = NSTextAttachment()
        let side = TermAppearance.scaled(6)
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "에이전트가 마지막으로 일한 탭")?
            .withSymbolConfiguration(.init(pointSize: side, weight: .regular).applying(.init(paletteColors: [TermAppearance.agent.resolved(button.effectiveAppearance)])))
        dot.bounds = CGRect(x: 0, y: (size * 0.7 - side) / 2, width: side, height: side)
        let title = NSMutableAttributedString(attachment: dot)
        title.append(NSAttributedString(string: " " + text, attributes: [.font: TermAppearance.uiTextFont(size, weight: .semibold)]))
        button.attributedTitle = title
        button.attributedAlternateTitle = title
    }

    @objc private func chipClicked(_ sender: NSButton) {
        touched()
        guard chips.indices.contains(sender.tag) else { return }
        screen.hideCursor() // 다른 탭으로 가면 그 커서는 이제 보이지 않는 탭의 것
        feed?.watch(chips[sender.tag].targetId)
    }

    @objc private func closeChip(_ sender: NSMenuItem) {
        touched()
        guard chips.indices.contains(sender.tag) else { return }
        feed?.closeTab(chips[sender.tag].targetId)
    }

    @objc private func followAgent() {
        touched()
        feed?.follow()
    }

    /// 시험 명령 `browser-overview`: 방식·고름·칸·스트림, 격자면 칸마다 자리
    var debugOverview: String { (feed?.debugOverview ?? "no feed") + (isGrid ? "\n" + overview.debugCards : "") + "\nstatus-line \"\(statusLine.stringValue)\"" }
    /// 시험 명령 `browser-all`·`browser-task`
    func debugShowAll() { showAll() }
    func debugPickTask(_ name: String) -> Bool {
        if isGrid { return overview.debugPick(name) }
        guard let card = arrangement?.cards.first(where: { $0.name == name || $0.id.task == name }) else { return false }
        choose(.task(card.id))
        return true
    }

    /// 시험 명령 `browser-tabs`·`browser-watch`·`browser-cursor`
    var debugTabs: String { feed?.debugTabs ?? "no feed" }
    var debugCursor: String { screen.debugCursor }
    func debugWatch(_ prefix: String) {
        if prefix == "follow" { feed?.follow(); return }
        if let chip = chips.first(where: { $0.targetId.hasPrefix(prefix) || $0.tabId == prefix || $0.text == prefix }) { feed?.watch(chip.targetId) }
    }

    private func setControl(_ control: AbxStatus.Control?) {
        // 사용자 제어가 끝나면(에이전트가 abx resume 했을 때 포함) 누르던 버튼·조합 중인 글자를 정리한다
        if self.control == .user, control != .user { screen.releaseInput() }
        self.control = control
        if control != .agent { screen.hideCursor(); pendingCursor = nil } // AI 커서는 AI 가 쥐고 있을 때만
        updateNotice() // 대화상자 단추는 사람이 제어를 가진 동안만
        // AI 가 쓰는 동안: 화면에 초록 테두리, 아래 상태 줄에 "보기만 돼요"(ego-browser 처럼 — updateStatusLine)
        updateStatusLine()
        controlButton.isHidden = control == nil
        controlButton.isEnabled = !requesting && control != .switching
        // 누른 뒤 답을 기다리는 동안은 그렇다고 보인다
        controlButton.title = requesting ? (givingBack ? "에이전트에게 넘기는 중…" : "제어 가져오는 중…")
            : control == .user ? "에이전트에게 돌려주기" : "제어 가져오기"
        // 버튼 색 = 누르면 넘어갈 쪽: 가져오기는 주 버튼 색(accentFill), 돌려주기는 AI 색(agent)
        controlButton.style = control == .user ? .agent : .primary
        if control == nil { pendingMove = nil } // 브라우저가 없어졌다
        updateNavButtons() // 단추 풍선 도움말(제어를 가져온 뒤)
        runPendingMove()
    }

    /// 돌려주는 중: abx resume 이 끝나기 전부터 입력을 막는다(돌려준 뒤 AI 동작에 사람 입력이 섞이지 않게)
    private var givingBack = false

    @objc private func toggleControl() {
        guard let feed, !requesting else { return }
        if control != .user { touched() } // 제어를 가져온다
        requesting = true
        givingBack = control == .user
        setControl(control)
        let done: () -> Void = { [weak self] in
            self?.requesting = false
            self?.givingBack = false
            // 제어를 받으면 할 이동: 사람 차례라는 상태는 이 답보다 조금 늦게 올 수 있어 잠깐만 더 기다린다
            if self?.pendingMove != nil { self?.pendingMove?.until = Date().addingTimeInterval(3) }
            self?.setControl(self?.control)
        }
        if control == .user {
            pendingMove = nil
            screen.releaseInput()
            givingBack = true // 이 순간부터 입력을 버린 뒤
            feed.giveBack(completion: done) // 돌려준다(누르던 버튼·조합 중 글자는 넘기기 전에 정리한다)
        } else {
            feed.takeControl(completion: done)
            window?.makeFirstResponder(screen)
        }
    }

    /// 쉬는 브라우저를 띄울 때 창 없이인지(쉬기 전과 같게) · 켜는 중인지
    private var restingHeadless = true
    private var waking = false
    private var wakeFailed = false

    @objc private func wake() {
        guard !waking, let feed else { return }
        waking = true
        wakeButton.title = "켜는 중…"
        wakeButton.isEnabled = false
        feed.wake(headless: restingHeadless) { [weak self] ok in
            self?.waking = false
            self?.wakeFailed = !ok
            self?.wakeButton.title = ok ? "다시 켜기" : "켜지 못함 · 다시 시도"
            self?.wakeButton.isEnabled = true
        }
    }

    // MARK: - 기기(폰·태블릿·창 크기)

    private func loadCatalog(_ feed: BrowserFeed) {
        Self.catalogWaiters.append { [weak self] in self?.updateDeviceButton() }
        guard !Self.catalogRequested else { return }
        Self.catalogRequested = true
        feed.loadDevices { catalog in
            Self.catalog = catalog
            Self.catalogRequested = catalog != nil // 못 읽었으면 다음 칸이 다시 묻는다
            let waiters = Self.catalogWaiters
            Self.catalogWaiters = []
            waiters.forEach { $0() }
        }
    }

    private func updateDeviceButton() {
        guard Self.catalog != nil, let status = lastStatus, status.running, shownTarget != nil else {
            deviceButton.isHidden = true
            return
        }
        deviceButton.isHidden = false
        deviceButton.show(shownDevice, busy: deviceBusy)
    }

    /// 기기를 바꿀 수 없는 까닭: AI 가 바로 이 탭에서 일하는 중(그 페이지를 다시 읽으면 AI 동작이 깨진다)
    private var deviceLock: String? {
        guard control == .switching || (control == .agent && shown?.agentHere == true) else { return nil }
        return "에이전트가 이 탭에서 작업 중이라 바꿀 수 없습니다 — \u{201C}제어 가져오기\u{201D} 뒤에 바꾸세요"
    }

    @objc private func showDeviceMenu() {
        guard let catalog = Self.catalog, !deviceBusy else { return }
        touched()
        let menu = DeviceMenu.build(catalog: catalog, current: shownDevice, recents: Self.recents.ids, locked: deviceLock,
            pick: { [weak self] id, landscape in self?.pickDevice(id, landscape: landscape) },
            custom: { [weak self] in
                DeviceMenu.askCustomSize(window: self?.window) { id in
                    if let id { self?.pickDevice(id, landscape: false) }
                }
            })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: deviceButton.bounds.height + 2), in: deviceButton)
    }

    /// 보고 있는 탭을 그 기기로(nil = 데스크톱). abx 가 그 탭만 바꾸고 페이지를 다시 읽는다.
    private func pickDevice(_ id: String?, landscape: Bool) {
        guard let feed, let target = shownTarget, !deviceBusy, deviceLock == nil else { return }
        if let id { var recents = Self.recents; recents.use(id); Self.recents = recents }
        deviceBusy = true
        updateDeviceButton()
        feed.setDevice(id ?? "desktop", landscape: landscape, target: target) { [weak self] error in
            guard let self else { return }
            self.deviceBusy = false
            if let error {
                self.transientNote = ("기기를 바꾸지 못했습니다: \(error)", Date().addingTimeInterval(5))
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in self?.updateStatusLine() }
                self.updateStatusLine()
            }
            self.updateDeviceButton()
        }
    }

    /// 시험 명령 `browser-device-menu`: 기기 메뉴를 글로(들여쓰기 = 하위 메뉴, ✓ 지금 기기, – 그 기기가 든 곳, ✗ 꺼진 항목)
    var debugDeviceMenu: String {
        guard let catalog = Self.catalog else { return "no catalog" }
        let menu = DeviceMenu.build(catalog: catalog, current: shownDevice, recents: Self.recents.ids, locked: deviceLock,
                                    pick: { _, _ in }, custom: {})
        func walk(_ menu: NSMenu, _ depth: Int) -> [String] {
            menu.items.flatMap { item -> [String] in
                if item.isSeparatorItem { return [String(repeating: "  ", count: depth) + "----"] }
                let mark = item.state == .on ? "✓ " : item.state == .mixed ? "– " : ""
                let off = item.isEnabled || item.submenu != nil ? "" : " ✗"
                let line = String(repeating: "  ", count: depth) + mark + item.title + off
                return [line] + (item.submenu.map { walk($0, depth + 1) } ?? [])
            }
        }
        return walk(menu, 0).joined(separator: "\n")
    }

    /// 시험 명령 `browser-device <id|desktop> [landscape]`
    func debugDevice(_ id: String, landscape: Bool) { pickDevice(id == "desktop" ? nil : id, landscape: landscape) }
    var debugDeviceState: String {
        "catalog=\(Self.catalog.map { "\($0.groups.count) groups" } ?? "nil") shown=\(shownDevice?.id ?? "desktop")\(shownDevice?.landscape == true ? " landscape" : "") busy=\(deviceBusy) hidden=\(deviceButton.isHidden) lock=\(deviceLock ?? "-")"
    }

    @objc private func showDisplayMenu() {
        guard let menu = displayMenu?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: displayButton.bounds.height + 2), in: displayButton)
    }

    // MARK: - 이동(주소창·뒤로·앞으로·새로고침)

    /// 보는 탭의 이동 기록(뒤로·앞으로 단추를 켤지) — 탭을 옮기거나 주소가 바뀌면 다시 읽는다
    private var history: NavigationHistory?
    /// 늦게 온 옛 답이 새 답을 덮지 않게
    private var historySeq = 0

    /// 제어를 받은 뒤 할 이동. 에이전트가 쥐고 있거나 아무도 쥐지 않았을 때 누르면(페이지 입력과 같은 규칙 — 사람이 제어를 가진 동안만)
    /// "제어 가져오기"(abx handoff)를 먼저 하고, 사람 차례가 되면 그때 한다. 누른 탭이 아직 보는 탭일 때만.
    private struct PendingMove {
        let move: PageMove
        let target: String
        /// 이때까지 사람 차례가 안 되면 버린다(가져오는 중에는 끝없이 — 가져오기가 끝나면 몇 초만)
        var until: Date
    }
    private var pendingMove: PendingMove?

    /// 브라우저가 떠 있을 때만 이동 단추·주소창을 보인다
    private func setNavigation(_ visible: Bool) {
        if navBar.isHidden == visible {
            if !visible, address.isEditing { leaveAddress() }
            navBar.isHidden = !visible
            hasAddress = visible
            placeHeader()
            fitHeader()
        }
        if !visible { history = nil; pendingMove = nil }
        updateNavButtons()
    }

    private func updateNavButtons() {
        let live = !navBar.isHidden && shownTarget != nil
        // 에이전트가 쥐고 있으면 누를 때 제어를 먼저 가져온다고 알린다
        let after = control == .user ? "" : " — 제어를 가져온 뒤"
        for (button, on, tip) in [(backButton, live && history?.canGoBack == true, "뒤로"),
                                  (forwardButton, live && history?.canGoForward == true, "앞으로"),
                                  (reloadButton, live, "새로고침 (⌘R)")] {
            button.isEnabled = on
            button.alphaValue = on ? 1 : 0.4
            button.toolTip = tip + after
        }
    }

    private func refreshHistory() {
        guard let feed else { return }
        historySeq += 1
        let seq = historySeq
        feed.history { [weak self] history in
            guard let self, self.feed === feed, self.historySeq == seq else { return }
            self.history = history
            self.updateNavButtons()
        }
    }

    @objc private func goBack() { move(.back) }
    @objc private func goForward() { move(.forward) }
    @objc private func reloadPage() { move(.reload) }

    /// 주소창에서 Enter: 갈 주소로 바꿔(스킴 없으면 https://, 도메인 같지 않으면 검색) 화면으로 포커스를 돌리고 옮긴다
    private func submitAddress(_ text: String) {
        let url = AddressInput.destination(text)
        leaveAddress()
        if let url { move(.open(url)) }
    }

    /// 주소창 편집을 끝낸다(Esc·Enter): 포커스는 화면으로, 주소창은 지금 주소로
    private func leaveAddress() {
        window?.makeFirstResponder(screen)
    }

    /// ⌘L: 주소창을 전체 고른 채 편집
    private func focusAddress() {
        guard !navBar.isHidden else { return }
        touched()
        // 이미 편집 중이면 친 글을 두고 전체만 다시 고른다
        if address.isEditing { address.currentEditor()?.selectAll(nil); return }
        address.isHidden = false // 좁아서 숨겼어도 편집은 할 수 있다
        window?.makeFirstResponder(address)
    }

    /// 이동 하나. 사람이 제어를 가졌으면 바로, 아니면 제어를 먼저 가져오고(toggleControl — 머리 줄 버튼과 같은 길) 받으면 한다.
    /// 에이전트가 다른 탭에서 일하는 중이어도, 아무도 쥐지 않았어도(idle) 먼저 가져온다 — 에이전트가 모르게 페이지가 바뀌지 않게.
    private func move(_ move: PageMove) {
        guard let feed, let target = shownTarget, control != nil, !navBar.isHidden else { return }
        touched()
        if acceptsInput { perform(move, feed: feed, target: target); return }
        guard !givingBack else { return } // 돌려주는 중의 늦은 누름은 버린다(입력과 같게)
        // 다른 곳(다른 칸·메뉴)에서 가져오기를 이미 요청해 기다리는 중이면 또 요청하지 않고 끝나길 기다린다(abx handoff 는 330초까지)
        let elsewhere = control == .switching && !requesting
        pendingMove = PendingMove(move: move, target: target, until: elsewhere ? Date().addingTimeInterval(330) : .distantFuture)
        if requesting || elsewhere { updateStatusLine() } else { toggleControl() }
    }

    private func perform(_ move: PageMove, feed: BrowserFeed, target: String) {
        feed.navigate(move, target: target) { [weak self] failure in
            guard let self, let failure else { return }
            self.note("이동하지 못했습니다: \(failure)")
        }
    }

    /// 제어를 받았으면 기다리던 이동을 한다(setControl 이 부른다)
    private func runPendingMove() {
        guard let pending = pendingMove else { return }
        guard Date() < pending.until else { pendingMove = nil; updateStatusLine(); return }
        guard !requesting, acceptsInput, let feed else { return }
        pendingMove = nil
        guard pending.target == shownTarget else { note("보는 탭이 바뀌어 이동하지 않았습니다"); return }
        perform(pending.move, feed: feed, target: pending.target)
    }

    /// 상태 줄에 5초 동안 보일 말
    private func note(_ text: String) {
        transientNote = (text, Date().addingTimeInterval(5))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in self?.updateStatusLine() }
        updateStatusLine()
    }

    /// 이 칸에 키보드 포커스가 있을 때만(화면·주소창): ⌘L 주소창, ⌘R 새로고침 — 키 위치로(한글 입력 중에도).
    /// ⌘[ ⌘] 는 받지 않는다: 앱이 이미 이전·다음 세션(보기 메뉴·세션 창 단축키)과 편집기 뒤로·앞으로(이동 메뉴)에 쓴다 — 뒤로·앞으로는 머리 줄 단추로
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard event.type == .keyDown, mods == .command, !navBar.isHidden,
              (window?.firstResponder as? NSView)?.isDescendant(of: self) == true else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 37: focusAddress(); return true // ⌘L
        case 15: move(.reload); return true  // ⌘R
        default: return super.performKeyEquivalent(with: event)
        }
    }

    /// 시험 명령 `browser-nav <back|forward|reload|address|go 글>`: 머리 줄 단추·주소창과 같은 길
    func debugNavigate(_ argument: String) {
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "back": move(.back)
        case "forward": move(.forward)
        case "reload": move(.reload)
        case "address": focusAddress()
        case "go": if parts.count > 1 { submitAddress(parts[1]) }
        default: break
        }
    }

    /// 시험 명령 `browser-nav-state`
    var debugNavState: String {
        "address=\(address.address.isEmpty ? "-" : address.address) editing=\(address.isEditing) hidden=\(navBar.isHidden)"
            + " back=\(backButton.isEnabled) forward=\(forwardButton.isEnabled) reload=\(reloadButton.isEnabled)"
            + " history=\(history.map { "\($0.currentIndex)/\($0.entries.count)" } ?? "-") pending=\(pendingMove.map { "\($0.move)" } ?? "-")"
    }

    /// 메뉴·시험 명령용
    func takeControl() { if control != .user { toggleControl() } }
    func giveBack() { if control == .user { toggleControl() } }

    // MARK: - 입력 (BrowserScreenView 가 부른다)

    /// 사람이 제어를 가진 동안만 보낸다(그 밖에는 버림)
    var acceptsInput: Bool { control == .user && !givingBack && feed != nil }

    func send(_ method: String, _ params: [String: Any]) {
        guard acceptsInput, let shownTarget else { return }
        feed?.input(method, params, to: shownTarget)
    }

    /// 마우스 밑 요소가 정한 커서를 페이지에 묻는다(입력이 아니라 읽기라 제어와 상관없이 — 스트림이 없으면 nil)
    func pageCursor(at css: CGPoint, completion: @escaping (PageCursor?) -> Void) {
        guard let feed else { completion(nil); return }
        feed.evaluate(PageCursor.queryScript(x: Double(css.x), y: Double(css.y))) { [weak self] value in
            guard let self, self.feed === feed else { return }
            completion(PageCursor.parse(value as? String))
        }
    }

    /// 화면 뷰의 점(위가 0) → 페이지 CSS 좌표
    func cssPoint(_ point: CGPoint) -> CGPoint? {
        screen.transform(viewport).cssPoint(point)
    }

    /// 페이지 CSS 좌표 → 창 좌표(시험 명령 `browser-click` 이 실제 마우스 이벤트를 만들 때)
    func windowPoint(css: CGPoint) -> NSPoint? {
        let rect = screen.transform(viewport).imageRect
        guard rect.width > 0 else { return nil }
        let local = NSPoint(x: rect.minX + css.x * rect.width / viewport.width, y: rect.minY + css.y * rect.height / viewport.height)
        return screen.convert(local, to: nil)
    }

    /// 포커스가 실제로 있는 요소(그림자 DOM·같은 출처 iframe 안까지)를 찾는 식의 앞부분
    private static let focusedJS = """
      const deep = () => { let doc = document, el = doc.activeElement;
        for (;;) {
          if (el && el.shadowRoot && el.shadowRoot.activeElement) { el = el.shadowRoot.activeElement; continue; }
          if (el && el.tagName === 'IFRAME') { try { doc = el.contentDocument; el = doc.activeElement; continue; } catch (e) {} }
          return { doc: el ? el.ownerDocument : doc, el };
        } };
      const { doc, el } = deep();
      const field = el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') && el.selectionStart != null;
      // 비밀번호 칸은 Chrome 처럼 복사·잘라내기를 거절한다(클립보드에 평문으로 남지 않게)
      if (el && el.tagName === 'INPUT' && el.type === 'password') return null;
      const text = field ? el.value.substring(el.selectionStart, el.selectionEnd) : String(doc.getSelection());
    """

    /// 선택한 글(입력 칸 안의 선택 포함)을 macOS 클립보드로. cut 이면 같은 계산 안에서 지운다
    /// (읽기와 지우기 사이에 다른 입력이 끼어 엉뚱한 선택을 지우지 않게).
    func copySelection(cut: Bool = false) {
        guard acceptsInput, let feed, let shownTarget else { return }
        let js = "(() => {" + Self.focusedJS + (cut ? "if (text) doc.execCommand('delete');" : "") + "return text; })()"
        feed.evaluate(js, asInputTo: shownTarget) { [weak self] value in
            // 그 사이 스트림이 바뀌었거나(멈춤·다시 시작) 제어가 넘어갔으면 버린다
            guard let self, self.feed === feed, let text = value as? String, !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// 색을 채운 알약 버튼. 기본 버튼의 bezelColor 는 창이 앞에 있을 때만 칠해져, 늘 보이게 직접 그린다.
/// primary = 화면의 하나뿐인 주 버튼(accentFill + onAccent), agent = AI 에게 돌려주기(agent + onAgent), secondary = 그 곁의 보조 버튼.
/// 글자는 채운 색 위의 짝 색(onAccent·onAgent)이라 어느 모양에서든 대비가 정해져 있다. 키보드 포커스 링을 그린다.
final class PillButton: NSButton {
    enum Style { case primary, agent, secondary }
    var style: Style = .primary {
        didSet {
            guard style != oldValue else { return }
            crossFadeNextChange() // 가져오기 ↔ 돌려주기: 색과 글자가 서서히 바뀐다
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
    }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: 11)])
        return NSSize(width: ceil(size.width) + TermAppearance.scaled(24), height: BrowserHeader.controlHeight)
    }

    override var title: String {
        didSet {
            guard title != oldValue else { return }
            crossFadeNextChange()
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }

    private var fillColor: NSColor {
        if !isEnabled { return TermAppearance.chromeRaised }
        let base: NSColor
        switch style {
        case .primary: base = TermAppearance.accentFill
        case .agent: base = TermAppearance.agent
        case .secondary: base = TermAppearance.chromeRaised
        }
        return isHighlighted ? base.blended(withFraction: 0.2, of: TermAppearance.textPrimary) ?? base : base
    }

    private var textColor: NSColor {
        if !isEnabled { return TermAppearance.textSecondary }
        switch style {
        case .primary: return TermAppearance.onAccent
        case .agent: return TermAppearance.onAgent
        case .secondary: return TermAppearance.textPrimary
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        fillColor.setFill()
        pill.fill()
        if style == .secondary || !isEnabled {
            TermAppearance.border.setStroke()
            pill.lineWidth = 1
            pill.stroke()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: 11), .foregroundColor: textColor]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }

    // 직접 그린 단추라 키보드 포커스 링의 모양도 직접 알려 준다(전체 키보드 접근으로 닿을 때 보인다)
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 브라우저 그림을 그리고 사람 입력을 받는 뷰. 키보드는 macOS 입력기(NSTextInputClient)를 거쳐
/// 확정 글자 → `Input.insertText`(영문 한 글자는 키 이벤트), 조합 중 글자 → `Input.imeSetComposition`,
/// 편집 명령(줄바꿈·지우기·화살표…) → 키 이벤트로 보낸다. 제어가 없으면 받아서 버린다(옆 터미널로 새지 않게).
final class BrowserScreenView: NSView, NSTextInputClient, NSMenuItemValidation {
    weak var pane: BrowserPaneView?
    /// 보기만 한다(모두 보기의 칸): 마우스·키보드를 받지 않는다
    var passive = false
    private var marked = ""
    private var lastMove = Date.distantPast
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true } // 위가 0(페이지 좌표와 같은 방향)

    /// 프레임을 그리는 층. 뷰 자신의 층(AppKit 이 관리 — 기본은 늘려 채움)이 아니라 따로 둔 층에,
    /// 비율을 지킨 자리(ViewportTransform.imageRect — 마우스 좌표 변환과 같은 자리)를 직접 정해 그린다.
    private let imageLayer = CALayer()
    private var imageViewport: CGSize = .zero

    /// AI 커서(abx 가 적은 단계 자리 — AgentCursor): 화살표 + 할 일 이름표. 끝(position)이 가리키는 점.
    private let cursorLayer = CALayer()
    private let arrowLayer = CAShapeLayer()
    private let labelBack = CALayer()
    private let labelText = CATextLayer()
    private var cursorCSS: CGPoint?
    /// 이름표 크기(바탕 포함) — 칸 크기가 바뀌면 같은 크기로 다시 놓는다
    private var labelSize: CGSize = .zero
    private var labelFade: DispatchWorkItem?
    /// 미끄러지는 길이 휘는 쪽(번갈아)
    private var glideSide: CGFloat = 1

    /// AI 가 쓰는 동안의 표시(ego-browser 처럼 화면 전체로): 또렷한 초록 테두리 하나. 번지는 빛·숨 쉬기·떠 있는 알약은 없다 —
    /// 누가 쥐었는지는 머리 줄 알약이 말하고, 화면에는 가만한 테두리만 둔다(제어가 바뀔 때 한 번 서서히 나타나거나 사라진다).
    private let agentFrame = CALayer()
    /// 초록 테두리 바깥의 어두운 1pt 선 — 흰 페이지 위에서도 테두리가 보이게
    private let agentOutline = CALayer()
    private(set) var agentActive = false
    /// macOS "동작 줄이기": 미끄러지기·퍼지는 원·서서히 나타나기 없이
    private var reduceMotion: Bool { Motion.reduced }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contentsGravity = .resize // 자리를 이미 비율대로 정했으니 그 자리에 꼭 맞게
        imageLayer.magnificationFilter = .linear
        bezelLayer.backgroundColor = Self.bezelFill.cgColor
        bezelLayer.borderColor = Self.bezelEdge.cgColor
        bezelLayer.borderWidth = 1
        bezelLayer.isHidden = true
        layer?.addSublayer(bezelLayer)
        layer?.addSublayer(imageLayer)
        setUpCursor()
        setUpAgentMark()
    }

    /// 기기 테두리는 실제 기기처럼 라이트·다크와 상관없이 검다(값은 한 곳에)
    fileprivate static let bezelFill = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1)
    fileprivate static let bezelEdge = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.45, alpha: 1)

    private func setUpAgentMark() {
        agentFrame.borderWidth = 3
        agentFrame.zPosition = 5
        agentFrame.opacity = 0
        agentOutline.borderWidth = 1
        agentOutline.zPosition = 5
        agentOutline.opacity = 0
        layer?.addSublayer(agentOutline)
        layer?.addSublayer(agentFrame)
        refreshAgentColors()
    }

    /// AI 표시(테두리·커서 이름표)의 색: 레이어 색은 값으로 굳으므로 모양(라이트·다크)이 바뀔 때마다 다시 받는다
    private func refreshAgentColors() {
        agentFrame.borderColor = TermAppearance.agent.cg(in: self)
        agentOutline.borderColor = TermAppearance.chrome.cg(in: self)
        labelBack.backgroundColor = TermAppearance.agent.cg(in: self)
        labelText.foregroundColor = TermAppearance.onAgent.cg(in: self)
        // 글자 레이어의 색은 문자열 속성에 값으로 들어 있다 — 새 모양의 색으로 다시 칠한다
        let text = TermAppearance.onAgent.resolved(effectiveAppearance)
        guard let current = labelText.string as? NSAttributedString else { return }
        let recolored = NSMutableAttributedString(attributedString: current)
        recolored.addAttribute(.foregroundColor, value: text, range: NSRange(location: 0, length: recolored.length))
        labelText.string = recolored
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAgentColors()
    }

    /// AI 가 쥐고 있는지(칸이 정한다 — setControl). 제어가 바뀔 때 테두리가 Motion.standard 동안 서서히 나타나거나 사라진다(동작 줄이기면 바로).
    func setAgentActive(_ active: Bool) {
        guard active != agentActive else { return }
        agentActive = active
        if active { placeAgentMark() }
        CATransaction.begin()
        if reduceMotion || window == nil {
            CATransaction.setDisableActions(true)
        } else {
            CATransaction.setAnimationDuration(active ? Motion.standard : Motion.fast)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        agentFrame.opacity = active ? 1 : 0
        agentOutline.opacity = active ? 1 : 0
        CATransaction.commit()
    }

    /// 표시는 페이지 그림 자리(imageRect)를 따라간다
    private func placeAgentMark() {
        let rect = transform(imageViewport).imageRect
        let area = rect.isEmpty ? bounds : rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        agentOutline.frame = area
        agentFrame.frame = area.insetBy(dx: 1, dy: 1)
        // 폰·태블릿 화면이면 테두리도 그 둥근 모서리를 따른다
        let radius = rect.isEmpty ? 0 : imageLayer.cornerRadius
        agentOutline.cornerRadius = radius
        agentFrame.cornerRadius = max(0, radius - 1)
        CATransaction.commit()
    }

    private func setUpCursor() {
        cursorLayer.anchorPoint = .zero
        cursorLayer.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        cursorLayer.opacity = 0
        cursorLayer.zPosition = 10
        // 위가 0인 좌표(이 뷰는 뒤집혀 있다)로 그린 보통 화살표 커서
        let arrow = CGMutablePath()
        arrow.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 17), CGPoint(x: 4.5, y: 13), CGPoint(x: 7.5, y: 20),
                                 CGPoint(x: 10, y: 19), CGPoint(x: 7, y: 12.5), CGPoint(x: 12.5, y: 12.5)])
        arrow.closeSubpath()
        arrowLayer.path = arrow
        arrowLayer.fillColor = NSColor.white.cgColor
        arrowLayer.strokeColor = NSColor.black.cgColor
        arrowLayer.lineWidth = 1.2
        arrowLayer.lineJoin = .round
        arrowLayer.shadowOpacity = 0.35
        arrowLayer.shadowRadius = 2
        arrowLayer.shadowOffset = CGSize(width: 0, height: -1)
        labelBack.cornerRadius = 5
        labelBack.shadowOpacity = 0.3
        labelBack.shadowRadius = 2
        labelText.alignmentMode = .left
        labelText.isWrapped = true // 두 줄까지(넘치는 글은 labelLayout 이 줄인다)
        labelBack.addSublayer(labelText)
        cursorLayer.addSublayer(labelBack)
        cursorLayer.addSublayer(arrowLayer)
        layer?.addSublayer(cursorLayer)
    }

    /// AI 가 이제 하려는 단계: 그 자리로 커서를 옮기고(처음이면 바로 그 자리에) 이름표를 붙인다.
    /// 사람이 마우스를 옮기듯 살짝 휜 길로, 빨리 출발해 천천히 닿는다(시간은 abx 가 거리로 정한 ms — 그만큼 기다렸다 단계를 한다).
    /// 누르는 동작은 닿을 때 화살표가 눌리고 원이 퍼진다(더블클릭은 두 번). 화살표는 AI 가 쥐고 있는 동안 남고(setControl 이 거둔다),
    /// 이름표만 잠시 뒤 걷힌다. 그림이 아직 없어 놓을 자리를 모르면 false
    @discardableResult
    func showCursor(_ cursor: AgentCursor) -> Bool {
        let css = CGPoint(x: cursor.x, y: cursor.y)
        guard let point = transform(imageViewport).viewPoint(css) else { return false }
        let appearing = cursorCSS == nil || cursorLayer.opacity == 0
        // 지금 그려진 자리(미끄러지는 중이면 그 중간)에서 출발한다
        let from = cursorLayer.presentation()?.position ?? cursorLayer.position
        cursorCSS = css
        let scale = window?.backingScaleFactor ?? 2
        let font = TermAppearance.uiTextFont(TermAppearance.scaled(TypeSize.row), weight: .semibold)
        let text = NSAttributedString(string: cursor.label, attributes: [.font: font,
                                                                          .foregroundColor: TermAppearance.onAgent.resolved(effectiveAppearance)])
        let layout = Self.labelLayout(text, maxWidth: max(40, min(TermAppearance.scaled(360), bounds.width - 32)))
        labelSize = layout.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        labelText.string = layout.text
        labelText.contentsScale = scale
        labelText.frame = CGRect(x: 8, y: 4, width: labelSize.width - 16, height: labelSize.height - 8)
        labelBack.opacity = 1
        arrowLayer.contentsScale = scale
        arrowLayer.opacity = cursor.offscreen == true ? 0.6 : 1 // 보이지 않는 곳의 단계: 가장 가까운 자리에서 흐리게
        cursorLayer.removeAnimation(forKey: "glide")
        cursorLayer.position = point
        placeLabel(at: point)
        CATransaction.commit()
        let glide = reduceMotion || appearing ? 0 : min(1, max(0.12, (cursor.ms ?? 250) / 1000))
        let dx = point.x - from.x, dy = point.y - from.y, distance = hypot(dx, dy)
        if glide > 0, distance > 1 {
            // 손목이 그리는 듯 살짝 휜 길: 가운데에서 옆으로 거리의 8%(최대 36pt), 휘는 쪽은 번갈아
            glideSide = -glideSide
            let bend = min(36, distance * 0.08) * glideSide
            let control = CGPoint(x: (from.x + point.x) / 2 - dy / distance * bend, y: (from.y + point.y) / 2 + dx / distance * bend)
            let path = CGMutablePath()
            path.move(to: from)
            path.addQuadCurve(to: point, control: control)
            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = path
            move.duration = glide
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.15, 1.0)
            cursorLayer.add(move, forKey: "glide")
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.15)
        cursorLayer.opacity = 1
        CATransaction.commit()
        if cursor.pressCount > 0, !reduceMotion {
            let arrive = appearing ? 0.1 : distance > 1 ? glide : 0
            for i in 0..<cursor.pressCount { press(after: arrive + Double(i) * 0.14) }
        }
        // 이름표는 단계를 다 보인 뒤 걷힌다(다음 단계가 오면 새 이름표)
        labelFade?.cancel()
        let fade = DispatchWorkItem { [weak self] in
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            self?.labelBack.opacity = 0
            CATransaction.commit()
        }
        labelFade = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + glide + 2.5, execute: fade)
        return true
    }

    /// 이름표 글과 크기(바탕 포함): 두 줄까지 접고, 넘치면 둘째 줄 끝을 "…"로 줄인다. CATextLayer 가 쓰는 CoreText 로 재서
    /// 그릴 때와 같은 폭에서 줄이 나뉜다(CATextLayer 의 줄임은 접힌 글에서 넘치는 줄을 통째로 버려서 직접 줄인다).
    static func labelLayout(_ text: NSAttributedString, maxWidth: CGFloat) -> (text: NSAttributedString, size: CGSize) {
        let attributes = text.length > 0 ? text.attributes(at: 0, effectiveRange: nil) : [:]
        let unbounded = CGFloat.greatestFiniteMagnitude
        // 두 줄 높이: 같은 속성의 두 줄(한글 글꼴로 그려지면 시스템 글꼴보다 줄이 높다)
        let two = CTFramesetterSuggestFrameSizeWithConstraints(
            CTFramesetterCreateWithAttributedString(NSAttributedString(string: "가A\n가A", attributes: attributes)),
            CFRange(location: 0, length: 0), nil, CGSize(width: unbounded, height: unbounded), nil).height
        func fit(_ t: NSAttributedString) -> (size: CGSize, all: Bool) {
            var range = CFRange()
            let size = CTFramesetterSuggestFrameSizeWithConstraints(CTFramesetterCreateWithAttributedString(t), CFRange(location: 0, length: 0), nil,
                                                                    CGSize(width: maxWidth, height: ceil(two) + 1), &range)
            return (size, range.length >= t.length)
        }
        var shown = text
        var measured = fit(text)
        if !measured.all {
            let string = text.string as NSString
            var keep = string.length
            repeat {
                keep -= max(1, keep / 20)
                let cut = string.substring(to: string.rangeOfComposedCharacterSequence(at: max(0, keep)).location)
                shown = NSAttributedString(string: cut.trimmingCharacters(in: .whitespaces) + "…", attributes: attributes)
                measured = fit(shown)
            } while !measured.all && keep > 1
        }
        // 반올림 여유 1pt — 꼭 맞는 폭이면 CATextLayer 가 마지막 글자를 줄인다
        let size = CGSize(width: min(maxWidth, ceil(measured.size.width) + 1) + 16, height: ceil(min(measured.size.height, two)) + 1 + 8)
        return (shown, size)
    }

    /// 이름표 자리: 커서 오른쪽 아래, 칸 끝에 닿으면 왼쪽·위로 뒤집고, 그래도 넘치면 칸 안쪽으로 민다(잘리지 않게)
    private func placeLabel(at point: CGPoint) {
        let w = labelSize.width, h = labelSize.height, pad: CGFloat = 4
        var x = point.x + 14 + w + pad > bounds.maxX ? point.x - w - 4 : point.x + 14
        var y = point.y + 22 + h + pad > bounds.maxY ? point.y - h - 6 : point.y + 22
        x = max(bounds.minX + pad, min(x, bounds.maxX - w - pad))
        y = max(bounds.minY + pad, min(y, bounds.maxY - h - pad))
        labelBack.frame = CGRect(x: x - point.x, y: y - point.y, width: w, height: h)
    }

    /// 누름: 화살표가 잠깐 작아졌다 돌아오고, 끝에서 원이 퍼진다
    private func press(after delay: CFTimeInterval) {
        let squeeze = CAKeyframeAnimation(keyPath: "transform.scale")
        squeeze.values = [1, 0.8, 1]
        squeeze.keyTimes = [0, 0.4, 1]
        squeeze.duration = 0.14
        squeeze.beginTime = CACurrentMediaTime() + delay
        arrowLayer.add(squeeze, forKey: "press-\(delay)")
        pulse(after: delay)
    }

    /// 누를 때 끝에서 퍼지는 원
    private func pulse(after delay: CFTimeInterval) {
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -14, y: -14, width: 28, height: 28), transform: nil)
        ring.fillColor = TermAppearance.agent.withAlphaComponent(0.25).cg(in: self)
        ring.strokeColor = TermAppearance.agent.cg(in: self)
        ring.lineWidth = 2
        ring.opacity = 0
        cursorLayer.insertSublayer(ring, below: arrowLayer)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.3
        grow.toValue = 1.4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.45
        group.beginTime = CACurrentMediaTime() + delay
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(group, forKey: "pulse")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5) { ring.removeFromSuperlayer() }
    }

    func hideCursor(animated: Bool = false) {
        labelFade?.cancel()
        labelFade = nil
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.4) } else { CATransaction.setDisableActions(true) }
        cursorLayer.opacity = 0
        CATransaction.commit()
        cursorCSS = nil
    }

    /// 시험 명령 `browser-cursor`
    var debugCursor: String {
        guard let css = cursorCSS, cursorLayer.opacity > 0 else { return "cursor hidden" }
        return "cursor css=\(Int(css.x)),\(Int(css.y)) at=\(Int(cursorLayer.position.x)),\(Int(cursorLayer.position.y)) label=\((labelText.string as? NSAttributedString)?.string ?? "")"
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 새 프레임(없으면 지움)
    func show(_ image: CGImage?, viewport: CGSize) {
        CATransaction.begin()
        CATransaction.setDisableActions(true) // 프레임마다 서서히 바뀌는 효과 없이
        imageLayer.contents = image
        if viewport != imageViewport {
            imageViewport = viewport
            placeImage()
        }
        CATransaction.commit()
    }

    /// 칸 안 그림 자리(마우스 좌표 변환·커서·AI 표시가 모두 이것을 쓴다 — 기기 테두리 자리를 빼고)
    func transform(_ viewport: CGSize) -> ViewportTransform {
        ViewportTransform(bounds: bounds.size, viewport: viewport, inset: deviceKind != nil ? TermAppearance.scaled(14) : 0)
    }

    /// 폰·태블릿을 흉내 내는 탭("phone"·"tablet"): 둥근 모서리 기기 테두리 안에 그린다. nil = 보통 창(꽉 채움)
    var deviceKind: String? {
        didSet {
            guard deviceKind != oldValue else { return }
            crossFadeNextChange() // 기기 ↔ 보통 창: 테두리와 그림이 서서히 바뀐다(Motion.standard)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeImage()
            CATransaction.commit()
        }
    }
    /// 기기 테두리(그림 뒤의 검은 둥근 판)
    private let bezelLayer = CALayer()

    private func placeImage() {
        let transform = transform(imageViewport)
        let rect = transform.imageRect
        imageLayer.frame = rect
        if let kind = deviceKind, rect.width > 0 {
            let short = min(rect.width, rect.height)
            let radius = kind == "phone" ? short * 0.11 : short * 0.04
            let pad = min(TermAppearance.scaled(12), max(5, short * 0.025))
            imageLayer.cornerRadius = radius
            imageLayer.masksToBounds = true
            bezelLayer.frame = rect.insetBy(dx: -pad, dy: -pad)
            bezelLayer.cornerRadius = radius + pad
            bezelLayer.isHidden = false
        } else {
            imageLayer.cornerRadius = 0
            imageLayer.masksToBounds = false
            bezelLayer.isHidden = true
        }
        // 칸 크기가 바뀌면 커서·AI 표시도 같은 페이지 자리로
        if let css = cursorCSS, let point = transform.viewPoint(css) {
            cursorLayer.removeAnimation(forKey: "glide")
            cursorLayer.position = point
            placeLabel(at: point)
        }
        if agentActive { placeAgentMark() }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeImage()
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { pane?.screenResized() }
    }
    // 창 크기를 끄는 동안은 페이지를 다시 맞추지 않고 끝나면 한 번(BrowserPaneView.setLiveResizing)
    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        pane?.setLiveResizing(true)
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        pane?.setLiveResizing(false)
    }
    override var acceptsFirstResponder: Bool { !passive }
    override func hitTest(_ point: NSPoint) -> NSView? { passive ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard !passive else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    // MARK: 커서 — 화면은 그림이라 페이지가 정한 커서(손가락·I빔…)가 안 보인다. 마우스 밑 요소를 페이지에 물어 맥 커서로 보인다.

    private var pageCursor: PageCursor = .arrow
    private var cursorQueryAt = Date.distantPast
    private var cursorQuerying = false

    private func macCursor(_ cursor: PageCursor) -> NSCursor {
        switch cursor {
        case .arrow: return .arrow
        case .pointer: return .pointingHand
        case .text: return .iBeam
        case .notAllowed: return .operationNotAllowed
        case .openHand: return .openHand
        case .closedHand: return .closedHand
        case .crosshair: return .crosshair
        case .resizeHorizontal: return .resizeLeftRight
        case .resizeVertical: return .resizeUpDown
        }
    }

    private func setPageCursor(_ cursor: PageCursor) {
        guard cursor != pageCursor else { return }
        pageCursor = cursor
        window?.invalidateCursorRects(for: self)
        // 답이 늦게 와 마우스가 이미 나갔으면 지금 커서를 건드리지 않는다
        if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { macCursor(cursor).set() }
    }

    override func resetCursorRects() { if !passive { addCursorRect(bounds, cursor: macCursor(pageCursor)) } }

    /// 마우스를 올려 둔 동안 80ms 에 한 번(앞선 물음이 끝나기 전에는 묻지 않는다 — 입력을 막지 않는다). 못 읽으면 화살표.
    private func queryPageCursor(_ event: NSEvent) {
        guard let pane, let css = pane.cssPoint(convert(event.locationInWindow, from: nil)) else { setPageCursor(.arrow); return }
        let now = Date()
        guard now.timeIntervalSince(cursorQueryAt) > 0.08, !cursorQuerying || now.timeIntervalSince(cursorQueryAt) > 1 else { return }
        cursorQueryAt = now
        cursorQuerying = true
        pane.pageCursor(at: css) { [weak self] cursor in
            self?.cursorQuerying = false
            self?.setPageCursor(cursor ?? .arrow)
        }
    }

    override func mouseExited(with event: NSEvent) { setPageCursor(.arrow) }

    /// 조합 중이던 글자를 잊는다(보는 탭이 바뀔 때·제어를 돌려줄 때·스트림을 멈출 때). 페이지에 남은 것은 그 탭을 떠나기 전에
    /// BrowserFeed 가 그 탭에서 정리한다(BrowserInputGate — 누르던 버튼도)
    func releaseInput() {
        lastCSS = nil
        guard !marked.isEmpty else { return }
        marked = ""
        inputContext?.discardMarkedText()
    }

    // MARK: 마우스

    private func modifiers(_ flags: NSEvent.ModifierFlags) -> BrowserInput.Modifiers {
        var m: BrowserInput.Modifiers = []
        if flags.contains(.option) { m.insert(.alt) }
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.command) { m.insert(.meta) }
        if flags.contains(.shift) { m.insert(.shift) }
        return m
    }

    /// 마지막으로 보낸 페이지 좌표 — 누른 채 그림 밖(여백·칸 밖)에서 떼어도 떼기는 반드시 보낸다
    private var lastCSS: CGPoint?

    private func mouse(_ event: NSEvent, _ kind: BrowserInput.MouseKind, _ button: BrowserInput.Button) {
        guard let pane, pane.acceptsInput else { return }
        let inside = pane.cssPoint(convert(event.locationInWindow, from: nil))
        let dragging = button != .none && kind != .pressed
        guard let point = inside ?? (dragging ? lastCSS : nil) else { return }
        lastCSS = point
        pane.send("Input.dispatchMouseEvent",
                  BrowserInput.mouse(kind, at: point, button: button, clickCount: max(event.clickCount, 1),
                                     modifiers: modifiers(event.modifierFlags)))
    }

    override func mouseDown(with event: NSEvent) {
        pane?.touched()
        window?.makeFirstResponder(self)
        lastClick = convert(event.locationInWindow, from: nil)
        mouse(event, .pressed, .left)
    }
    override func mouseUp(with event: NSEvent) { mouse(event, .released, .left) }
    override func mouseDragged(with event: NSEvent) { mouse(event, .moved, .left) }
    override func rightMouseDown(with event: NSEvent) { pane?.touched(); mouse(event, .pressed, .right) }
    override func rightMouseUp(with event: NSEvent) { mouse(event, .released, .right) }
    override func rightMouseDragged(with event: NSEvent) { mouse(event, .moved, .right) }
    override func otherMouseDown(with event: NSEvent) { pane?.touched(); mouse(event, .pressed, .middle) }
    override func otherMouseUp(with event: NSEvent) { mouse(event, .released, .middle) }

    override func mouseMoved(with event: NSEvent) {
        queryPageCursor(event)
        // 마우스를 올리기만 한 움직임(hover)은 초당 30번까지
        guard Date().timeIntervalSince(lastMove) > 1.0 / 30 else { return }
        lastMove = Date()
        mouse(event, .moved, .none)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let pane, pane.acceptsInput,
              let point = pane.cssPoint(convert(event.locationInWindow, from: nil)) else { return }
        pane.send("Input.dispatchMouseEvent",
                  BrowserInput.wheel(at: point, scrollingDeltaX: event.scrollingDeltaX, scrollingDeltaY: event.scrollingDeltaY,
                                     precise: event.hasPreciseScrollingDeltas, modifiers: modifiers(event.modifierFlags)))
    }

    // MARK: 키보드

    /// 지금 처리 중인 키(입력기 없이 친 글자를 키 이벤트로 보내려고)
    private var currentKey: NSEvent?

    override func keyDown(with event: NSEvent) {
        guard pane?.acceptsInput == true else { return }
        currentKey = event
        defer { currentKey = nil }
        interpretKeyEvents([event])
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        let wasComposing = !marked.isEmpty
        marked = ""
        guard let pane, !text.isEmpty else { return }
        // 조합 없이 친 영문·숫자·기호 한 글자는 keydown·keypress 까지 일어나게 키 이벤트로
        if !wasComposing, let key = currentKey, key.characters == text,
           let events = BrowserInput.character(text, keyCode: key.keyCode, modifiers: modifiers(key.modifierFlags)) {
            events.forEach { pane.send("Input.dispatchKeyEvent", $0) }
        } else {
            pane.send("Input.insertText", ["text": text])
        }
    }

    /// 조합 중 글자 안의 선택(입력기가 정한 것, UTF-16)
    private var markedSelection = NSRange(location: 0, length: 0)

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = text
        markedSelection = selectedRange
        pane?.send("Input.imeSetComposition", [
            "text": text, "selectionStart": selectedRange.location, "selectionEnd": selectedRange.location + selectedRange.length,
        ])
    }

    func unmarkText() {
        // 조합 중이던 글자를 그대로 확정
        guard !marked.isEmpty else { return }
        let text = marked
        marked = ""
        pane?.send("Input.insertText", ["text": text])
    }

    override func doCommand(by selector: Selector) {
        guard let pane, let (key, mods, commands) = BrowserInput.command(selector: NSStringFromSelector(selector)) else { return }
        // 실제로 누른 수정 키를 지킨다(⇧⏎ 줄바꿈이 그냥 ⏎ 전송이 되지 않게)
        let pressed = currentKey.map { modifiers($0.modifierFlags) } ?? []
        BrowserInput.press(key, modifiers: mods.union(pressed), commands: commands).forEach { pane.send("Input.dispatchKeyEvent", $0) }
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { marked.isEmpty ? NSRange(location: 0, length: 0) : markedSelection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// 입력기 후보 창 자리: 마지막으로 누른 곳 근처(페이지의 실제 커서 자리는 아직 모른다)
    private var lastClick: NSPoint?
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let local = lastClick ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let rect = NSRect(x: local.x, y: local.y, width: 1, height: 18)
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }

    // MARK: 편집 메뉴(⌘A ⌘C ⌘X ⌘V ⌘Z)

    @objc override func selectAll(_ sender: Any?) { shortcut("selectAll") }
    @objc func undo(_ sender: Any?) { shortcut("undo") }
    @objc func redo(_ sender: Any?) { shortcut("redo") }
    @objc func copy(_ sender: Any?) { pane?.copySelection() }
    @objc func cut(_ sender: Any?) { pane?.copySelection(cut: true) }
    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        pane?.send("Input.insertText", ["text": text])
    }

    private func shortcut(_ command: String) {
        BrowserInput.shortcut(command)?.forEach { pane?.send("Input.dispatchKeyEvent", $0) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(selectAll(_:)), #selector(undo(_:)), #selector(redo(_:)), #selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:)):
            return pane?.acceptsInput == true
        default:
            return true
        }
    }
}

/// 칸에 보일 것(크게 보기): 어느 브라우저의 어느 탭인지
struct BrowserShown: Equatable {
    var tab: BrowserOverview.TabRef
    /// 그 탭의 작업(사람의 탭이면 nil)
    var task: BrowserOverview.TaskRef?
    /// 그 탭이 닫혔다 — 마지막 그림만 남는다
    var closed = false
    /// 에이전트가 지금 이 탭에서 일한다
    var agentHere = false
}

/// 브라우저 하나와의 연결(`BrowserFeed` 의 queue 에서만 다룬다). CDP 연결은 브라우저마다 하나, 그 위에 그리는 탭마다 `ScreencastStream` 하나.
private final class BrowserLink {
    /// 추가 브라우저 id(기본 브라우저는 nil)
    let id: String?
    let session: AbxSession
    var name: String?
    var status: AbxStatus
    var dones: [String: AbxDone] = [:]

    var client: CDPClient?
    var url: String?
    var connecting = false
    /// 붙는 중에 끊기·멈춤이 오면 늦게 열린 연결을 버리려는 세대 번호
    var generation = 0
    /// 브라우저가 연 페이지들 — 사람이 연 탭도 abx 를 거치지 않고 바로 알고, 끊은 뒤에도 마지막으로 안 것을 기억한다
    var pages = BrowserPages()
    /// 그리는 탭마다 하나. 안 보게 된 것도 잠깐(대화상자가 떠 있으면 닫힐 때까지) 둔다
    var streams: [String: ScreencastStream] = [:] { didSet { router.set(Array(streams.values)) } }
    /// 안 보게 된 탭 → 그때
    var leaving: [String: Date] = [:]
    /// 붙기가 끝난 탭
    var attached: Set<String> = []
    let router = StreamRouter()
    let inset = WindowInset()
    /// 마지막으로 쓴 watch 파일 내용(같으면 다시 쓰지 않는다 — 상태 폴더를 보고 있어 쓰면 다시 읽게 된다)
    var lastWatch: Data?

    init(id: String?, session: AbxSession, status: AbxStatus) {
        self.id = id
        self.session = session
        self.status = status
    }

    func hasPage(_ target: String) -> Bool { pages.list(status).contains { $0.targetId == target } }

    var hasPendingDialogs: Bool { streams.values.contains(where: \.hasPendingDialogs) }

    /// 규칙(`BrowserOverview`)에 넘길 지금
    var browser: BrowserOverview.Browser {
        BrowserOverview.Browser(id: id, name: name, status: status, dones: dones, pages: pages.open(status),
                                unresponsive: Set(streams.filter { $0.value.isUnresponsive }.keys),
                                dialogs: Set(streams.filter { $0.value.currentDialog != nil }.keys))
    }
}

/// CDP 알림을 그 연결의 스트림들에 넘긴다(알림은 통신 스레드에서 온다)
private final class StreamRouter {
    private let lock = NSLock()
    private var streams: [ScreencastStream] = []
    func set(_ new: [ScreencastStream]) { lock.lock(); streams = new; lock.unlock() }
    /// 어느 스트림의 것이면 true
    func handle(_ event: CDPEvent) -> Bool {
        lock.lock(); let list = streams; lock.unlock()
        return list.contains { $0.handle(event) }
    }
}

/// 화면 하나의 모든 브라우저(기본 + 추가)를 지켜보며 그림을 받아 온다(백그라운드).
/// - abx 상태는 abx 폴더가 바뀔 때와 몇 초마다 파일로 다시 읽는다(브라우저를 띄우지 않는다).
/// - 무엇을 보일지(모두 보기·크게 보기·어느 탭)는 `BrowserOverview` 가 정하고, 여기는 그대로 잇고 끊는다:
///   보이는 브라우저마다 CDP 연결 하나, 그리는 탭마다 스트림 하나. 격자는 작은 그림으로 받고 브라우저 창 크기를 바꾸지 않는다.
/// - 프레임은 백그라운드에서 풀고, 밀리면 탭마다 최신 것만 그린다.
final class BrowserFeed {
    enum State {
        case waiting(String)
        /// `abx rest` 로 쉬는 중(꺼져 있고 탭을 남겼다), 띄울 때 창 없이인지
        case resting(AbxStatus.Resting, headless: Bool)
        /// 크게 보는 브라우저의 상태와 보는 탭
        case live(AbxStatus, BrowserShown?)
    }

    /// 배치가 바뀜(모두 보기·크게 보기, 칸들) — 다른 알림보다 먼저 온다
    var onLayout: ((BrowserOverview.Layout) -> Void)?
    /// 크게 보기에서만
    var onState: ((State) -> Void)?
    /// 그림, 그 프레임의 페이지 크기(CSS 픽셀), 그 그림을 보낸 탭
    var onImage: ((CGImage, CGSize, String) -> Void)?
    /// 보고 있는 탭의 주소·제목이 바뀜
    var onPage: ((String, String) -> Void)?
    /// 칸 위 탭 칩(크게 보는 브라우저의 탭들)과, 사람이 고른 탭을 보고 있는지(작업을 따라가지 않음)
    var onTabs: (([BrowserTabs.Chip], Bool) -> Void)?
    /// AI 커서(abx 가 단계 직전에 적은 자리) — 그리고 있는 탭의 것만
    var onCursor: ((AgentCursor) -> Void)?
    /// 보는 탭을 막은 것: 대화상자(nil = 없음), 응답 없는 탭 — 메인 스레드에서
    var onNotice: ((PageDialog?, String?) -> Void)?
    /// 답하지 않은 대화상자가 있는 탭(브라우저 id → targetId)이 바뀜
    var onDialogs: (([String?: Set<String>]) -> Void)?
    private var lastDialogs: [String?: Set<String>] = [:]
    /// 고른 것이나 고른 쪽이 바뀜
    var onPick: ((BrowserPick) -> Void)?

    private let session: AbxSession
    private let queue = DispatchQueue(label: "agentdeck.browser.feed")
    private let decodeQueue = DispatchQueue(label: "agentdeck.browser.decode", qos: .userInitiated)
    private var runner: AbxRunner?
    /// 기본 브라우저 먼저, 그다음 추가 브라우저
    private var links: [BrowserLink] = []
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private var timer: DispatchSourceTimer?
    private var pendingRefresh = false
    private var pendingUpdate = false
    private var frames: [String: LatestFrameQueue<ScreencastFrame>] = [:]
    private var stopped = false
    /// 칸이 안 보임(창이 가려짐·닫힘, 도크가 접힘): 스트림·감시를 멈추되 고른 것·크기 기록 등은 들고 있다(다시 보이면 이어서)
    private var paused = false
    /// 상태를 한 번은 읽었다(읽기 전에 고른 것은 아직 없는 작업이라고 버리지 않는다)
    private var loaded = false
    /// 세션 창 안(도크)에서 보는 중 — "칸에 맞춤"이면 페이지는 고정 크기(BrowserViewOptions.pageSize(for:docked:))
    private var docked = false
    private var halted: Bool { stopped || paused }

    // 무엇을 보일지
    private var overview = BrowserOverview()
    /// 사람이나 앱이 고른 것. 규칙이 돌려준 값(`Layout.choice`)을 늘 다시 넣는다(`reflect`)
    private var pick = BrowserPick() {
        didSet {
            guard pick != oldValue else { return }
            let pick = pick
            DispatchQueue.main.async { [weak self] in self?.onPick?(pick) }
        }
    }
    private var layout: BrowserOverview.Layout?
    /// 크게 보기에서 보이는 탭(격자면 nil)
    private var shown: BrowserShown?
    /// 크게 보기에서 보는 브라우저
    private var shownBrowser: String?
    /// 격자의 너비와 스크롤에서 보이는 칸(nil = 모두) — 화면이 알려 준다
    private var gridWidth: Double = 0
    private var onScreen: Set<BrowserOverview.TaskRef>?
    /// 지금 그리는 탭(TabRef)과 그 설정
    private var wanted: [BrowserOverview.TabRef: ScreencastSettings] = [:]

    // 사람의 조작
    /// 입력을 보는 탭에만 보내고, 떠나기 전에 정리한다
    private lazy var gate = BrowserInputGate(
        control: { [unowned self] tab in releasing.contains(tab.targetId) ? .agent : control(of: tab) },
        post: { [unowned self] tab, method, params in link(tab.browser)?.streams[tab.targetId]?.post(method, params) })
    /// 사람이 쥔 탭에서 연 새 탭 — 그 탭을 보이고 제어도 함께 가져온다. 닫히면 연 탭으로 돌아온다
    private var popups = BrowserPopups()
    /// 제어를 가져오는 중인 새 탭(그동안은 연 탭을 쥔 것으로 규칙에 알린다)
    private var taking: Set<BrowserOverview.TabRef> = []
    /// 사람이 "제어 가져오기"를 눌러 abx 가 넘기는 중인 탭
    private var requesting: Set<BrowserOverview.TabRef> = []
    /// 그렇게 함께 쥔 탭들(돌려줄 때 함께)
    private var takenTogether: Set<BrowserOverview.TabRef> = []
    /// 돌려주는 중인 탭(abx resume 을 보냄)
    private var releasing: Set<String> = []

    /// 브라우저 페이지 크기(칸 크기에서 `BrowserViewOptions.pageSize`)와 그 바탕인 칸 크기
    private var size: CGSize?
    private var paneSize: CGSize?
    /// 선명도·데스크톱 유지(설정 창에서 바꾸면 알림으로 받는다)
    private var options = BrowserViewSettings.shared.options
    private var optionsObserver: NSObjectProtocol?
    /// 탭마다 마지막으로 보낸 AI 커서
    private var lastCursor: [String: Int] = [:]
    private var lastPage: (target: String, url: String, title: String)?

    init(owner: String) {
        session = .pane(owner)
        optionsObserver = NotificationCenter.default.addObserver(forName: BrowserViewSettings.changed, object: nil, queue: nil) {
            [weak self] note in
            guard let options = note.object as? BrowserViewOptions else { return }
            self?.queue.async { self?.apply(options) }
        }
    }

    /// 설정이 바뀜: 선명도는 그림만 다시 받아 바로, 해상도·데스크톱 유지는 크기를 다시 맞춰 바로 반영
    private func apply(_ new: BrowserViewOptions) {
        guard !stopped, new != options else { return }
        let old = options
        options = new
        if let paneSize, new.pageSize(for: paneSize, docked: docked) != old.pageSize(for: paneSize, docked: docked) {
            size = new.pageSize(for: paneSize, docked: docked)
            applySize()
        }
        if new.screencast != old.screencast { update() }
    }

    /// `pick`: 스트림이 없는 동안 고른 것
    func start(pick: BrowserPick) {
        queue.async { [self] in
            self.pick = pick
            guard locateRunner(), !paused else { return }
            startTimer()
        }
    }

    /// abx 를 찾는다(못 찾으면 안내) — 처음 띄울 때, 그리고 못 찾았던 칸이 다시 보일 때(그사이 설치했을 수 있다)
    private func locateRunner() -> Bool {
        if runner == nil {
            runner = AbxRunner.locate(bundleHelpers: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers"))
        }
        guard runner != nil else {
            publish(.waiting("abx를 찾지 못했습니다 — abx를 설치하거나 AGENTDECK_ABX로 경로를 알려 주세요"))
            return false
        }
        return true
    }

    private func startTimer() {
        // 폴더가 아직 없을 수 있어(브라우저를 처음 쓰기 전) 몇 초마다도 읽는다
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 3)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        self.timer = timer
    }

    /// 칸이 안 보이게 됐다: 스트림·감시를 멈춘다. 사람이 보던 탭 표시(watch 파일)는 지운다 — 보는 사람이 없으니
    /// abx 가 커서를 적고 기다리거나 그 탭을 남길 까닭이 없다. 고른 것·크기 기록은 들고 있다가 resume 에서 이어 간다.
    /// 답하지 않은 대화상자가 있는 브라우저의 연결은 끊지 않고 그림만 멈춘다(끊으면 그 대화상자에 아무도 답할 수 없다).
    func pause() {
        queue.async { [self] in
            guard !stopped, !paused else { return }
            gate.release()
            paused = true
            timer?.cancel()
            timer = nil
            watchers.values.forEach { $0.cancel() }
            watchers = [:]
            frames = [:]
            for link in links {
                clearWatch(link)
                guard link.hasPendingDialogs else { disconnect(link); continue }
                for (target, stream) in link.streams {
                    link.leaving[target] = Date()
                    stream.suspendFrames()
                }
            }
        }
    }

    /// 다시 보인다: 상태를 읽고 다시 붙는다(watch 파일도 다시 쓴다)
    func resume() {
        queue.async { [self] in
            guard !stopped, paused else { return }
            paused = false
            guard locateRunner() else { return }
            startTimer()
            queue.asyncAfter(deadline: .now() + Self.grace) { [weak self] in self?.sweep() } // 멈출 때 남겨 둔 연결 중 다시 쓰지 않는 것
        }
    }

    /// 세션 창 안(도크)으로 옮겼거나 창으로 돌아왔다: 페이지 크기 규칙이 바뀐다. 사람이 보는 곳을 옮긴 것이라
    /// 처음 보는 것처럼 AI 차례여도 한 번은 바로 맞춘다(writer 자리를 잡아 AI 명령 도중엔 아님) — 옮긴 곳에 빈 띠가 남지 않게.
    func setDocked(_ value: Bool) {
        queue.async { [self] in
            guard docked != value else { return }
            docked = value
            sizedFor.removeAll()
            if let paneSize {
                size = options.pageSize(for: paneSize, docked: docked)
                applySize()
            }
        }
    }

    /// 메인 스레드에서 부른다. 알림을 바로 끊고(늦게 온 상태·프레임은 버림), 정리는 뒤에서.
    func stop() {
        onLayout = nil
        onState = nil
        onImage = nil
        onPage = nil
        onTabs = nil
        onCursor = nil
        onNotice = nil
        onDialogs = nil
        onPick = nil
        if let optionsObserver { NotificationCenter.default.removeObserver(optionsObserver) }
        queue.async { [self] in
            gate.release()
            stopped = true
            timer?.cancel()
            watchers.values.forEach { $0.cancel() }
            watchers = [:]
            for link in links {
                clearWatch(link) // 칸이 닫히면 사람이 보던 탭도 없다
                disconnect(link)
            }
        }
    }

    // MARK: - 상태

    private func publish(_ state: State) {
        DispatchQueue.main.async { [weak self] in self?.onState?(state) }
    }

    /// 폴더 변경(파일 생김·지움·이름 바꿈)이 몰려 오면 한 번만 읽는다
    private func scheduleRefresh(after delay: TimeInterval = 0.15) {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pendingRefresh = false
            self?.refresh()
        }
    }

    /// 아직 없는 폴더는 생겼는지 볼 때마다 다시 건다
    private func watchNewDirs() {
        let dirs = Set([session.socketDir, session.stateDir] + links.map(\.session.profileDir))
        for gone in watchers.keys where !dirs.contains(gone) { watchers.removeValue(forKey: gone)?.cancel() }
        for dir in dirs where watchers[dir] == nil {
            let fd = Darwin.open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
            source.setEventHandler { [weak self, weak source] in
                // 폴더가 지워지거나 옮겨지면 다음에 다시 건다
                if let source, !source.data.isDisjoint(with: [.delete, .rename]) { self?.watchers.removeValue(forKey: dir)?.cancel() }
                self?.scheduleRefresh()
            }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            watchers[dir] = source
        }
    }

    private func link(_ id: String?) -> BrowserLink? { links.first { $0.id == id } }

    private func refresh() {
        guard !halted, runner != nil else { return }
        // 상태는 abx 를 띄우지 않고 파일로 읽는다(AbxStateReader — abx status --json 과 같은 규칙)
        let reader = AbxStateReader()
        let extras = reader.browsers(session)
        let entries: [(id: String?, name: String?, session: AbxSession)] = [(nil, nil, session)] + extras.map { ($0.id, $0.name, $0.session) }
        for gone in links where !entries.contains(where: { $0.id == gone.id && $0.session == gone.session }) {
            clearWatch(gone)
            disconnect(gone)
        }
        links = entries.map { entry in
            let status = reader.status(entry.session)
            let link = links.first { $0.id == entry.id && $0.session == entry.session } ?? BrowserLink(id: entry.id, session: entry.session, status: status)
            link.name = entry.name
            link.status = status
            link.dones = reader.dones(entry.session)
            // 꺼졌거나 다시 떠서 주소가 바뀌었다
            if link.url != nil, !status.running || status.cdpUrl != link.url { disconnect(link) }
            return link
        }
        watchNewDirs()
        loaded = true
        update()
    }

    private func scheduleUpdate() {
        guard !pendingUpdate else { return }
        pendingUpdate = true
        queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.pendingUpdate = false
            self?.update()
        }
    }

    private func control(of tab: BrowserOverview.TabRef) -> AbxStatus.Control? { link(tab.browser)?.status.control(of: tab.targetId) }

    private func held(_ tab: BrowserOverview.TabRef) -> Bool {
        [.user, .switching].contains(control(of: tab)) && link(tab.browser)?.hasPage(tab.targetId) == true
    }

    /// 지금 무엇을 보일지 정하고(`BrowserOverview`), 그대로 잇고 끊고, 화면에 알린다
    private func update() {
        guard !halted, loaded else { return }
        let wasShown = shown?.tab

        // 사람이 연 새 탭이 닫혔으면 그 탭을 연 탭과 고정으로 돌아간다
        func isOpen(_ tab: BrowserOverview.TabRef) -> Bool { link(tab.browser)?.hasPage(tab.targetId) == true }
        taking = taking.filter(isOpen)
        takenTogether = takenTogether.filter { held($0) || taking.contains($0) }
        let back = popups.settle(pick: &pick, isOpen: isOpen, isHeld: { held($0) || taking.contains($0) })
        var showing = popups.current ?? back ?? shown.flatMap { $0.closed ? nil : $0.tab }
        while let tab = showing, taking.contains(tab), let opener = popups.opener(of: tab) { showing = opener }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // 가져오기를 부르고 abx 가 그것을 적기까지도 이미 사람이 쥔 탭이다: 그 틈에 다른 작업이 화면을 바꾸지 않게
        let browsers = links.map { link in
            var browser = link.browser
            for tab in requesting where tab.browser == browser.id && browser.status.handoff(of: tab.targetId) == nil {
                browser.status.handoffs = (browser.status.handoffs ?? []) + [AbxHandoff(targetId: tab.targetId, by: .user, state: .requested)]
            }
            return browser
        }
        func arrange() -> BrowserOverview.Layout {
            let layout = overview.update(browsers, choice: pick.choice, now: now, width: gridWidth,
                                         spacing: Double(BrowserOverviewView.spacing), onScreen: onScreen, showing: showing)
            pick.reflect(layout.choice) // 반드시 되넣는다: 옛 고름을 다시 넣으면 방금 고른 것으로 보아 쥔 화면이 바뀐다
            return layout
        }
        var layout = arrange()
        if pick.settle(holding: BrowserPick.holding(browsers, showing: showing), layout: layout) { layout = arrange() } // 에이전트가 남긴 결과
        self.layout = layout

        // 다른 알림보다 먼저: 격자인지 크게 보기인지 알아야 뒤의 카드·그림·상태를 제자리에 보인다
        DispatchQueue.main.async { [weak self, layout] in self?.onLayout?(layout) }
        let next = layout.mode == .single ? single(layout, now: now) : nil
        // 보는 탭이 바뀌기 전에: 떠나는 탭에서 누르던 버튼·조합 중 글자를 그 탭에서 정리한다
        gate.look(at: next.flatMap { $0.closed ? nil : $0.tab })
        shown = next
        switch layout.mode {
        case .grid:
            wanted = Dictionary(layout.stream.map { ($0, .overview) }, uniquingKeysWith: { a, _ in a })
        case .single:
            shownBrowser = shown?.tab.browser ?? shownBrowser
            wanted = shown.map { $0.closed ? [:] : [$0.tab: options.screencast] } ?? [:]
        }
        reconcile()

        if shown?.tab != wasShown {
            publishNotice()
            applySize() // 이미 붙어 있던 탭(격자에서 받던 것)이면 바로, 아니면 붙은 뒤에(open)
        }
        if let tab = shown?.tab, let control = control(of: tab) {
            // AI 가 쥐고 있는 동안 미뤄 둔 크기 맞추기를 이제 한다
            if let last = lastControl, last.target == tab.targetId, last.control == .agent || last.control == .switching,
               control == .user || control == .idle { applySize() }
            // 보는 탭이 기기에서 보통 창으로 돌아왔다: 그동안 맞추지 않은 창을 칸에 맞춘다
            let emulated = link(tab.browser)?.status.device(of: tab.targetId) != nil
            if lastEmulated == tab.targetId, !emulated { sizedFor[tab.targetId] = nil; applySize() }
            lastEmulated = emulated ? tab.targetId : nil
            lastControl = (tab.targetId, control)
        } else {
            lastControl = nil
            lastEmulated = nil
        }

        writeWatches(layout)
        if layout.mode == .single {
            publishTabs()
            publishPage()
            publishState()
        } else {
            lastPage = nil
        }
        publishCursors()
        publishDialogs()
        // "끝남" 칸은 5초 뒤 사라진다 — 다음 주기를 기다리지 않는다
        if layout.cards.contains(where: { $0.state == .finished }) { scheduleRefresh(after: 1) }
    }

    /// 마지막으로 본 보는 탭의 제어(바뀐 순간을 알려고)·기기를 흉내 내던 보는 탭
    private var lastControl: (target: String, control: AbxStatus.Control)?
    private var lastEmulated: String?

    /// 크게 보기에서 보일 탭: 사람이 쥔 탭에서 연 새 탭 > 규칙이 정한 것 > (정한 것이 없으면) 하던 대로 — 에이전트의 활성 탭
    private func single(_ layout: BrowserOverview.Layout, now: Int64) -> BrowserShown? {
        func make(_ tab: BrowserOverview.TabRef, task: String?, closed: Bool = false) -> BrowserShown {
            let status = link(tab.browser)?.status
            let key = status?.tabs.first { $0.targetId == tab.targetId }?.taskKey ?? task
            let here = status?.tasks(at: now).contains { $0.working && $0.currentTab?.targetId == tab.targetId } ?? false
            return BrowserShown(tab: tab, task: key.map { .init(browser: tab.browser, task: $0) }, closed: closed, agentHere: here && !closed)
        }
        if let popup = popups.current { return make(popup, task: nil) }
        if let focus = layout.focus {
            shownBrowser = focus.browser
            guard let link = link(focus.browser), link.status.running else { return nil }
            if let target = focus.targetId {
                return make(.init(browser: focus.browser, targetId: target), task: focus.task, closed: !link.hasPage(target))
            }
        } else if link(shownBrowser)?.status.running != true {
            // 보던 브라우저가 꺼졌다: 기본 브라우저, 그것도 꺼져 있으면 떠 있는 추가 브라우저
            shownBrowser = (links.first { $0.status.running })?.id
        }
        guard let link = link(shownBrowser), link.status.running else { return nil }
        let open = link.pages.list(link.status).filter { !Self.internalPage($0.url) }.map(\.targetId)
        // 오래된 기록(이미 닫힌 탭) 때문에 보던 화면을 떼었다 붙였다 하지 않게 고른다(ScreencastStream.choose)
        let current = shown.flatMap { $0.tab.browser == link.id ? $0.tab.targetId : nil }
        return ScreencastStream.choose(wanted: link.status.activeTab?.targetId, current: current, open: open)
            .map { make(.init(browser: link.id, targetId: $0), task: nil) }
    }

    /// Chrome 내부 페이지(chrome://newtab 등)는 보여 줄 탭이 아니다(abx 도 탭으로 치지 않는다)
    private static func internalPage(_ url: String) -> Bool { url.hasPrefix("chrome") || url.hasPrefix("devtools://") }

    private func publishState() {
        guard let link = link(shownBrowser) ?? links.first else { return }
        let status = link.status
        if status.running {
            publish(.live(status, shown))
        } else if let rest = status.resting {
            publish(.resting(rest, headless: status.headless ?? true))
        } else {
            publish(.waiting("에이전트가 아직 브라우저를 쓰지 않았습니다\n(이 세션의 claude·codex가 abx를 쓰면 여기에 보입니다)"))
        }
    }

    /// abx 가 새 커서를 적었으면(그리고 있는 탭의 것, 방금 것) 칸에 보낸다
    private func publishCursors() {
        for tab in wanted.keys {
            // 지금 그림이 나오는 탭일 때만 — 아직 붙는 중이면 다음에 다시 본다(3초 안)
            guard let link = link(tab.browser), link.attached.contains(tab.targetId),
                  let cursor = AgentCursor.read(link.session, targetId: tab.targetId), cursor.seq != lastCursor[tab.targetId],
                  Date().timeIntervalSince1970 * 1000 - cursor.t < 3000 else { continue }
            lastCursor[tab.targetId] = cursor.seq
            DispatchQueue.main.async { [weak self] in self?.onCursor?(cursor) }
        }
    }

    // MARK: - 고르기

    /// 사람이 골랐다: 작업(그 작업을 따라간다)·탭(그 탭에 고정)·모두 보기
    func choose(_ choice: BrowserOverview.Choice) {
        queue.async { [self] in
            pick.choose(choice)
            popups.clear()
            update()
        }
    }

    /// 에이전트가 남긴 결과 탭: 사람이 고른 것이나 쥔 탭이 없으면 보인다(update — 화면이 가려져 있으면 다시 보일 때)
    func offer(_ tab: BrowserOverview.TabRef) {
        queue.async { [self] in
            pick.offer(tab)
            update()
        }
    }

    /// 새 작업이 시작됐다
    func runStarted() {
        queue.async { [self] in
            pick.runStarted(holding: BrowserPick.holding(links.map(\.browser), showing: shown?.tab))
            update()
        }
    }

    /// 사람이 칸 안을 눌렀다
    func touch() { queue.async { [self] in pick.touch() } }

    /// 탭 칩을 눌렀다: 크게 보는 브라우저의 그 탭에 고정
    func watch(_ target: String) {
        queue.async { [self] in
            pick.choose(.tab(.init(browser: shownBrowser, targetId: target)))
            popups.clear()
            update()
        }
    }

    /// "에이전트 따라가기": 보던 탭의 작업을 따라간다(사람의 탭이었으면 저절로 정하게)
    func follow() {
        queue.async { [self] in
            pick.choose(shown?.task.map { .task($0) } ?? .automatic)
            popups.clear()
            update()
        }
    }

    /// 격자의 너비·보이는 칸이 바뀜
    func setGrid(width: Double, onScreen: Set<BrowserOverview.TaskRef>?) {
        queue.async { [self] in
            guard gridWidth != width || self.onScreen != onScreen else { return }
            gridWidth = width
            self.onScreen = onScreen
            if layout?.mode == .grid { update() }
        }
    }

    // MARK: - 탭 칩

    /// 칩 메뉴의 "탭 닫기"(사람이 닫는다 — 누가 연 탭이든)
    func closeTab(_ target: String) {
        queue.async { [self] in
            (links.first { $0.pages.pages.contains { $0.targetId == target } })?.client?.post("Target.closeTarget", ["targetId": target])
        }
    }

    /// 카드에 보인 대화상자(그 탭)에 답한다 — 그새 보는 탭이 바뀌어도 그 탭의 것에만.
    /// 페이지 입력과 같은 규칙: 사람이 그 탭의 제어를 가진 동안만(그새 에이전트에게 넘어갔으면 늦은 클릭은 버린다)
    /// `unsent`: 보내지 못했을 때 메인 스레드에서 부른다
    func answerDialog(_ dialog: PageDialog, accept: Bool, text: String?, unsent: @escaping () -> Void) {
        queue.async { [self] in
            guard let link = links.first(where: { $0.streams[dialog.targetId] != nil }), let stream = link.streams[dialog.targetId],
                  link.status.control(of: dialog.targetId) == .user, !releasing.contains(dialog.targetId) else {
                DispatchQueue.main.async(execute: unsent)
                return
            }
            Task {
                if await !stream.answerDialog(target: dialog.targetId, dialogId: dialog.id, accept: accept, text: text) {
                    DispatchQueue.main.async(execute: unsent)
                }
            }
        }
    }

    /// 응답 없는 탭 카드의 새로고침 — 카드의 그 탭이 아직 보는 탭일 때만. 답할 곳 없는 대화상자는 취소로 닫힌다
    func reloadTab(_ target: String) {
        queue.async { [self] in
            guard let stream, stream.currentTarget == target else { return }
            Task { await stream.reload(target: target) }
        }
    }

    /// 주소는 about:blank 인데 내용이 있는 탭: 다른 탭을 볼 때도 칩으로 남는다(돌아가거나 닫을 수 있게)
    private var populatedBlanks: Set<String> = []

    func keepBlank(_ target: String) {
        queue.async { [weak self] in
            guard let self, self.populatedBlanks.insert(target).inserted else { return }
            self.publishTabs()
        }
    }

    private func chips(of link: BrowserLink) -> [BrowserTabs.Chip] {
        let target = shown.flatMap { $0.tab.browser == link.id ? $0.tab.targetId : nil }
        var chips = BrowserTabs.chips(pages: link.pages.list(link.status), tabs: link.status.tabs, shown: target, keep: populatedBlanks, devices: link.status.devices)
        // 초록 점은 작업마다 그 작업의 현재 탭에(엔진의 활성 탭은 마지막에 명령한 작업 하나의 것이다). 예전 abx 는 활성 탭
        if link.status.tabs.contains(where: { $0.current != nil }) {
            let current = Set(link.status.tabs.filter { $0.current == true }.map(\.targetId))
            for i in chips.indices { chips[i].agentHere = current.contains(chips[i].targetId) }
        }
        return chips
    }

    private var pinned: Bool { pick.pinned }

    private func publishTabs() {
        guard layout?.mode == .single, let link = link(shownBrowser) else { return }
        let chips = link.status.running ? chips(of: link) : [], pinned = pinned
        DispatchQueue.main.async { [weak self] in self?.onTabs?(chips, pinned) }
    }

    /// 보는 탭의 주소·제목(브라우저가 아는 것이 abx 의 기록보다 새것)
    private func publishPage() {
        guard let tab = shown?.tab, let page = link(tab.browser)?.pages.pages.first(where: { $0.targetId == tab.targetId }) else { return }
        if let last = lastPage, last == (page.targetId, page.url, page.title) { return }
        lastPage = (page.targetId, page.url, page.title)
        DispatchQueue.main.async { [weak self] in self?.onPage?(page.url, page.title) }
    }

    private func publishNotice() {
        let dialog = stream?.currentDialog
        let hung = stream?.isUnresponsive == true ? shown?.tab.targetId : nil
        DispatchQueue.main.async { [weak self] in self?.onNotice?(dialog, hung) }
    }

    private func publishDialogs() {
        var dialogs: [String?: Set<String>] = [:]
        for link in links { let open = link.browser.dialogs; if !open.isEmpty { dialogs[link.id] = open } }
        guard dialogs != lastDialogs else { return }
        lastDialogs = dialogs
        DispatchQueue.main.async { [weak self] in self?.onDialogs?(dialogs) }
    }

    // MARK: - watch 파일

    /// abx 에 알린다: 사람이 보는 탭과 고정했는지·따라가는 작업, 모두 보기면 그리는 탭들(브라우저마다)
    private func writeWatches(_ layout: BrowserOverview.Layout) {
        for link in links {
            guard link.status.running else { clearWatch(link); continue }
            let watch: AbxWatch
            if layout.mode == .single, let shown, shown.tab.browser == link.id, shown.tab.targetId != layout.focus?.targetId {
                // 규칙이 정하지 않고 화면이 고른 탭
                watch = AbxWatch(targetId: shown.tab.targetId, pinned: pinned, space: pinned ? nil : shown.task?.task)
            } else {
                watch = layout.watch(browser: link.id) ?? AbxWatch(targetId: "", pinned: false)
            }
            let data = watch.data()
            guard data != link.lastWatch else { continue }
            link.lastWatch = data
            let file = AbxWatch.file(link.session)
            let tmp = file.appendingPathExtension(UUID().uuidString)
            if (try? data.write(to: tmp)) != nil, rename(tmp.path, file.path) != 0 { try? FileManager.default.removeItem(at: tmp) }
        }
    }

    private func clearWatch(_ link: BrowserLink) {
        if link.lastWatch != nil { try? FileManager.default.removeItem(at: AbxWatch.file(link.session)) }
        link.lastWatch = nil
    }

    // MARK: - CDP

    /// 보는 탭의 스트림
    private var stream: ScreencastStream? {
        guard let shown, !shown.closed else { return nil }
        return link(shown.tab.browser)?.streams[shown.tab.targetId]
    }

    /// 안 보게 된 탭의 연결을 떼기 전에 기다리는 시간 — 곧 돌아오면 그대로 쓰고, 그사이 대화상자가 뜨면 떼지 않는다
    private static let grace: TimeInterval = 2

    /// `wanted` 대로 잇고 끊는다
    private func reconcile() {
        for link in links {
            let targets = Dictionary(uniqueKeysWithValues: wanted.filter { $0.key.browser == link.id }.map { ($0.key.targetId, $0.value) })
            for (target, stream) in link.streams where targets[target] == nil && link.leaving[target] == nil {
                link.leaving[target] = Date()
                stream.suspendFrames()
                frames[target] = nil
                queue.asyncAfter(deadline: .now() + Self.grace + 0.05) { [weak self] in self?.sweep() }
            }
            guard link.client != nil else {
                if needed(link) { connect(link) }
                continue
            }
            for (target, settings) in targets {
                if let stream = link.streams[target] {
                    let back = link.leaving.removeValue(forKey: target) != nil
                    stream.update(settings: settings)
                    if back { stream.resumeFrames() }
                } else if link.pages.known, link.hasPage(target) {
                    open(target, settings, on: link)
                }
            }
            if !needed(link), link.streams.isEmpty { disconnect(link) }
        }
    }

    /// 붙어 있어야 하는 브라우저: 그릴 탭이 있거나, 크게 보는 브라우저(탭 칩)
    private func needed(_ link: BrowserLink) -> Bool {
        link.status.running && (wanted.keys.contains { $0.browser == link.id } || (layout?.mode == .single && shownBrowser == link.id))
    }

    /// 안 보게 된 지 지난 탭의 연결을 뗀다. 답하지 않은 대화상자가 있는 탭은 두었다가 닫히면 뗀다
    /// (답할 수 있는 것은 대화상자가 뜰 때 붙어 있던 그 연결뿐이다)
    private func sweep() {
        guard !halted else { return }
        for link in links {
            for (target, since) in link.leaving where Date().timeIntervalSince(since) >= Self.grace {
                guard let stream = link.streams[target] else { link.leaving[target] = nil; continue }
                if stream.hasPendingDialogs { stream.suspendFrames(); continue }
                close(target, on: link)
                Task { await stream.stop() }
            }
            if link.client != nil, !needed(link), link.streams.isEmpty { disconnect(link) }
        }
    }

    private func close(_ target: String, on link: BrowserLink) {
        link.streams[target] = nil
        link.leaving[target] = nil
        link.attached.remove(target)
        frames[target] = nil
    }

    private func open(_ target: String, _ settings: ScreencastSettings, on link: BrowserLink) {
        guard let client = link.client else { return }
        let stream = ScreencastStream(client: client, settings: settings, inset: link.inset)
        stream.onFrame = { [weak self] frame in self?.queue.async { self?.received(frame, target: target) } }
        // 대화상자·응답 없음: 보는 탭이면 카드로, 격자면 칸의 글로(headless Chrome 은 대화상자를 그리지 않는다)
        let changed: () -> Void = { [weak self, weak link, weak stream] in
            self?.queue.async {
                guard let self, let link, let stream, link.streams[target] === stream else { return }
                if link.leaving[target] != nil { self.sweep() }
                self.publishDialogs() // 화면이 가려져 멈춰 있어도
                if self.shown?.tab.targetId == target {
                    self.publishNotice()
                    if !stream.isBlocked { self.applySize() } // 막혀 있는 동안 미룬 크기 맞추기
                }
                self.scheduleUpdate()
            }
        }
        stream.onDialog = { _ in changed() }
        stream.onUnresponsive = { _, _ in changed() }
        link.streams[target] = stream
        Task { [weak self] in
            let ok = (try? await stream.show(target: target)) != nil
            self?.queue.async {
                guard let self, let link = self.link(link.id), link.streams[target] === stream else { return }
                guard ok else { self.close(target, on: link); return } // 다음 상태 읽기에서 다시 시도
                link.attached.insert(target)
                guard self.shown?.tab.targetId == target else { return }
                self.applySize()
                self.publishNotice()
                self.publishCursors() // 이 탭으로 옮기길 기다리던 AI 커서
            }
        }
    }

    private func connect(_ link: BrowserLink) {
        guard !link.connecting, let url = link.status.cdpUrl, let endpoint = URL(string: url) else { return }
        link.connecting = true
        connects += 1
        let generation = link.generation
        // queue 는 강하게 잡는다: 이 feed 가 먼저 사라져도 늦게 열린 연결을 닫는 일은 반드시 돈다
        let queue = self.queue
        Task { [weak self] in
            let transport = try? await WebSocketTransport.connect(endpoint)
            queue.async {
                guard let self, !self.halted, link.generation == generation else {
                    transport?.close()
                    return
                }
                link.connecting = false
                guard let transport else { return } // 다음 상태 읽기에서 다시 시도
                let client = CDPClient(transport: transport)
                let router = link.router
                client.onEvent = { [weak self, weak link, weak client] event in
                    if router.handle(event) { return }
                    guard event.method.hasPrefix("Target.target") else { return }
                    queue.async {
                        guard let link, let client, link.client === client else { return }
                        self?.pageEvent(event.method, event.params, on: link)
                    }
                }
                client.onClose = { [weak self, weak link, weak client] in
                    queue.async {
                        guard let self, let link, let client, link.client === client else { return }
                        self.disconnect(link)
                        self.scheduleRefresh()
                    }
                }
                link.client = client
                link.url = url
                link.pages.connected(to: url)
                Task { [weak self] in
                    // 이미 열린 탭들은 답보다 먼저 targetCreated 로 온다(pageEvent)
                    let ok = (try? await client.send("Target.setDiscoverTargets", ["discover": true])) != nil
                    queue.async {
                        guard let self, link.client === client else { return }
                        guard ok else { self.disconnect(link); return }
                        link.pages.listed()
                        self.update()
                    }
                }
            }
        }
    }

    /// CDP 의 페이지 알림으로 탭 목록을 맞춘다
    private func pageEvent(_ method: String, _ params: [String: Any], on link: BrowserLink) {
        switch method {
        case "Target.targetCreated", "Target.targetInfoChanged":
            guard let info = params["targetInfo"] as? [String: Any], info["type"] as? String == "page",
                  let id = info["targetId"] as? String else { return }
            let page = BrowserTabs.Page(targetId: id, url: info["url"] as? String ?? "", title: info["title"] as? String ?? "")
            guard let change = link.pages.update(page) else { return }
            if change == .added, link.pages.known { opened(id, opener: info["openerId"] as? String, on: link) }
        case "Target.targetDestroyed":
            guard let id = params["targetId"] as? String, link.pages.close(id) else { return }
            if link.streams[id] != nil { close(id, on: link) } // 연결은 탭과 함께 사라졌다
        default:
            return
        }
        if link.pages.known { scheduleUpdate() }
    }

    /// 사람이 쥔 탭에서 연 새 탭(링크의 target=_blank 등)은 바로 따라가고, 이어서 조작할 수 있게 그 탭의 제어도 가져온다.
    /// AI 가 연 탭은 abx 가 알려 주므로(상태) 여기서는 따라가지 않는다.
    private func opened(_ target: String, opener: String?, on link: BrowserLink) {
        guard let current = shown?.tab, current.browser == link.id, let opener, opener == current.targetId,
              link.status.control(of: opener) == .user, !releasing.contains(opener) else { return }
        let tab = BrowserOverview.TabRef(browser: link.id, targetId: target)
        popups.opened(tab, by: current, pick: &pick) // 고른 탭에서 연 새 탭도 계속 본다
        // 예전 방식으로 브라우저 전체를 쥐고 있으면 새 탭도 이미 사람 차례다
        guard link.status.handoff == nil else { return }
        taking.insert(tab)
        takenTogether.formUnion([tab, current])
        abx({ [AbxControl.take(target, tabs: $0)] }, on: link.session, timeout: 330) { [weak self] in
            _ = self?.taking.remove(tab)
        }
    }

    private func disconnect(_ link: BrowserLink) {
        link.generation += 1
        link.connecting = false
        link.streams.keys.forEach { frames[$0] = nil }
        if let client = link.client {
            client.onClose = nil
            // 떼라는 답을 받은 뒤에 닫는다: 바로 닫으면 방금 보낸 정리 입력(버튼 떼기·조합 취소)이 버려질 수 있다
            let streams = Array(link.streams.values)
            Task {
                for stream in streams { await stream.stop() }
                client.close()
            }
        }
        let hadNotice = shown?.tab.browser == link.id && !link.streams.isEmpty
        link.streams = [:]
        link.leaving = [:]
        link.attached = []
        link.pages.disconnected(tabs: link.status.tabs)
        link.client = nil
        link.url = nil
        if hadNotice { DispatchQueue.main.async { [weak self] in self?.onNotice?(nil, nil) } }
    }

    // MARK: - 사람 입력·제어

    /// 사람이 보는 탭을 쥐고 있고 돌려주는 중이 아니다
    private var userDrives: Bool {
        guard let tab = shown?.tab, shown?.closed == false else { return false }
        return control(of: tab) == .user && !releasing.contains(tab.targetId)
    }

    /// 사람 입력을 지금 보는 탭에 보낸다. 그 탭의 제어가 사람에게 있을 때만(뷰도 거르지만 상태가 막 바뀐 경우까지),
    /// 돌려주는 중이거나 그새 보는 탭이 `target`(누를 때 보던 탭)에서 바뀌었으면 버린다(BrowserInputGate).
    func input(_ method: String, _ params: [String: Any], to target: String) {
        queue.async { [self] in
            guard !halted else { return }
            gate.send(method, params, to: target)
        }
    }

    /// 브라우저 페이지 크기를 칸에 맞춘다(지금 보는 탭의 창). 탭을 옮겨 가거나 다시 붙으면 또 맞춘다.
    func fit(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        queue.async { [self] in
            paneSize = size
            self.size = options.pageSize(for: size, docked: docked)
            applySize()
        }
    }

    /// 탭마다 마지막으로 맞춘 크기. 칸이 아직 한 번도 맞추지 않은 탭(칸을 열기 전에 AI 가 연 첫 탭 등)은 기본 창 크기라
    /// 화면 위아래·좌우에 빈 띠가 생긴다 — 그런 탭은 AI 차례여도 처음 한 번은 맞춘다.
    private var sizedFor: [String: CGSize] = [:]
    private var fitting = false
    /// 시험 명령 `browsers`: 다시 붙은 횟수·writer 자리를 잡고 크기를 맞추려 한 횟수
    private var connects = 0
    private var fits = 0
    /// 맞추는 동안 또 맞출 일이 생겼다(크기·탭·스트림이 바뀜): 끝나면 지금 것으로 다시
    private var fitAgain = false

    /// AI 가 입력을 쥐고 있는 동안(잠금·넘기는 중)은 페이지 크기를 바꾸지 않는다 — AI 가 본 화면 배치·좌표가
    /// 동작 도중에 바뀌지 않게. 그동안 그림만 창에 맞춰 줄이고 늘리며, 사람 차례·쉬는 중이 되면 맞춘다.
    /// 예외: 칸이 처음 보는 탭은 AI 차례여도 바로 맞춘다(AI 명령이 돌고 있으면 끝나길 기다렸다가).
    /// 모두 보기에서는 맞추지 않는다(크게 보는 탭만).
    private func applySize() {
        guard !halted else { return }
        guard !fitting else { fitAgain = true; return }
        guard let stream, let size, let tab = shown?.tab, let link = link(tab.browser), link.attached.contains(tab.targetId) else { return }
        let target = tab.targetId
        // 대화상자가 떠 있거나 응답 없는 탭: 크기를 재는 계산이 시간만 쓰고(writer 자리를 쥔 채 — 그동안 사람 차례가
        // "넘기는 중"으로 읽힌다) 실패한다. 풀리면 다시 맞춘다
        if stream.isBlocked { return }
        // 기기(폰·태블릿·창 크기)를 흉내 내는 탭: 페이지 크기는 abx 가 정했고 창 크기와 상관없다. 창을 바꾸면 Chrome 이
        // 다음 그리기까지 창 크기 그림을 보내므로 맞추지 않는다(데스크톱으로 돌아오면 update 가 다시 맞춘다)
        // 다만 예전에 줄어든 창(Chrome 최소 500×143)은 페이지를 그리지 않으므로 그것만 보통 크기로 되돌린다(ScreencastStream.unshrink)
        if link.status.device(of: target) != nil { Task { await stream.unshrink() }; return }
        let first = sizedFor[target] == nil
        let control = link.status.control(of: target)
        guard control == .user || control == .idle || (first && control == .agent) else { return }
        let session = link.session
        fitting = true
        fits += 1
        Task { [weak self] in
            // abx 의 writer 자리를 잡고 크기를 바꾼다: 그동안 에이전트 동작은 시작하지 않고, 잡은 뒤 제어를 다시 보아
            // (그새 resume 등) AI 차례면 바꾸지 않는다 — 늦게 도착한 크기 변경이 AI 의 화면 배치를 바꾸지 않게.
            let lease = AbxWriterLease.acquire(stateDir: session.stateDir, session: session.name, wait: first ? 5 : 1.5, forView: true)
            var done = false
            if let lease {
                // 자리를 잡은 것은 이 앱이라, 넘긴 탭의 상태는 "넘기는 중"(writer 가 살아 있음)으로 읽힌다 — 그것도 사람 차례다
                let now = AbxStateReader().status(session)
                // 기다리는 사이 마지막 작업이 끝나 브라우저가 꺼졌으면 맞출 것이 없다
                if now.running, now.handoff != nil || now.handoff(of: target) != nil || now.control == .idle || (first && now.control == .agent) {
                    done = await stream.fit(to: size)
                }
                lease.release()
            }
            self?.queue.async {
                guard let self else { return }
                self.fitting = false
                guard !self.halted else { return }
                if done { self.sizedFor[target] = size }
                // 기다리는 사이 다른 탭으로 옮겼거나 크기가 바뀌었으면 지금 것으로 다시
                let again = self.fitAgain || self.stream !== stream || (done && self.size != size)
                self.fitAgain = false
                if again { self.applySize() }
                // 처음 보는 탭인데 AI 명령이 길어 자리를 못 잡았다: 조금 뒤 다시
                else if first, lease == nil {
                    self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.applySize() }
                }
            }
        }
    }

    /// `asInputTo`: 페이지를 바꾸는 식(잘라내기) — 입력과 같은 규칙으로, 사람이 쥔 그 탭을 아직 볼 때만
    func evaluate(_ expression: String, asInputTo target: String? = nil, completion: @escaping (Any?) -> Void) {
        queue.async { [self] in
            guard let stream, target == nil || (userDrives && shown?.tab.targetId == target) else { DispatchQueue.main.async { completion(nil) }; return } // 기다리는 쪽이 멈춰 있지 않게
            Task {
                let value = await stream.evaluate(expression)
                DispatchQueue.main.async { completion(value) }
            }
        }
    }

    /// 보는 탭의 제어 가져오기 = `abx handoff --tab <탭> --by-user`. 에이전트가 그 탭에서 하던 동작이 다음 단계에서 멈출 때까지
    /// 기다릴 수 있다(그동안 상태는 switching). 다른 탭·다른 작업은 계속된다.
    func takeControl(completion: @escaping () -> Void) {
        queue.async { [self] in
            guard let tab = shown?.tab, let link = link(tab.browser) else { DispatchQueue.main.async(execute: completion); return }
            requesting.insert(tab)
            update()
            abx({ [AbxControl.take(tab.targetId, tabs: $0)] }, on: link.session, timeout: 330) { [weak self] in
                _ = self?.requesting.remove(tab)
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    /// 보는 탭을 AI에게 돌려주기 = `abx resume --tab <탭> --by-user`(예전 방식으로 브라우저 전체를 넘긴 것이 남아 있으면 `--all`).
    /// 이 탭에서 연 새 탭처럼 함께 쥔 탭도 함께 돌려준다. 부른 순간부터 사람 입력을 버린다(resume 이 끝나고 상태를 다시 읽기 전에도).
    func giveBack(completion: @escaping () -> Void) {
        queue.async { [self] in
            guard let tab = shown?.tab, let link = link(tab.browser) else { DispatchQueue.main.async(execute: completion); return }
            var targets = [tab.targetId]
            if takenTogether.contains(tab) {
                targets += takenTogether.filter { $0 != tab && $0.browser == tab.browser && held($0) }.map(\.targetId)
            }
            gate.release() // 아직 내 차례일 때: 누르던 버튼·조합 중 글자를 정리한다
            releasing.formUnion(targets)
            takenTogether.subtract(targets.map { .init(browser: tab.browser, targetId: $0) })
            let whole = link.status.handoff != nil
            abx({ AbxControl.giveBack(targets, whole: whole, tabs: $0) }, on: link.session, timeout: 30) { [weak self] in
                self?.releasing.subtract(targets)
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    // MARK: - 이동(머리 줄의 주소창·뒤로·앞으로·새로고침)

    /// 사람이 고른 이동을 그 탭에. 페이지 입력과 같은 규칙: 사람이 제어를 가진 동안만(뷰도 거르지만 상태가 막 바뀐 경우까지),
    /// 돌려주는 중에는 버린다. `target`: 누른 때 보던 탭 — 그새 다른 탭으로 옮겼으면 아무것도 하지 않는다.
    /// `completion`: 하지 못한 까닭(했으면 nil) — 메인 스레드에서
    func navigate(_ move: PageMove, target: String, completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            guard userDrives, let stream else {
                DispatchQueue.main.async { completion("제어가 사람에게 없습니다") }
                return
            }
            Task {
                var failure: String?
                switch move {
                case .open(let url): failure = await stream.navigate(target: target, url: url)
                case .back: if await !stream.go(target: target, offset: -1) { failure = "뒤로 갈 기록이 없습니다" }
                case .forward: if await !stream.go(target: target, offset: 1) { failure = "앞으로 갈 기록이 없습니다" }
                case .reload: await stream.reload(target: target) // 응답 없는 탭 카드의 새로고침과 같은 길
                }
                DispatchQueue.main.async { completion(failure) }
            }
        }
    }

    /// 보는 탭의 이동 기록(뒤로·앞으로 단추) — 읽기라 제어와 상관없이. 못 읽으면 nil
    func history(completion: @escaping (NavigationHistory?) -> Void) {
        queue.async { [self] in
            guard let stream, let target = stream.currentTarget else { DispatchQueue.main.async { completion(nil) }; return }
            Task {
                let history = await stream.history(target: target)
                DispatchQueue.main.async { completion(history) }
            }
        }
    }

    /// 쉬게 한(크게 보는) 브라우저를 다시 켠다(`abx up` — 남긴 탭을 다시 연다)
    /// 앞선 명령을 기다리고 탭을 여럿 다시 여는 데 오래 걸릴 수 있다 — 중간에 끊으면 탭이 반만 열린다(넉넉히 기다린다)
    func wake(headless: Bool, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            guard let runner else { DispatchQueue.main.async { completion(false) }; return }
            let session = link(shownBrowser)?.session ?? self.session
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = (try? runner.run(["up"] + (headless ? ["--headless"] : []), session: session, timeout: 300))?.status == 0
                self?.queue.async { self?.refresh() }
                DispatchQueue.main.async { completion(ok) }
            }
        }
    }

    /// abx 의 기기 목록(못 읽으면 nil)
    func loadDevices(completion: @escaping (DeviceCatalog?) -> Void) {
        queue.async { [self] in
            guard let runner else { DispatchQueue.main.async { completion(nil) }; return }
            let session = self.session
            DispatchQueue.global(qos: .utility).async {
                let catalog = (try? runner.deviceCatalog(session)) ?? nil
                DispatchQueue.main.async { completion(catalog) }
            }
        }
    }

    /// 사람이 고른 기기로 탭 하나를(`abx device <id> --tab <target> --user` — 탭을 옮기지 않고 그 자리에서 다시 읽는다).
    /// 끝나면 실패한 까닭(성공이면 nil)
    func setDevice(_ id: String, landscape: Bool, target: String, completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            guard let runner else { DispatchQueue.main.async { completion("abx를 찾지 못했습니다") }; return }
            let session = links.first { $0.hasPage(target) }?.session ?? self.session
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let args = ["device", id, "--tab", target, "--user"] + (landscape ? ["--landscape"] : [])
                let result = try? runner.run(args, session: session, timeout: 30)
                let text = result.flatMap { String(data: $0.output, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let error: String? = result == nil ? "시간 안에 끝나지 않았습니다"
                    : result!.status == 0 ? nil : (text.hasPrefix("error: ") ? String(text.dropFirst(7)) : text)
                self?.queue.async { self?.refresh() }
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    /// 이 abx 가 탭 단위로 넘길 줄 아는지(확인한 것만 기억한다 — 쓰는 동안 새 abx 로 바뀔 수 있다)
    private var handsOverTabs = false

    /// 제어를 넘기는 abx 명령들을 차례로(그 브라우저의 환경으로). `commands` 는 탭 단위 넘김을 아는 abx 인지를 받는다(아니면 예전 말로, 확인하지 못하면 아는 것으로 본다).
    /// 끝나면 `completion`(queue 에서) 뒤에 상태를 다시 읽는다
    private func abx(_ commands: @escaping (Bool) -> [[String]], on session: AbxSession, timeout: TimeInterval, completion: @escaping () -> Void) {
        guard let runner else { completion(); return }
        let known = handsOverTabs
        // 오래 걸릴 수 있어 상태 읽기(queue)를 막지 않게 따로 돌린다
        DispatchQueue.global(qos: .userInitiated).async { [weak self, queue] in
            let tabs = known ? true : (try? runner.run(["status", "--json"], session: session, timeout: 10))
                .flatMap { AbxControl.handsOverTabs(statusJSON: $0.output) }
            for command in commands(tabs ?? true) { _ = try? runner.run(command, session: session, timeout: timeout) }
            queue.async {
                if tabs == true { self?.handsOverTabs = true }
                completion()
                self?.refresh()
            }
        }
    }

    // MARK: - 프레임

    private func received(_ frame: ScreencastFrame, target: String) {
        guard !halted, wanted.keys.contains(where: { $0.targetId == target }),
              let next = frames[target, default: LatestFrameQueue()].offer(frame) else { return }
        decode(next, target: target)
    }

    private func decode(_ frame: ScreencastFrame, target: String) {
        decodeQueue.async { [weak self] in
            let image = CGImageSourceCreateWithData(frame.jpeg as CFData, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            if let image {
                DispatchQueue.main.async { self?.onImage?(image, frame.viewport, target) }
            }
            self?.queue.async {
                guard let self, let next = self.frames[target]?.finish() else { return }
                self.decode(next, target: target)
            }
        }
    }

    // MARK: - 시험

    /// 시험 명령 `browser-tabs`: 브라우저마다의 탭 칩(크게 보는 브라우저가 먼저 고른 것)
    var debugTabs: String {
        queue.sync {
            var lines = ["choice=\(Self.debug(pick.choice)) by=\(pick.by) browser=\(shownBrowser ?? "-") pinned=\(pinned ? shown.map { String($0.tab.targetId.prefix(8)) } ?? "?" : "-")"]
            for link in links where link.status.running {
                lines.append("[\(link.id ?? "-")] \(link.name ?? "기본")")
                lines += chips(of: link).map { c in
                    "\(c.shown ? ">" : " ")\(c.agentHere ? "●" : " ") \(c.targetId.prefix(8)) \(c.tabId ?? "-") [\(c.group ?? "user")] \(c.text)"
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    /// 시험 명령 `browsers`: 맞추려는 크기와 설정
    var debugSize: String {
        queue.sync { "page=\(size.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-") resolution=\(options.resolution.rawValue) sharpness=\(options.sharpness.rawValue)"
            + " connects=\(connects) fits=\(fits) blocked=\(stream?.isBlocked == true) target=\(shown?.tab.targetId.prefix(8) ?? "-") links=\(links.filter { $0.client != nil }.count)" }
    }

    /// 시험 명령 `browser-overview`: 방식·고름·칸·상태·스트림
    var debugOverview: String {
        queue.sync {
            guard let layout else { return "no layout" }
            var lines = ["mode=\(layout.mode) choice=\(Self.debug(layout.choice)) columns=\(layout.columns) width=\(Int(gridWidth)) "
                + "shown=\(shown.map { "\($0.tab.browser ?? "-")/\($0.tab.targetId.prefix(8))\($0.closed ? "(closed)" : "")" } ?? "-") "
                + "all=\(layout.allButton.map { "\($0.count)/\($0.state.label)" } ?? "-")"]
            lines += layout.cards.map { card in
                "card \(card.id.browser ?? "-")/\(card.id.task) \"\(card.name)\"\(card.browserName.map { " (\($0))" } ?? "") [\(card.statusText)] "
                    + "\(card.live ? "live" : card.paused ? "paused" : "still") target=\(card.targetId?.prefix(8) ?? "-") title=\"\(card.title)\""
            }
            for link in links {
                let streams = link.streams.keys.sorted().map { "\($0.prefix(8))\(link.leaving[$0] != nil ? "~" : "")" }
                lines.append("stream \(link.id ?? "-") connected=\(link.client != nil) tabs=[\(streams.joined(separator: ","))] "
                    + "watch=\(link.lastWatch.flatMap { String(data: $0, encoding: .utf8) } ?? "-")")
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func debug(_ choice: BrowserOverview.Choice) -> String {
        switch choice {
        case .automatic: return "automatic"
        case .all: return "all"
        case .task(let ref): return "task:\(ref.browser ?? "-")/\(ref.task)"
        case .tab(let ref): return "tab:\(ref.browser ?? "-")/\(ref.targetId.prefix(8))"
        }
    }
}
