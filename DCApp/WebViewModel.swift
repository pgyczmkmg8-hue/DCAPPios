import SwiftUI
import WebKit
import Combine
import Network

/// 글/댓글을 길게 눌렀을 때 페이지에서 넘어오는 정보
struct BlockRequest: Identifiable {
    let id = UUID()
    let kind: String
    let nick: String
    let userID: String
    let ip: String
    let dcconKey: String
    let dcconSrc: String
    /// 본문 사진을 길게 누른 경우: 사진 차단 키와 사진 주소 (비어 있으면 사진이 아님)
    let imgKey: String
    let imgSrc: String
    /// 본문 사진의 원본 매칭용: 글 속 전체 사진에서의 순서(-1이면 모름), 전체 사진 수, 전체 파일 번호 (가린 사진 포함)
    let imgIndex: Int
    let imgCount: Int
    let imgFilenos: [Int]
    let snippet: String
    /// 사진이 있는 글 주소 (원본 링크를 PC 글에서 찾을 때 씀) — 길게 누른 시점의 글
    var pageURL: URL? = nil

    init(_ body: [String: Any]) {
        func s(_ k: String) -> String { (body[k] as? String) ?? "" }
        kind = s("kind"); nick = s("nick"); userID = s("userId"); ip = s("ip")
        dcconKey = s("dcconKey"); dcconSrc = s("dcconSrc"); snippet = s("snippet")
        imgKey = s("imgKey"); imgSrc = s("imgSrc")
        imgIndex = (body["imgIndex"] as? NSNumber)?.intValue ?? -1
        imgCount = (body["imgCount"] as? NSNumber)?.intValue ?? 0
        imgFilenos = (body["imgFilenos"] as? [NSNumber])?.map(\.intValue) ?? []
    }
}

/// 요소 숨기기 모드에서 탭한 요소 정보
struct PickRequest: Identifiable {
    let id = UUID()
    let selector: String
    let count: Int
    let snippet: String
}

/// 퀵 글쓰기 제목만 올릴 때 본문을 채우는 규칙 (디시가 같은 본문의 연속 글을 막으므로 글마다 달라지게 함)
nonisolated enum QuickBodyFiller {
    /// 제목에 "ㅋㅋ"가 있으면 ㅋ를 4~16개 이어 붙이고, 없으면 본문을 제목과 같게
    static func body(forTitle title: String) -> String {
        guard title.contains("ㅋㅋ") else { return title }
        return String(repeating: "ㅋ", count: keuCount())
    }

    /// Box-Muller 정규분포 (평균 10, 표준편차 3)로 뽑고 반올림한 뒤 4~16으로 자름
    static func keuCount() -> Int {
        let u1 = max(Double.random(in: 0..<1), Double.leastNonzeroMagnitude)   // log(0) 방지
        let u2 = Double.random(in: 0..<1)
        let z = (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
        let n = Int((10 + 3 * z).rounded())
        return min(16, max(4, n))
    }
}

/// WKUserContentController가 핸들러를 강하게 잡아서 생기는 메모리 누수 방지용
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}

/// 앱이 화면에서 잠깐 벗어나도 하던 일(댓글 등록 등)을 마저 하도록 iOS에 시간을 받아 두는 작은 상자
private final class BackgroundTaskBox {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// WKWebView 하나와 그 상태를 관리합니다.
/// 모든 탭이 같은 쿠키 저장소(.default())를 쓰므로 한 번 로그인하면 전부 로그인 상태가 됩니다.
@MainActor
final class WebViewModel: NSObject, ObservableObject {
    let webView: WKWebView

    @Published var title: String = ""
    @Published var url: URL?
    /// 글 목록 말머리 이름들 (말머리 줄에서 읽음) — 필터 시트의 말머리 고르기에 씀
    @Published var headNames: [String] = []
    /// 지금 페이지의 말머리 줄에 필터 깔때기가 있는지 (있으면 불러오는 표시를 그 링이 맡음)
    @Published var pageHasFunnel = false
    /// 홈 화면의 순위 칸을 아직 받는 중 (페이지가 알려 줌) → 제목 옆의 불러오는 링
    @Published var homeDataLoading = false
    /// 새 페이지를 열지 못함 (연결 실패 등) → '다시 시도 / VPN 켜기' 안내
    @Published var loadFailure: PageLoadFailure?
    /// 지금 이동이 보내기(POST)인지 — 실패해도 다시 열면 안 됨
    private var pendingNavIsPost = false
    /// 지금 여는 중인 이동과, 아직 응답(커밋)이 오지 않은 그 주소
    private var openingNavigation: WKNavigation?
    private var openingURL: URL?
    private var slowLoadTask: Task<Void, Never>?
    private var blankCheckTask: Task<Void, Never>?
    /// 차단·서버 오류 응답 — 화면을 다 받은 뒤 디시가 보낸 안내가 아니면 알림
    private var pendingStatusProblem: PageLoadFailure?
    /// 이만큼 지나도 응답이 없으면 '연결이 지연되고 있어요' 안내
    private static let slowLoadSeconds = 8
    /// headNames가 어느 갤러리 것인지 (같은 갤러리 안의 새로고침·이동에서는 말머리를 지우지 않으려고 씀)
    private var headNamesGallery: String?
    /// 갤러리별로 기억해 둔 말머리 (다시 들어갈 때 깔때기 버튼이 잠깐 떴다 사라지지 않게 바로 씀)
    private var headNamesCache: [String: [String]] = [:]
    /// 지금 이동하려는 주소 (didStart에서 목적지가 같은 갤러리인지 확인하려고 씀)
    private var pendingNavURL: URL?
    /// 말머리 줄 깔때기 버튼을 누를 때마다 바뀜 → 필터 시트 열기
    @Published var listFilterTick = 0
    @Published var canGoBack = false
    @Published var canGoForward = false
    /// 지금 보는 글에 디시의 수정·삭제 버튼이 있음 (로그인 계정 본인 글 / 유동 글) → 앱 버튼으로 대신 누름
    @Published var isLoading = false
    @Published var progress: Double = 0

    /// 댓글 링크를 눌렀을 때 물어볼 주소 (대댓글 달기 / 링크로 이동)
    @Published var commentLink: URL?
    var commentLinkChoices: [URL] = []
    /// 앱 댓글 입력창 (댓글·대댓글 칸을 누르면 뜸)
    @Published var commentCompose: CommentComposeSession?
    /// 쓰다 닫은 댓글 내용 (다른 댓글을 눌러 새 입력창이 열리면 옮겨 줌)
    private var commentCarry: (text: String, code: String, page: String, at: Date)?
    @Published var blockRequest: BlockRequest? {
        didSet {   // 차단 메뉴가 닫히면 길게 누르며 생긴 글자 선택도 풀기
            if blockRequest == nil, oldValue != nil {
                webView.evaluateJavaScript("window.__dcapp && window.__dcapp.clearSelection(); true", completionHandler: nil)
            }
        }
    }
    @Published var pickRequest: PickRequest?
    @Published var isPickMode = false
    @Published var isCapturing = false
    @Published var captured: CapturedImage?
    /// 글 속 사진 보기 (사진 탭 → 전체 화면)
    @Published var imageViewer: ImageViewerItem?
    /// 투표 보기 썸네일을 누른 사진 (디시 전체 화면 대신 적당한 크기의 앱 창으로)
    @Published var votePreview: VotePreviewItem?
    /// 글 등록을 숨은 웹뷰가 올리는 중일 때의 상태 글 (nil이면 없음)
    @Published var backgroundPostStatus: String? = nil
    /// 숨은 웹뷰로 글을 올리는 작업들 (끝날 때까지 붙잡아 둠)
    private var postUploaders: [UUID: WebViewModel] = [:]
    /// 이 웹 화면이 글 등록 전용 숨은 화면인지 (앱 글쓰기 화면·자짤·자동 저장을 띄우지 않음)
    fileprivate var isUploader = false
    /// 숨은 업로더에서 뜬 JS alert/confirm 메시지 (차단·제한 안내를 즉시 감지해 업로드 중 상태를 종료)
    fileprivate var uploaderAlertMessage: String? = nil
    /// 숨은 업로더에서 Cloudflare 체크박스 통과 후 nativeWait가 write_submit을 재개했는지
    fileprivate var uploaderCheckResumed = false
    static let backgroundPostKey = "bgPost"
    static var backgroundPostEnabled: Bool { Profile.defaults.object(forKey: backgroundPostKey) as? Bool ?? true }
    @Published var backgroundCommentStatus: String? = nil { didSet { if oldValue != backgroundCommentStatus { syncCommentBusy() } } }
    /// 댓글 등록·재시도 상태가 아래 댓글 입력 바 안에 그려졌는지 (못 그렸으면 위쪽 안내로 대신 보임)
    @Published var commentBusyInline = false
    /// 입력 바에 보일 짧은 상태 글 (등록 중·재시도 중이 아니면 nil)
    var commentBusyText: String? {
        if isRetryingComment { return "요청 제한으로 재시도 중…" }
        return backgroundCommentStatus
    }
    private var commentBusyTask: Task<Void, Never>?
    /// 상태를 페이지의 댓글 입력 바에 넣거나(없으면 지움) 결과를 commentBusyInline에 기록
    func syncCommentBusy() {
        let text = commentBusyText
        commentBusyTask?.cancel()
        commentBusyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let r = try? await self.webView.callAsyncJavaScript(
                "return (window.__dcapp && window.__dcapp.setCmtBusy) ? window.__dcapp.setCmtBusy(t) : false",
                arguments: ["t": text ?? ""], in: nil, contentWorld: .page)
            guard !Task.isCancelled else { return }
            let shown = text != nil && (r as? Bool) == true
            if self.commentBusyInline != shown { self.commentBusyInline = shown }
        }
    }
    /// 댓글을 길게 눌러 띄우는 '댓글 내용만 보기' (선택·복사용)
    @Published var commentText: CommentTextItem?
    /// 댓글을 길게 눌렀을 때 뜨는 '텍스트 선택' 버튼 (누르면 commentText로 넘어가 내용 화면이 열림)
    @Published var commentTextPrompt: CommentTextItem?
    @Published var isBlockPickMode = false
    /// 탭해서 유저 메모 (탭하는 방식은 차단 모드와 같고, 고르면 메모 창)
    @Published var isMemoPickMode = false
    @Published var memoRequest: BlockRequest?
    @Published var isWritePage = false
    /// 앱 글쓰기 화면 (디시 글쓰기 페이지 위에 덮어서 보여줌, nil이면 디시 원래 화면)
    @Published var nativeWrite: NativeWriteSession?
    /// '디시 원래 화면으로 쓰기'를 고른 글쓰기 페이지 (이 페이지는 앱 화면을 덮지 않음)
    private var nativeSkipURL: URL?
    /// 방금 글쓰기 등록을 누름 → 곧 열리는 글 화면을 '작성한 글'로 기록
    private var pendingWritten: (gallery: String, title: String, nick: String, at: Date)?
    /// 키보드 위에 붙인 글쓰기 도구줄 높이 (그 위로 < > 버튼을 올림)
    @Published var writeToolbarHeight: CGFloat = 0
    /// 페이지를 스크롤하는 동안 true → 컨트롤바를 화면 밖으로 넣음, 멈추면 다시 false
    @Published var isScrolling = false
    /// 컨트롤바 '내리면 숨기기' 방식: 아래로 스크롤하면 true(멈춰도 유지), 위로 올리거나 맨 위 근처면 false
    @Published var barHiddenByDirection = false
    /// 댓글 영역이 화면에 걸쳐 있는지 (페이지 스크립트가 알려줌). 걸쳐 있는 동안 컨트롤바를 다시 보여 줌 (지나쳐 내려가면 다시 숨김)
    @Published var commentsInView = false
    /// 컨트롤바 방향 숨김의 기준 위치: 보이는 동안은 '가장 위로 올라간 곳', 숨은 동안은 '가장 아래로 내려간 곳'.
    /// 여기서 24pt 이상 반대로 움직여야 바뀜 → 손가락 떨림이나 한두 샘플의 어긋남이 있어도 누적 거리가 0으로 돌아가지 않음
    private var barRefY: CGFloat = 0
    /// 댓글 영역에 닿아 컨트롤바를 꺼낸 직후 이 시각까지는 다시 숨기지 않음 (관성으로 곧바로 숨어 깜빡이는 것 방지)
    private var barHoldUntil = Date.distantPast
    /// 직전 화면 폭 (회전으로 폭이 바뀌었는지 보려고)
    private var lastViewWidth: CGFloat = -1
    /// 마지막으로 손가락·관성 스크롤 샘플이 온 시각 (그 직후 0.3초 안의 '손가락 아님' 샘플은 깃발이 잠깐 꺼진 것으로 보고 이어서 셈)
    private var lastUserSampleAt = Date.distantPast
    /// 진단용: 컨트롤바 숨김 판정이 샘플을 어떻게 처리했는지 셈
    private struct BarStats {
        var user = 0, flap = 0, idle = 0, windowSkip = 0, widthChanges = 0, navResets = 0
        var hide = 0, show = 0, cmtShow = 0
        var lastToggle = "-"
        var lastToggleAt = Date.distantPast
    }
    private var barStats = BarStats()
    /// 진단용: 화면(BrowserView)이 컨트롤바를 숨겨야 한다고 본 상태·횟수 — 판정은 바뀌는데 화면이 안 따라가는지 가르는 데 씀
    private var viewTucked = false
    private var viewTuckCount = 0
    private var viewTuckChangedAt = Date.distantPast
    func noteViewTucked(_ v: Bool) {
        viewTucked = v
        if v { viewTuckCount += 1 }
        viewTuckChangedAt = Date()
    }
    private var scrollStopTask: Task<Void, Never>?
    var pendingDraft: Draft?
    /// 하단 바 '글쓰기'로 들어왔으면, 글쓰기 화면이 열린 뒤 제목 칸에 커서+키보드
    var focusTitleOnWrite = false
    /// 키보드가 떠 있는지 (제목 칸 포커스가 먹혔는지 확인용)
    private var keyboardUp = false
    /// 저장된 계정으로 로그인하는 동안 디시 로그인 화면을 가리는 '로그인 중…' 가림막 (nil = 안 가림)
    @Published var loginCover: String?
    @Published var toast: String?
    // 글 내용 찾기 (페이지에서 찾기)
    @Published var findOpen = false { didSet { if !findOpen && oldValue { clearFind() } } }
    @Published var findQuery = ""
    @Published var findCount = 0
    @Published var findIndex = 0
    private var findTask: Task<Void, Never>?
    /// 지금 토스트를 눌렀을 때 할 일 (없으면 일반 토스트: 터치 통과)
    @Published var toastAction: (() -> Void)?
    /// 429로 막힌 댓글을 자동으로 다시 누르는 중 ('댓글을 다는 중입니다' 말풍선)
    @Published var isRetryingComment = false { didSet { if oldValue != isRetryingComment { syncCommentBusy() } } }
    /// 페이지가 Cloudflare 체크를 기다리는 중인지 (JS 'tscheck' 신호). 진단·재시도 중 새로고침 판단에 씀
    private(set) var tsCheckOn = false
    private(set) var tsCheckCount = 0
    private(set) var lastCheckSignalAt: Date?
    private var toastTask: Task<Void, Never>?

    private var cancellables = Set<AnyCancellable>()
    /// 아래로 끌어서 새로고침: 이 거리(pt)만큼 끌면 바로 새로고침 (기본 동작은 훨씬 길게 끌어야 함)
    private static let pullTrigger: CGFloat = 95
    private var pullObserver: NSKeyValueObservation?
    /// 문서가 좌우로 밀리지 않게 contentOffset.x를 0으로 되돌리는 관찰
    private var horizontalObserver: NSKeyValueObservation?
    private var pullFired = false
    private var lastHost: String?
    private var pendingCredential: LoginCredential?
    /// 계정 전환으로 로그인할 계정 (로그인 화면이 열리면 자동 입력 + 로그인)
    var pendingLogin: LoginCredential?
    /// '로그인 페이지 열기'로 연 로그인 화면 → 저장된 계정을 자동으로 채우거나 로그인하지 않음 (다른 아이디로 로그인하려고)
    private var manualLogin = false
    /// 새로고침 후 댓글 위치로 이동할지
    private var scrollToCommentsAfterLoad = false
    /// 네트워크 경로 변경 감지 (글쓰기 화면 열린 상태에서 LTE/5G ↔ 와이파이 전환 시 뒤쪽 글쓰기 폼을 새 연결로 갱신)
    private var pathMonitor: NWPathMonitor?
    /// LTE↔와이파이가 바뀐 뒤 아직 글쓰기 페이지를 새로 받지 않았는지 (모든 웹 화면이 함께 씀)
    private static var networkChangedSinceWrite = false
    private var lastNetworkKind: String?
    /// 댓글 429로 마지막에 처리한 시각 (디시가 곧바로 한 번 더 보내 연달아 오는 429는 한 번만)

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Profile.websiteDataStore
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // 실제 사파리와 같은 형식의 UA (iOS 버전과 Version 값이 어긋나면 봇 검사에 더 자주 걸릴 수 있음)
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(v) Mobile/15E148 Safari/604.1"
        config.userContentController = WKUserContentController()
        // 고른 글꼴 파일을 dcappfont:// 주소로 건넴 (페이지 설정에는 주소만)
        config.setURLSchemeHandler(WebFontSchemeHandler.shared, forURLScheme: FontStore.webScheme)
        // 아이패드에서도 PC판이 아닌 모바일 디시를 받도록 (차단·자짤 등 기능이 모바일 페이지 기준)
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        FocusUnlock.install()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        config.userContentController.add(WeakScriptMessageHandler(self), name: "dcapp")
        config.userContentController.addScriptMessageHandler(WebFontMessageHandler.shared, contentWorld: .page, name: "dcappFont")
        installUserScript()
        observePosted()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        // 페이지가 그려지기 전·끝까지 스크롤했을 때 비치는 바탕을 다크모드 페이지색에 맞춤 (순검정 방지)
        webView.underPageBackgroundColor = .dcPage
        // 당겨서 새로고침으로 내려오는 맨 위 빈 자리는 웹뷰·스크롤 뷰 자신의 바탕이 드러남 → 다크모드 바탕색(동적 색이라 라이트·다크 전환을 따라감)
        webView.backgroundColor = .dcPage
        webView.scrollView.backgroundColor = .dcPage
        // 왼쪽 1/4 스와이프를 쓰면 웹뷰 기본(가장자리) 제스처는 끔 → 한 번 쓸었는데 두 번 뒤로 가는 문제 방지
        webView.allowsBackForwardNavigationGestures = !Self.customSwipeEnabled
        webView.allowsLinkPreview = false   // 길게 누르기를 차단 메뉴에 사용
        webView.removeInputAccessoryBar()   // 키보드 위 ▲▼✓ 막대 없애기 (댓글창이 키보드에 딱 붙도록)
        webView.scrollView.keyboardDismissMode = .interactive   // 아래로 쓸어내려 키보드 닫기
        // 세로로만 움직이게: 가로 스크롤 막기 (페이지가 좌우로 밀려 흔들리는 것 방지)
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.isDirectionalLockEnabled = true
        // WebKit이 스크롤뷰 델리게이트를 쓰고 있어서 델리게이트 대신 contentOffset을 관찰해 x를 0으로 되돌림
        // (확대 중에는 건드리지 않음)
        horizontalObserver = webView.scrollView.observe(\.contentOffset, options: [.new]) { sv, _ in
            MainActor.assumeIsolated {
                guard sv.contentOffset.x != 0, sv.zoomScale <= sv.minimumZoomScale + 0.001 else { return }
                sv.contentOffset.x = 0
            }
        }

        // 화면 어디서나 좌우로 쓸어서 뒤로/앞으로 (가장자리 스와이프는 웹뷰 기본 제스처가 처리)
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        webView.addGestureRecognizer(swipe)
        startNetworkMonitor()

        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(refreshControlPulled), for: .valueChanged)
        refresh.backgroundColor = .clear
        webView.scrollView.refreshControl = refresh
        // 기본 새로고침은 한참 끌어야 걸림 → 손가락을 대고 일정 거리(pullTrigger)만 끌어도 바로 새로고침
        pullObserver = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let over = -(sv.contentOffset.y + sv.adjustedContentInset.top)     // 맨 위에서 끌어내린 거리
                if over < 4 { if !(sv.refreshControl?.isRefreshing ?? false) { self.pullFired = false }; return }
                guard sv.isDragging, over >= Self.pullTrigger, !self.pullFired,
                      let rc = sv.refreshControl, !rc.isRefreshing else { return }
                self.pullFired = true
                self.handlePullToRefresh()      // 톱니바퀴를 돌리지 않음 (손을 떼면 여백 없이 바로 올라옴)
            }
        }

        webView.publisher(for: \.title).map { $0 ?? "" }
            .receive(on: DispatchQueue.main).assign(to: &$title)
        webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main).assign(to: &$url)
        // 글쓰기 화면 여부는 주소가 바뀔 때마다 바로 갱신 (뒤로가기로 캐시된 페이지가 열려도 정확하게)
        webView.publisher(for: \.url)
            .map { $0.flatMap(AutoImageStore.writeGalleryID) != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main).assign(to: &$isWritePage)
        webView.publisher(for: \.canGoBack)
            .receive(on: DispatchQueue.main).assign(to: &$canGoBack)
        webView.publisher(for: \.canGoForward)
            .receive(on: DispatchQueue.main).assign(to: &$canGoForward)
        webView.publisher(for: \.isLoading)
            .receive(on: DispatchQueue.main).assign(to: &$isLoading)
        webView.publisher(for: \.estimatedProgress)
            .receive(on: DispatchQueue.main).assign(to: &$progress)
        // 불러오기 시작·끝에 말머리 줄 깔때기의 링을 켜고 끔
        webView.publisher(for: \.isLoading)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateFunnelRing() } }      // 위에서 main 큐로 받음
            .store(in: &cancellables)

        // 다른 화면(분할 화면의 오른쪽)에서 글을 읽으면 이 목록의 읽은 글 표시 갱신
        NotificationCenter.default.publisher(for: Self.postReadNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, (note.object as AnyObject?) !== self else { return }
                self.refreshReadMarks()
            }
            .store(in: &cancellables)

        // 다른 탭에서 로그인/로그아웃하면 새로고침
        NotificationCenter.default.publisher(for: DC.sessionChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                let senderID = (note.object as AnyObject?).map(ObjectIdentifier.init)
                Task { @MainActor in
                    guard let self, senderID != ObjectIdentifier(self) else { return }
                    self.webView.reload()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { _ in Task { @MainActor in await SessionKeeper.shared.save() } }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.keyboardUp = true } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.keyboardUp = false } }
            .store(in: &cancellables)

        // 앱 전용 VPN/프록시(AppTunnel)가 바뀌면 옛 연결에 매달려 멈춘 로딩을 다시 시작 (WebKit은 이미 맺은 연결을 계속 씀)
        NotificationCenter.default.publisher(for: AppTunnelManager.webKitProxyChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.webView.isLoading else { return }
                self.webView.stopLoading()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    self.webView.reload()
                }
            }
            .store(in: &cancellables)

        // 포그라운드 복귀 시 백그라운드 중 끊긴 글쓰기 복구
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.resumePendingWriteRecoveryIfNeeded()
                }
            }
            .store(in: &cancellables)

        // 다른 앱으로 넘어갈 때 글쓰기 중이면 즉시 자동 임시저장
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, let s = self.nativeWrite else { return }
                    self.autosaveNativeWrite(s, writeURL: self.webView.url ?? self.lastWriteURL)
                }
            }
            .store(in: &cancellables)

        // 로그인 계정이 바뀌면 (내 글·댓글 형광펜 대상이 바뀜) 페이지 설정 다시 반영
        NotificationCenter.default.publisher(for: DC.credentialsChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.applyFilters() } }
            .store(in: &cancellables)

        // 차단 목록이 바뀌면 바로 반영
        NotificationCenter.default.publisher(for: DC.filtersChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.applyFilters() }
            }
            .store(in: &cancellables)

        // ⋮ 메뉴에서 다크모드를 바꾸면 지금 페이지도 바로
        NotificationCenter.default.publisher(for: DarkMode.changed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in _ = try? await self?.webView.evaluateJavaScript(DarkMode.pageScript) }
            }
            .store(in: &cancellables)

        // 손가락으로 끌거나 관성으로 움직이는 동안만 '스크롤 중' (페이지 로드·키보드 때문에 움직이는 건 제외)
        webView.scrollView.publisher(for: \.contentOffset)
            .sink { [weak self] _ in self?.scrollMoved() }
            .store(in: &cancellables)

        if SessionKeeper.shared.ready {
            webView.load(URLRequest(url: url))
        } else {
            // 켠 직후: 로그인 쿠키를 되살린 뒤에 첫 페이지를 엶 (그 사이에 다른 주소를 열었으면 그대로 둠)
            Task {
                await SessionKeeper.shared.restore()
                if webView.url == nil, !webView.isLoading { webView.load(URLRequest(url: url)) }
            }
        }
    }

    /// 아래로 24pt 스크롤하면 컨트롤바를 숨기고, 위로 24pt 올리면 다시 보임 (멈춰도 그대로)
    /// 방향이 바뀔 때마다 기준점을 새로 잡던 방식은 손가락 떨림(−1pt 한 번)에도 누적이 0으로 돌아가 숨김이 안 먹혔음
    /// → 보이는 동안은 가장 위로 올라간 곳(barRefY)을, 숨은 동안은 가장 아래로 내려간 곳을 기준으로 삼아 거기서 24pt 되돌아와야 바뀜
    private func updateBarHiddenByDirection(_ sv: UIScrollView) {
        let off = sv.contentOffset.y
        let y = off + sv.adjustedContentInset.top
        if y < 40 {      // 맨 위 근처는 늘 보임
            if barHiddenByDirection { setBarHidden(false, at: off) }
            barRefY = off
            return
        }
        if barHiddenByDirection {
            barRefY = max(barRefY, off)
            if barRefY - off > 24 { setBarHidden(false, at: off) }
        } else {
            if Date() < barHoldUntil { barRefY = off; return }     // 댓글에 닿아 꺼낸 직후
            barRefY = min(barRefY, off)
            if off - barRefY > 24, y > 100 { setBarHidden(true, at: off) }
        }
    }

    private func setBarHidden(_ hidden: Bool, at off: CGFloat) {
        barHiddenByDirection = hidden
        barRefY = off
        if hidden { barStats.hide += 1 } else { barStats.show += 1 }
        barStats.lastToggle = "\(hidden ? "hide" : "show")@\(Int(off))"
        barStats.lastToggleAt = Date()
    }

    private func scrollMoved() {
        let sv = webView.scrollView
        let off = sv.contentOffset.y
        let now = Date()
        // 화면 폭이 바뀐 순간(회전 등)은 움직임으로 세지 않고, 기준점을 지금 위치로 다시 잡고, 컨트롤바는 다시 보임
        let widthChanged = abs(sv.bounds.width - lastViewWidth) > 0.5
        lastViewWidth = sv.bounds.width
        if widthChanged {
            barStats.widthChanges += 1
            barRefY = off
            if barHiddenByDirection { setBarHidden(false, at: off) }
            return
        }
        if funnelRing.superview != nil, let spot = funnelSpot { placeFunnelRing(spot) }      // 말머리 줄이 위에 붙으면 링도 따라감
        let userDriven = sv.isTracking || sv.isDragging || sv.isDecelerating
        // 손가락 깃발이 꺼진 샘플이라도 직전 0.3초 안에 손가락 샘플이 있었으면 스크롤이 이어지는 중으로 보고 셈 (샘플마다 깃발이 깜빡여도 누적이 끊기지 않게)
        let recentUser = now.timeIntervalSince(lastUserSampleAt) < 0.3
        guard userDriven || recentUser else {
            // 손가락과 상관없는 움직임(회전 뒤 자리 맞춤·로딩·키보드·페이지가 스스로 옮김): 세지 않고 기준점만 지금 위치로
            barStats.idle += 1
            barRefY = off
            return
        }
        if userDriven { lastUserSampleAt = now; barStats.user += 1 } else { barStats.flap += 1 }
        updateBarHiddenByDirection(sv)
        if !isScrolling { isScrolling = true }
        scrollStopTask?.cancel()
        scrollStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            // 아직 손가락을 대고 있으면 계속 숨김 (손을 떼고 멈추면 다음 움직임 없이도 다시 확인)
            if self.webView.scrollView.isTracking { self.scrollMoved(); return }
            self.isScrolling = false
        }
    }

    // MARK: - 말머리 줄 깔때기의 불러오는 링

    /// 페이지가 알려 준 깔때기 자리 (문서 좌표: 가로 가운데, 말머리 줄의 원래 윗변, 줄 윗변에서 깔때기 가운데까지)
    private struct FunnelSpot { var x: CGFloat; var top: CGFloat; var dy: CGFloat; var dark: Bool }
    private var funnelSpot: FunnelSpot? {
        didSet {
            if pageHasFunnel != (funnelSpot != nil) { pageHasFunnel = funnelSpot != nil }
            updateFunnelRing()
        }
    }
    private let funnelRing = FunnelRingView()
    private var funnelRingShownAt = Date.distantPast
    private var funnelRingHideTask: Task<Void, Never>?

    private func updateFunnelRing() {
        guard let spot = funnelSpot else { hideFunnelRing(now: true); return }
        guard webView.isLoading else { hideFunnelRing(now: false); return }
        funnelRingHideTask?.cancel()
        if funnelRing.superview == nil { funnelRingShownAt = Date() }
        placeFunnelRing(spot)
    }

    private func placeFunnelRing(_ spot: FunnelSpot) {
        let sv = webView.scrollView
        let zoom = sv.zoomScale
        // 말머리 줄은 화면 위에 붙는 줄: 원래 자리보다 아래로 스크롤했으면 보이는 화면 맨 위에 있음
        let visibleTop = sv.contentOffset.y + sv.adjustedContentInset.top
        funnelRing.center = CGPoint(x: spot.x * zoom, y: max(spot.top * zoom, visibleTop) + spot.dy * zoom)
        funnelRing.color = spot.dark ? DCTheme.current.accentDark : DCTheme.current.accentLight
        if funnelRing.superview !== sv { sv.addSubview(funnelRing) }
        sv.bringSubviewToFront(funnelRing)
        funnelRing.spin()
    }

    /// now가 아니면, 빠른 불러오기에도 눈에 보이도록 최소 시간은 채우고 치움
    private func hideFunnelRing(now: Bool) {
        funnelRingHideTask?.cancel()
        guard funnelRing.superview != nil else { return }
        let left = now ? 0 : FunnelRingView.minimumVisible - Date().timeIntervalSince(funnelRingShownAt)
        guard left > 0 else { funnelRing.removeFromSuperview(); return }
        funnelRingHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled, let self, !self.webView.isLoading else { return }
            self.funnelRing.removeFromSuperview()
        }
    }

    // MARK: - 공유

    /// 공유 창 띄우기. 아이패드에서는 화면 오른쪽 위(⋮ 버튼 근처)를 가리키는 말풍선으로
    /// 공유 진단 기록 (페이지 구조 진단용)
    private var lastShareDiag: String = "없음"

    func share(_ url: URL) {
        Task {
            try? await Task.sleep(for: .milliseconds(300))   // ⋮ 메뉴가 다 닫힌 뒤에 띄움
            // 팝오버/시트 닫힘 애니메이션이 아직 진행 중이면 끝날 때까지 최대 1초 대기
            for _ in 0..<20 {
                guard let top = activeTopController(), top.isBeingDismissed || top.isBeingPresented else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            presentShare(url)
        }
    }

    private func presentShare(_ url: URL) {
        guard let vc = presenter() else {
            lastShareDiag = "실패(presenter=nil, win=\(webView.window != nil), url=\(url.absoluteString))"
            return
        }
        let ac = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = ac.popoverPresentationController {
            let host = vc.view ?? webView
            pop.sourceView = host
            pop.sourceRect = CGRect(x: host.bounds.maxX - 40, y: host.safeAreaInsets.top, width: 1, height: 1)
            pop.permittedArrowDirections = .up
        }
        lastShareDiag = "성공(vc=\(type(of: vc)), win=\(vc.view.window != nil), url=\(url.absoluteString))"
        vc.present(ac, animated: true)
    }

    // MARK: - 기본 조작

    /// 페이지 위에 떠 있는 하단 바 높이만큼 아래 스크롤 여백 (화면 아래 안전 영역은 웹뷰가 따로 더함)
    func setBottomBarInset(_ h: CGFloat) {
        let sv = webView.scrollView
        guard abs(sv.contentInset.bottom - h) > 0.5 else { return }
        sv.contentInset.bottom = h
        sv.verticalScrollIndicatorInsets.bottom = h
    }

    func load(_ url: URL) { webView.load(URLRequest(url: url)) }
    /// 댓글 링크 선택 창에서 '대댓글 달기'
    // MARK: - 앱 댓글 입력창

    private func composeArgs(_ s: CommentComposeSession) -> [String: Any] {
        ["p": ["text": s.text, "nick": s.nick, "pw": s.pw, "code": s.code, "reply": s.isReply, "ch": s.replyCh, "replyNick": s.replyNick]]
    }

    /// 지금 보는 페이지의 갤러리 ID (글쓰기·글·목록 모두)
    var currentGalleryID: String? {
        guard let url = webView.url else { return nil }
        return AutoImageStore.writeGalleryID(from: url) ?? Gallery.parse(url)?.id
    }

    /// 페이지가 다시 불려와 댓글칸이 새로 생겼으면(대댓글은 답글 칸을 다시 열어) 입력창을 새 칸에 연결
    func reattachCompose(_ s: CommentComposeSession) async {
        _ = await call("return window.__dcapp ? await window.__dcapp.ensureReplyTarget(p) : false;", composeArgs(s))
    }

    /// 입력창의 내용을 디시 댓글 양식에 채우고 등록 버튼을 누름
    /// 댓글을 보낸 뒤 응답이 끝내 안 오면 입력창을 다시 쓸 수 있게 풀어 주는 시간
    /// (보안 확인 대기 최대 50초 + 등록 요청 최대 20초 + 여유 5초. 정상 응답·오류는 그보다 먼저 'cmtdone'으로 풀림)
    static let commentSendFallback: Duration = .seconds(75)

    func submitComment() {
        guard let s = commentCompose, !s.sending else { return }
        let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { showToast("내용을 입력해 주세요"); return }
        if s.anon {
            if s.nick.trimmingCharacters(in: .whitespaces).isEmpty { showToast("닉네임을 입력해 주세요"); return }
            if s.pw.isEmpty { showToast("비밀번호를 입력해 주세요"); return }
            AnonStore.update(gallery: currentGalleryID, nick: s.nickLocked ? nil : s.nick, password: s.pw)
            applyFilters()
        }
        if s.hasCode && s.code.trimmingCharacters(in: .whitespaces).isEmpty { showToast("코드를 입력해 주세요"); return }
        s.sending = true
        Task {
            await reattachCompose(s)
            if s.leftPage { return }      // 보내기 전에 다른 글로 감 → 새 글의 댓글칸에 올리지 않음 (안내·보관은 이동할 때 함)
            let r = await call("return window.__dcapp ? window.__dcapp.cmtSubmit(p) : 'none';", composeArgs(s)) as? String
            if s.leftPage { return }
            switch r {
            case "sent":
                // 성공하면 'cmtok'으로 닫힘. 응답이 없으면(디시가 입력 오류 안내만 띄운 경우 등) 입력창을 다시 쓸 수 있게
                try? await Task.sleep(for: Self.commentSendFallback)
                if commentCompose === s { s.sending = false }
            case "tswait", "tserror":
                s.sending = false
                showToast(Self.tsWaitToast(r))
            case "notready":
                s.sending = false
                showToast("댓글 기능을 아직 준비 중이에요. 잠시 뒤 다시 눌러 주세요")
            case "check":
                showToast("Cloudflare 체크박스를 눌러 주세요\n체크하면 이어서 자동으로 등록해요")
                closeComposerForCheck(clearDraft: false)
            default:
                s.sending = false
                showToast("댓글 칸을 못 찾았어요. 댓글을 다시 눌러 주세요")
            }
        }
    }

    // MARK: 댓글 등록을 앱이 보내기 (글을 옮겨도 끊기지 않게)

    /// 앱이 보내고 있는 댓글 등록
    private var sendingComments: Set<String> = []
    /// 보낸 페이지를 벗어난 뒤 끝난 등록의 결과 (뒤로 가기로 그 페이지가 되살아나면 알려 줌)
    private var finishedComments: [String: CommentSendResult] = [:]

    /// 등록 중인 입력창을 두고 다른 글로 감
    private func leaveSendingComposer(_ c: CommentComposeSession) {
        c.leftPage = true
        commentCompose = nil
        if c.jobID != nil {
            showToast("댓글은 계속 등록하고 있어요")
        } else {
            // 아직 보내기 전(보안 확인 대기)이거나 429로 다시 누르던 중 → 이어 갈 페이지가 없어짐
            CommentDraftStore.save(c)
            showToast(isRetryingComment
                      ? "글을 옮겨 댓글 다시 시도를 멈췄어요\n쓰던 내용은 보관했어요"
                      : "댓글을 보내기 전에 글을 옮겨 등록하지 않았어요\n쓰던 내용은 보관했어요")
        }
    }

    /// 페이지가 넘긴 댓글 등록을 앱이 보냄. 화면이 바뀌거나 닫혀도 끝까지 보내도록 작업이 이 객체를 붙잡고 있음
    private func sendCommentInBackground(_ body: [String: Any]) {
        guard let id = body["id"] as? String, !sendingComments.contains(id),
              let page = (body["page"] as? String).flatMap({ URL(string: $0) }),
              page.scheme == "https", page.host == "m.dcinside.com",
              let payload = body["body"] as? String else { return }
        let job = CommentSendJob(pageURL: page, userAgent: body["ua"] as? String ?? "",
                                 headers: body["headers"] as? [String: String] ?? [:], body: payload,
                                 setsCheckCookie: body["chk"] as? Bool ?? false)
        let composer = commentCompose.flatMap { $0.pageKey == CommentDraftStore.pageKey(page) ? $0 : nil }
        let account = CredentialStore.currentAccountID      // 보내는 동안 계정을 바꿔도 보낸 계정으로 기록
        let dataStore = webView.configuration.websiteDataStore
        let background = BackgroundTaskBox("dcapp.comment")      // 앱을 잠깐 벗어나도 마저 보냄
        sendingComments.insert(id)
        backgroundCommentStatus = "댓글 등록 중…"
        composer?.jobID = id
        Task {
            let result = await CommentSender.send(job, dataStore: dataStore) { [weak self] status in
                self?.backgroundCommentStatus = status
            }
            await finishComment(id, job: job, result: result, info: body, composer: composer, account: account)
            background.end()
        }
    }

    // MARK: 추천·비추천 백그라운드 전송

    private var sendingVotes: Set<String> = []

    private func sendVoteInBackground(_ body: [String: Any]) {
        guard let page = (body["page"] as? String).flatMap({ URL(string: $0) }),
              page.scheme == "https", page.host == "m.dcinside.com",
              let kind = body["kind"] as? String, kind == "recommend_join" || kind == "nonrecommend_join",
              let payload = body["body"] as? String else { return }
        let key = kind + "|" + page.absoluteString
        guard !sendingVotes.contains(key) else { return }      // 같은 글의 같은 버튼 중복 요청 방지
        sendingVotes.insert(key)
        let job = VoteSendJob(pageURL: page, userAgent: body["ua"] as? String ?? "", csrf: body["csrf"] as? String ?? "",
                              kind: kind, body: payload)
        let label = kind == "nonrecommend_join" ? "비추천" : "추천"
        let dataStore = webView.configuration.websiteDataStore
        let background = BackgroundTaskBox("dcapp.vote")      // 앱을 잠깐 벗어나도 마저 보냄
        Task {
            let result = await VoteSender.send(job, dataStore: dataStore) { [weak self] status in
                guard let self, self.webView.url == page else { return }
                self.showToast(status, seconds: 1.5)
            }
            sendingVotes.remove(key)
            let samePage = webView.url?.absoluteString == page.absoluteString
            // 연결이 계속 안 되거나 요청 자체를 거절당하면: 같은 글에 있을 때만 디시 버튼을 직접 누르게 넘김
            let fallback = samePage && (result.status == 0 || result.status == 403 || result.status == 401 || result.status == 419)
            let p: [String: Any] = ["page": page.absoluteString, "kind": kind, "status": result.status, "text": result.text,
                                    "fallback": fallback]
            let delivered = (await call("return window.__dcapp && window.__dcapp.nativeVoteDone ? window.__dcapp.nativeVoteDone(p) : false;", ["p": p]) as? Bool) == true
            background.end()
            if fallback && delivered { return }
            if result.succeeded {
                if !delivered { showToast(label + "했어요") }
                return
            }
            if result.needsCaptcha && delivered { return }      // 페이지가 코드 칸을 띄움
            let reason = result.cause.isEmpty
                ? (result.gaveUp429 || result.status == 429 ? "요청이 많아 \(label)하지 못했어요\n잠시 뒤 다시 눌러 주세요" : "\(label)하지 못했어요 (\(result.status))")
                : "\(label)하지 못했어요\n" + result.cause
            if delivered || samePage { showToast(reason, seconds: 4) }
            else { showToast(reason + "\n탭해서 해당 글로 이동", seconds: 8) { [weak self] in self?.load(page) } }
        }
    }

    /// 보낸 페이지에 결과를 돌려줌. 그 페이지가 남아 있으면 true
    private func deliverCommentResult(_ id: String, _ r: CommentSendResult, late: Bool) async -> Bool {
        let p: [String: Any] = ["id": id, "status": r.status, "text": r.text, "contentType": r.contentType,
                                "key": r.blockKey, "late": late, "exhausted429": r.exhausted429]
        return (await call("return window.__dcapp ? window.__dcapp.nativeCmtDone(p) : false;", ["p": p]) as? Bool) == true
    }

    private func finishComment(_ id: String, job: CommentSendJob, result: CommentSendResult, info: [String: Any],
                               composer: CommentComposeSession?, account: String?) async {
        sendingComments.remove(id)
        if sendingComments.isEmpty { backgroundCommentStatus = nil }
        if composer?.jobID == id { composer?.jobID = nil }
        if result.rejected {      // 앱이 보내는 방식이 막힘 → 다음부터는 예전처럼 페이지가 보냄
            BackgroundComment.rejected = true
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        }
        let key = PostKey.from(job.pageURL)
        let samePost = key != nil
            ? webView.url.flatMap { PostKey.from($0) } == key
            : CommentDraftStore.pageKey(webView.url) == CommentDraftStore.pageKey(job.pageURL)
        // 전송 쪽(CommentSender)이 이미 점점 늘어나는 간격으로 오래 재시도한 뒤에도 429·연결 오류로 끝났을 때만, 마지막으로 한 번 세션(쿠키·CSRF)을 갱신하고 다시 보냄.
        // 갱신은 숨은 웹뷰로 원글을 한 번 받는 것뿐 (보던 화면은 건드리지 않음. 새로고침을 거듭하면 요청만 늘어 제한이 길어짐)
        let reload429Retries = info["reload429Retries"] as? Int ?? 0
        let retryableCommentFailure = !result.succeeded && (result.exhausted429 || result.status == 429 || result.status == 0 || result.status >= 500)
        if retryableCommentFailure && reload429Retries < 1 {
            let nextTry = reload429Retries + 1
            let store = webView.configuration.websiteDataStore
            sendingComments.insert(id)
            composer?.jobID = id
            backgroundCommentStatus = "세션 갱신 후 댓글 재시도 중…"
            let bg = BackgroundTaskBox("dcapp.comment.reload429")
            Task { @MainActor in
                var updatedJob = job
                try? await Task.sleep(for: .seconds(3))      // 제한이 풀리도록 잠깐 쉬었다가 갱신
                if let csrf = await CommentSender.refreshPageAndCSRF(url: job.pageURL, dataStore: store, userAgent: job.userAgent) {
                    updatedJob.headers["X-CSRF-TOKEN"] = csrf
                }
                var updatedInfo = info
                updatedInfo["reload429Retries"] = nextTry
                let retryResult = await CommentSender.send(updatedJob, dataStore: store) { [weak self] status in
                    self?.backgroundCommentStatus = status
                }
                await self.finishComment(id, job: updatedJob, result: retryResult, info: updatedInfo, composer: composer, account: account)
                bg.end()
            }
            return
        }
        // 다른 글로 넘어가는 중이면 옛 페이지는 화면 정리만 하게 함(late) — 알림·작성 기록은 앱이 함 (두 번 기록되지 않게)
        let delivered = await deliverCommentResult(id, result, late: !samePost)
        if delivered && samePost {      // 화면 처리(입력창 닫기·목록 새로 받기·실패 안내·429 재시도)는 페이지가 함
            if result.rejected { showToast("댓글이 등록되지 않았어요\n다시 등록을 눌러 주세요") }
            else if result.exhausted429 { showToast("요청이 많아 댓글 등록이 제한됐어요\n잠시 후 다시 시도해 주세요") }
            else if !result.succeeded, !result.failureCause.isEmpty,
                    result.failureCause != "captcha", !result.failureCause.contains("코드") {
                showToast(result.failureCause)
            }
            return
        }
        // 보낸 페이지를 벗어남(다른 글로 감·새로고침) → 앱이 마무리
        if !delivered {
            finishedComments[id] = result
            while finishedComments.count > 5, let old = finishedComments.keys.first(where: { $0 != id }) {
                finishedComments[old] = nil
            }
        }
        // 같은 글을 새로고침해 입력창이 남아 있으면: 성공하면 닫고, 실패하면 다시 누를 수 있게
        if let composer, commentCompose === composer {
            if result.succeeded { withAnimation(.easeOut(duration: 0.2)) { commentCompose = nil } }
            else { composer.sending = false }
        }
        let memo = info["memo"] as? String ?? ""
        let isDccon = info["dccon"] as? Bool ?? false
        // 보관 위치: 앱 입력창에서 보냈으면 그 칸, 웹 댓글칸에서 보냈으면 본댓글만
        let draftKey = composer?.draftKey
            ?? ((info["mode"] as? String) == "com_write" ? CommentDraftStore.draftKey(url: job.pageURL, isReply: false, replyNick: "") : "")
        if result.succeeded {
            CommentDraftStore.remove(draftKey)
            commentCarry = nil
            if let key {
                let who = WriterIdentity(account: account, nick: account == nil ? (info["nick"] as? String) : nil, ip: nil)
                let title = info["title"] as? String ?? ""
                WrittenStore.shared.add(WrittenItem(kind: .comment, key: key, title: title.isEmpty ? "(제목 없음)" : title,
                                                    snippet: isDccon && memo.isEmpty ? "(디시콘)" : String(memo.prefix(80)),
                                                    date: Date(), who: who))
            }
            showToast("댓글이 등록됐어요")
            if samePost { _ = await call("return window.__dcapp ? window.__dcapp.refreshComments() : 'none';") }
            return
        }
        // 실패: 쓴 글은 잃지 않게 보관
        let typed = composer.map { $0.text.isEmpty ? memo : $0.text } ?? memo
        var kept = false
        if !isDccon && !draftKey.isEmpty && !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            CommentDraftStore.save(key: draftKey, text: typed)
            kept = true
        }
        let reason: String
        var title = "댓글이 등록되지 않았어요"
        switch result.status {
        case 0:
            title = "댓글이 등록됐는지 확인하지 못했어요"
            reason = "연결이 끊기거나 시간이 넘었어요. 그 글에서 확인해 주세요"
        case 429: reason = "디시가 요청을 잠시 막았어요(429)"
        case 200 where result.failureCause == "captcha": reason = "보안 코드를 입력해야 해요"
        case 200 where !result.failureCause.isEmpty: reason = result.failureCause
        default: reason = "서버가 받지 않았어요 (\(result.status))"
        }
        let detail = title + "\n" + reason + (kept ? "\n쓴 내용은 보관했어요" : "")
        if samePost {
            showToast(detail, seconds: 6)
        } else {
            // 다른 글로 옮긴 뒤 실패: 눌러서 그 글로 돌아감
            let page = job.pageURL
            showToast(detail + "\n탭해서 해당 글로 이동", seconds: 8) { [weak self] in self?.load(page) }
        }
    }

    /// Cloudflare 체크를 눌러야 할 때: 앱 입력창을 내리고 키보드도 내려서 페이지의 체크박스가 가려지지 않게 함
    /// clearDraft: 쓰던 글이 디시 댓글 칸에 이미 옮겨져 있어 보관본을 지워도 될 때 (등록을 누른 뒤)
    func closeComposerForCheck(clearDraft: Bool) {
        guard commentCompose != nil else { return }
        if clearDraft, let k = commentCompose?.draftKey { CommentDraftStore.remove(k) }
        commentCarry = nil
        withAnimation(.easeOut(duration: 0.2)) { commentCompose = nil }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// 입력창 닫기 (내용은 디시 댓글 칸에 채워 둠)
    func closeCommentCompose(sync: Bool) {
        guard let s = commentCompose else { return }
        CommentDraftStore.remove(s.draftKey)   // 직접 닫은 글은 웹 댓글칸에 옮겨 두므로 따로 보관한 것은 지움
        // 쓰다 바깥을 눌러 닫은 글: 같은 글 안에서 곧바로 다른 댓글을 눌러 새 입력창이 열리면 그 글을 옮겨 줌 (10분 안)
        if !s.sending, !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commentCarry = (s.text, s.code, s.pageKey, Date())
        }
        if sync && !s.sending {
            Task {
                await reattachCompose(s)
                _ = await call("return window.__dcapp ? window.__dcapp.composeSync(p) : false;", composeArgs(s))
            }
        }
        withAnimation(.easeOut(duration: 0.2)) { commentCompose = nil }
    }

    /// 유동이면 닉네임·비밀번호, 코드칸이 있으면 코드를 확인하고 기억 (안 맞으면 안내하고 false)
    private func commentIdentityOK(_ s: CommentComposeSession) -> Bool {
        if s.anon {
            if s.nick.trimmingCharacters(in: .whitespaces).isEmpty { showToast("닉네임을 입력해 주세요"); return false }
            if s.pw.isEmpty { showToast("비밀번호를 입력해 주세요"); return false }
            AnonStore.update(gallery: currentGalleryID, nick: s.nickLocked ? nil : s.nick, password: s.pw)
            applyFilters()
        }
        if s.hasCode && s.code.trimmingCharacters(in: .whitespaces).isEmpty { showToast("코드를 입력해 주세요"); return false }
        return true
    }

    // MARK: 글자콘 댓글 (디시의 글자콘 창을 화면 밖에서 열어 두고 앱이 조작)

    func txtconOpen() async -> TxtconInfo? {
        if let s = commentCompose { await reattachCompose(s) }
        guard let r = await call("return window.__dcapp ? await window.__dcapp.txtconOpen() : null;") as? [String: Any] else { return nil }
        func colors(_ key: String) -> [TxtconColor] {
            (r[key] as? [[String: Any]] ?? []).map { TxtconColor(hex: $0["hex"] as? String ?? "ffffff", on: $0["on"] as? Bool ?? false) }
        }
        return TxtconInfo(bg: colors("bg"), font: colors("font"), recent: r["recent"] as? [String] ?? [],
                          max: (r["max"] as? NSNumber)?.intValue ?? 20)
    }

    /// 입력한 글자를 글자콘 창에 넣고, 디시가 걸러 낸 결과(글자수·글자 제한)를 돌려받음
    func txtconSetText(_ t: String) async -> String {
        await call("return window.__dcapp ? window.__dcapp.txtconSetText(t) : t;", ["t": t]) as? String ?? t
    }

    func txtconSetColor(_ kind: String, _ hex: String) {
        Task { _ = await call("return window.__dcapp ? window.__dcapp.txtconSetColor(k, h) : false;", ["k": kind, "h": hex]) }
    }

    func txtconClose() {
        Task { _ = await call("return window.__dcapp ? window.__dcapp.txtconClose() : false;") }
    }

    func sendCommentTxtcon() async -> Bool {
        guard let s = commentCompose, !s.sending, commentIdentityOK(s) else { return false }
        s.sending = true
        await reattachCompose(s)
        if s.leftPage { return false }
        let r = await call("return window.__dcapp ? window.__dcapp.txtconSend(p) : 'none';",
                           ["p": ["nick": s.nick, "pw": s.pw, "code": s.code]]) as? String ?? "none"
        if s.leftPage { return false }
        switch r {
        case "sent":
            Task {
                try? await Task.sleep(for: Self.commentSendFallback)
                if commentCompose === s { s.sending = false }
            }
            return true
        case "tswait", "tserror":
            s.sending = false
            showToast(Self.tsWaitToast(r))
        case "notready":
            s.sending = false
            showToast("댓글 기능을 아직 준비 중이에요. 잠시 뒤 다시 눌러 주세요")
        case "check":
            showToast("Cloudflare 체크박스를 누른 뒤 글자콘을 다시 등록해 주세요")
            closeComposerForCheck(clearDraft: false)
        default:
            s.sending = false
            showToast("글자콘을 올리지 못했어요")
        }
        return false
    }

    /// 대왕콘 사용권 상태 (조건을 채웠으면 디시가 이 조회에서 바로 발급). 확인 실패면 nil
    func dcconBigStatus() async -> DcconBigStatus? {
        guard let d = await call("return window.__dcapp ? await window.__dcapp.dcconBigStatus() : null;") as? [String: Any] else { return nil }
        func int(_ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }
        return DcconBigStatus(loggedIn: d["loggedIn"] as? Bool ?? false, issued: d["issued"] as? Bool ?? false, ok: d["ok"] as? Bool ?? false,
                              expire: int("expire"), cause: d["cause"] as? String ?? "",
                              articles: int("articles"), comments: int("comments"),
                              articleLimit: int("articleLimit"), commentLimit: int("commentLimit"), days: int("days"))
    }

    /// 앱 입력창에서 고른 디시콘을 바로 댓글로 등록 (디시콘 댓글은 글자 없이 디시콘만 올라감)
    /// `first`가 있으면 더블콘(두 개를 한 댓글에), `big`이면 대왕콘
    func sendCommentDccon(_ item: DcconItem, first: DcconItem? = nil, big: Bool = false) async -> Bool {
        guard let s = commentCompose, !s.sending, commentIdentityOK(s) else { return false }
        s.sending = true
        await reattachCompose(s)
        if s.leftPage { return false }
        var opt: [String: Any] = ["big": big]
        if let first { opt["first"] = ["pkg": first.pkg, "detail": first.detail] }
        let args: [String: Any] = ["p": ["nick": s.nick, "pw": s.pw, "code": s.code], "k": item.pkg, "d": item.detail, "o": opt]
        let r = await call("return window.__dcapp ? window.__dcapp.composeDcconSend(p, k, d, o) : 'none';", args) as? String ?? "none"
        if s.leftPage { return false }
        if r == "sent" { RecentDccon.add([first, item].compactMap { $0 }) }
        switch r {
        case "sent":
            Task {
                // 성공하면 'cmtok'으로 닫힘. 응답이 없으면 입력창을 다시 쓸 수 있게
                try? await Task.sleep(for: Self.commentSendFallback)
                if commentCompose === s { s.sending = false }
            }
            return true
        case "tswait", "tserror":
            s.sending = false
            showToast(Self.tsWaitToast(r))
        case "notready":
            s.sending = false
            showToast("댓글 기능을 아직 준비 중이에요. 잠시 뒤 다시 눌러 주세요")
        case "check":
            showToast("Cloudflare 체크박스를 누른 뒤 디시콘을 다시 골라 주세요")
            closeComposerForCheck(clearDraft: false)
        default:
            s.sending = false
            showToast("디시콘을 올리지 못했어요")
        }
        return false
    }

    /// 컨트롤바 '댓글작성': 글 아래 댓글 칸을 누른 것과 같이 앱 댓글 입력창을 연다
    func openCommentComposer() {
        Task { _ = await call("return window.__dcapp ? window.__dcapp.focusCommentInput() : false;") }
    }

    /// 여러 링크 중 하나를 고름 → 창이 닫힌 뒤 그 링크의 선택 창을 다시 띄움
    func chooseCommentLink(_ url: URL) {
        commentLinkChoices = []
        commentLink = nil
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            commentLink = url
        }
    }

    func replyToPendingComment() {
        commentLink = nil
        commentLinkChoices = []
        Task { _ = await call("return window.__dcapp ? window.__dcapp.replyPending() : false;") }
    }
    /// 뒤로가기: 지나온 페이지를 거꾸로 짚어서 '돌아갈 만한' 가장 최근 페이지로 바로 감
    func goBack() {
        if backToPageBelow() { return }
        if let target = backTarget() { _ = webView.go(to: target) } else { _ = webView.goBack() }
    }

    /// 돌아갈 페이지 — 건너뛰는 것: 로그인 창(msign), 지금과 같은 주소(로그인 뒤 되돌아온 같은 글 등),
    /// 글쓰기 화면(글을 올린 뒤에 뒤로 가면 다시 글쓰기가 뜨지 않게, 지금이 글쓰기 화면이 아닐 때만)
    private func backTarget() -> WKBackForwardListItem? {
        func isWrite(_ url: URL) -> Bool { AutoImageStore.writeGalleryID(from: url) != nil }
        func plain(_ url: URL) -> String {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
            c?.fragment = nil
            return c?.string ?? url.absoluteString
        }
        let current = webView.url
        let skipWrite = current.map { !isWrite($0) } ?? true
        return webView.backForwardList.backList.reversed().first { item in       // 최근 것부터
            if item.url.host == DC.loginHost { return false }
            if let current, plain(item.url) == plain(current) { return false }
            if skipWrite && isWrite(item.url) { return false }
            return true
        }
    }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    /// 더 많이 끌어 iOS 새로고침 표시(톱니바퀴)가 걸린 경우: 톱니바퀴와 그 여백은 바로 거둠
    /// (불러오는 중인 것은 필터 버튼의 링과 제목 옆 표시가 알려 줌). 이미 위에서 새로고침했으면 한 번 더 하지 않음
    @objc private func refreshControlPulled() {
        if !pullFired {
            pullFired = true
            handlePullToRefresh()
        }
        Task { @MainActor [weak self] in self?.endRefreshing() }      // 알림을 보낸 쪽이 마무리된 직후에
    }

    /// 당겨서 새로고침: 글 목록은 주소에서 page만 뗀 1페이지를 다시 연다 (말머리·개념글·검색 조건은 유지)
    /// 더보기·끌어올리기로 이어 붙이면 디시가 주소를 page=N으로 바꾸는데(pushState), 그 주소를 reload()로 다시 열면
    /// 2페이지부터 보이는 일이 생김. 그래서 목록 페이지에서는 page 값과 상관없이 항상 page를 뗀 주소로 새로 불러옴
    private func handlePullToRefresh() {
        if isGalleryListPage, let url = webView.url,
           var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let rest = (c.queryItems ?? []).filter { $0.name != "page" }
            c.queryItems = rest.isEmpty ? nil : rest
            c.fragment = nil
            if let first = c.url {
                webView.load(URLRequest(url: first, cachePolicy: .reloadRevalidatingCacheData))
                return
            }
        }
        webView.reload()
    }

    private var swipeStartX: CGFloat = 0

    /// 갤러리 목록 화면에서 스와이프했을 때 할 일 (메인 화면에서는 "갤러리" 창 열기)
    var onGallerySwipe: (() -> Void)?
    /// 분할 화면: 글 주소로 가는 이동을 오른쪽(글) 화면이 대신 열 때 (true면 이 화면은 이동하지 않음)
    var postInterceptor: ((URL) -> Bool)?
    /// 분할 화면의 왼쪽에 글이 열렸을 때 (오른쪽으로 옮기기 위해)
    var postLanded: ((URL) -> Void)?
    /// 분할 화면의 글 수정을 등록한 뒤, 디시가 글 목록으로 보내면 수정한 글로 다시 가기 위한 기억
    private var pendingModifyReturn: (url: URL, at: Date)?
    /// 분할 화면: 새 글을 등록하고 목록으로 돌아오면 그 글을 오른쪽에서 열기 위한 연결 (true면 처리함)
    var openWrittenPost: ((URL) -> Bool)?
    /// 분할 화면에서 접어 오른쪽 글 화면을 한 화면으로 쓰는 중, 글에서 뒤로 가면 (글끼리 거슬러 가지 않고) 목록 화면으로 — true면 처리함
    var backToListHandler: (() -> Bool)?
    /// 분할 화면 오른쪽(글) 화면의 '글목록' 버튼: 왼쪽 목록 화면을 이 글의 갤러리 목록으로 (url = 그 갤러리 목록 주소)
    var showListInMain: ((URL) -> Void)?
    static let postReadNotification = Notification.Name("DCPostRead")
    /// 분할 화면의 오른쪽(글) 화면인지 — 뒤로 갈 곳이 없어도 글 목록으로 가지 않음
    var isDetailPane = false {
        didSet {
            guard oldValue != isDetailPane else { return }
            installUserScript()   // 다음 페이지부터
            webView.evaluateJavaScript("window.__dcapp && window.__dcapp.setConfig(\(scriptConfigJSON)); true", completionHandler: nil)
        }
    }
    /// 분할 화면의 왼쪽(목록) 화면인지 — 오른쪽 화면 끝에 닿지 않으므로 오른쪽 안전영역 여백을 붙이지 않음
    var isSplitListPane = false {
        didSet {
            guard oldValue != isSplitListPane else { return }
            installUserScript()
            pushDuoFlags()
        }
    }
    private var scriptConfigJSON: String { FilterStore.shared.scriptConfig(detailPane: isDetailPane, duo: duoFlags) }

    /// 듀오 옆 세로 줄 여백을 이 화면에 붙일지. 창 전체가 아니라 이 화면이 줄 쪽 끝에 닿는지로 정함
    /// (분할 화면의 왼쪽 목록은 오른쪽 끝에 닿지 않음 → 옆 줄 여백을 붙이면 오른쪽 요소가 안전 영역만큼 밀림)
    struct DuoFlags: Equatable {
        let col: Bool      // 옆 세로 줄 여백 (줄 쪽 끝에 닿을 때)
        let flip: Bool     // 줄이 왼쪽에 있음 (뒤집힌 여백)
        let flipR: Bool    // 뒤집힌 줄의 오른쪽 여백 (오른쪽 끝에도 닿을 때)
    }

    var duoFlags: DuoFlags {
        let (left, right): (Bool, Bool)
        if isSplitListPane {
            (left, right) = (true, false)
        } else if isDetailPane {
            (left, right) = (false, true)
        } else {
            (left, right) = screenEdgeContact()
        }
        let flipped = BrowserView.windowLeftColumn
        let col = BrowserView.hasSideColumnOnly && (flipped ? left : right)
        let flip = flipped && left
        return DuoFlags(col: col, flip: flip, flipR: flip && right)
    }

    /// 이 웹 화면의 왼쪽·오른쪽이 화면(창의 안전 영역) 끝에 닿아 있는지. 창을 알 수 없으면 둘 다 닿은 것으로 봄
    private func screenEdgeContact() -> (left: Bool, right: Bool) {
        guard let win = webView.window else { return (true, true) }
        let f = webView.convert(webView.bounds, to: win)
        let safe = win.safeAreaInsets
        return (f.minX <= win.bounds.minX + safe.left + 2, f.maxX >= win.bounds.maxX - safe.right - 2)
    }

    /// 화면 자리(분할·회전)가 바뀌면 여백 설정만 다시 보냄 (페이지는 새로 불러오지 않음)
    func pushDuoFlags() {
        let f = duoFlags
        webView.evaluateJavaScript("window.__dcapp && window.__dcapp.setDuo(\(f.col), \(f.flip), \(f.flipR)); true", completionHandler: nil)
    }

    /// 지금 화면이 갤러리 글 목록인지 (글 보기·글쓰기 화면은 아님)
    var isGalleryListPage: Bool {
        guard let url = webView.url, Gallery.parse(url) != nil else { return false }
        return SavedPostStore.postInfo(url) == nil && AutoImageStore.writeGalleryID(from: url) == nil
    }

    /// 지금 목록의 페이지 번호 (주소의 page=, 없으면 1)
    private var listPageNumber: Int {
        guard let url = webView.url,
              let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "page" })?.value,
              let n = Int(v) else { return 1 }
        return n
    }

    static var customSwipeEnabled: Bool {
        Profile.defaults.object(forKey: "fullSwipeBack") as? Bool ?? true
    }

    /// 스와이프 민감도 (설정 → 앱, 1 = 둔감 … 5 = 민감, 기본 3)
    /// distance: 이만큼 밀면 뒤로 / flickSpeed: 절반만 밀어도 이 속도 이상으로 튕기면 뒤로
    /// ratio: 가로로 민 거리가 세로의 몇 배 이상이어야 하는지 (클수록 위아래 스크롤과 덜 헷갈림)
    static var swipeThresholds: (distance: CGFloat, flickSpeed: CGFloat, ratio: CGFloat) {
        let level = min(5, max(1, Profile.defaults.object(forKey: "swipeSensitivity") as? Double ?? 3))
        let d = CGFloat(3 - level)                 // 둔감할수록 + , 민감할수록 -
        // 보통(3) = 지금까지 쓰던 값 (50pt / 초속 500 / 1.5배)
        return (distance: 50 * pow(2, d * 0.6),        // 매우 둔감 ≈115pt … 매우 민감 ≈22pt
                flickSpeed: 500 * pow(2, d * 0.4),     // ≈870 … ≈290
                ratio: max(1.1, 1.5 + d * 0.4))        // 2.3배 … 1.1배
    }

    @objc private func handleSwipe(_ g: UIPanGestureRecognizer) {
        if g.state == .began { swipeStartX = g.location(in: webView).x }
        guard g.state == .ended, Self.customSwipeEnabled else { return }
        // 화면 어디서 시작하든 오른쪽으로 쓸면 뒤로가기
        let t = g.translation(in: webView)
        let v = g.velocity(in: webView)
        let th = Self.swipeThresholds
        guard t.x > abs(t.y) * th.ratio,
              t.x > th.distance || (t.x > th.distance / 2 && v.x > th.flickSpeed) else { return }
        guard canSwipeBack else { return }
        Task {
            // 말머리 탭처럼 가로로 스크롤되는 곳에서 시작한 스와이프, 글자를 선택(드래그)하는 중의 스와이프는 무시
            let skip = await call("return window.__dcapp ? (window.__dcapp.lastTouchInHScroll() || window.__dcapp.textSelecting()) : false;") as? Bool ?? false
            guard !skip else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            swipeBack()
        }
    }

    // MARK: - '뒤로' 동작 (화면 쓸기와 키보드 모드의 뒤로가기 버튼·⌘[ 가 똑같이 씀)

    /// 말머리를 골라 본 글 목록이면 → 뒤로가기는 '전체' 말머리(1페이지)로
    private var allHeadURLOnBack: URL? {
        guard let url = webView.url, isGalleryListPage,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = c.queryItems ?? []
        if items.contains(where: { $0.name == "serval" || $0.name == "s_keyword" }) { return nil }   // 검색 결과는 제외
        guard let head = items.first(where: { $0.name == "headid" })?.value, !head.isEmpty else { return nil }
        let rest = items.filter { $0.name != "headid" && $0.name != "page" }
        c.queryItems = rest.isEmpty ? nil : rest
        c.fragment = nil
        return c.url
    }

    /// 갤러리 목록 1페이지('전체' 말머리)면 → 뒤로가기 대신 "갤러리" 창 열기 (2페이지부터는 뒤로가기)
    private var opensGalleriesOnBack: Bool {
        // 검색 결과 목록은 제외 (검색 전 목록으로 돌아가야 하므로 보통 뒤로가기)
        let q = webView.url?.query ?? ""
        let isSearch = q.contains("serval=") || q.contains("s_keyword=")
        return isGalleryListPage && !isSearch && listPageNumber <= 1 && onGallerySwipe != nil &&
            (Profile.defaults.object(forKey: "gallerySwipeOpensList") as? Bool ?? true)
    }

    /// 글 보는 중인지 (그 갤러리) — 돌아갈 페이지가 없을 때 목록 1페이지로 보내기 위함
    private var postGalleryOnBack: Gallery? {
        webView.url.flatMap { url -> Gallery? in
            guard SavedPostStore.postInfo(url) != nil, let g = Gallery.parse(url) else { return nil }
            return Gallery(galleryID: g.id, name: g.id, kind: g.kind)
        }
    }

    /// 개념글 목록 2페이지 이상이면 바로 앞 페이지 주소
    private var recommendPrevPageURL: URL? {
        guard let url = webView.url, url.query?.contains("recommend=1") == true,
              SavedPostStore.postInfo(url) == nil,
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let page = c.queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init), page > 1 else { return nil }
        c.queryItems = c.queryItems?.map { $0.name == "page" ? URLQueryItem(name: "page", value: String(page - 1)) : $0 }
        return c.url
    }

    /// 가려는 목록이 방금 지나온 화면이면 새로 열지 않고 그 화면으로 되돌아감 (새로 열면 보던 위치를 잃고 맨 위가 됨)
    private func openListGoingBack(_ url: URL) {
        /// 같은 목록인지: 갤러리와, 목록을 가르는 값(개념글·말머리·검색·페이지)만 비교 (주소의 /mgallery 여부·순서는 무시)
        func key(_ u: URL) -> String? {
            guard let g = Gallery.parse(u), SavedPostStore.postInfo(u) == nil, AutoImageStore.writeGalleryID(from: u) == nil else { return nil }
            let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func v(_ n: String) -> String { q.first { $0.name == n }?.value ?? "" }
            let page = v("page").isEmpty ? "1" : v("page")
            return "\(g.id)|\(g.kind)|\((u.query?.contains("recommend=1") == true))|\(v("headid"))\(v("search_head"))|\(v("serval"))\(v("s_keyword"))|\(page)"
        }
        if let target = backTarget(), let a = key(target.url), a == key(url) { goBack() } else { load(url) }
    }

    /// 지금 '뒤로' 할 수 있는 게 있는지
    var canSwipeBack: Bool {
        loadFailure?.backReturnsBelow == true || recommendPrevPageURL != nil || allHeadURLOnBack != nil || opensGalleriesOnBack || postGalleryOnBack != nil || backTarget() != nil
    }

    private var lastSwipeBackAt: Date = .distantPast

    /// 글 안의 링크(시리즈 등)를 눌러 넘어간 글들 → 뒤로 가면 목록이 아니라 링크를 누른 글로
    private var linkedPosts = Set<String>()

    private func noteLinkBetweenPosts(_ action: WKNavigationAction) {
        guard action.navigationType == .linkActivated, let to = action.request.url,
              let toKey = PostKey.from(to), let fromKey = webView.url.flatMap(PostKey.from), fromKey != toKey else { return }
        linkedPosts.insert(toKey)
    }

    /// 지금 글이 링크를 타고 온 글이고, 바로 뒤가 글이면 그 글로 돌아감
    private func backAlongPostLink() -> Bool {
        guard let key = webView.url.flatMap(PostKey.from), linkedPosts.contains(key),
              let target = backTarget(), PostKey.from(target.url) != nil else { return false }
        _ = webView.go(to: target)
        return true
    }

    func swipeBack() {
        // 스와이프·뒤로 버튼이 짧은 시간(0.35초) 안에 두 번 연달아 실행되어 이전 갤러리까지 한꺼번에 밀리는 현상 방지
        let now = Date()
        guard now.timeIntervalSince(lastSwipeBackAt) >= 0.35 else { return }
        lastSwipeBackAt = now
        if backToPageBelow() { return }
        if backAlongPostLink() { return }
        if let handler = backToListHandler, webView.url.flatMap({ PostKey.from($0) }) != nil, handler() { return }
        if isDetailPane {
            if webView.canGoBack { webView.goBack() }
            return
        }
        if let prev = recommendPrevPageURL {
            openListGoingBack(prev)        // 개념글 2페이지 이상 → 그 전 페이지 (전체글로 가지 않음)
        } else if let url = webView.url, url.query?.contains("recommend=1") == true,
           let g = Gallery.parse(url), SavedPostStore.postInfo(url) == nil {
            // 개념글 목록에서 → 같은 갤러리의 전체글로
            openListGoingBack(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
        } else if let all = allHeadURLOnBack {
            openListGoingBack(all)         // 다른 말머리 → '전체' 말머리로
        } else if opensGalleriesOnBack {
            onGallerySwipe?()
        } else if let g = postGalleryOnBack {
            if let target = backTarget() {
                let targetG = Gallery.parse(target.url)
                // targetG.id는 갤러리 아이디만, g.id는 "종류:아이디" → 아이디와 종류를 따로 비교
                let isSameGallery = targetG?.id == g.galleryID && targetG?.kind == g.kind
                let targetQuery = target.url.query ?? ""
                let isSearchQuery = targetQuery.contains("serval=")
                    || targetQuery.contains("s_keyword=")
                    || targetQuery.contains("s_type=")
                    || targetQuery.contains("s_pos=")
                let isSpecialSource = targetG?.id == "dcbest"
                    || target.url.path.hasPrefix("/search")
                    || target.url.host?.hasPrefix("search.") == true
                    || isSearchQuery
                    || target.url.path.contains("/gallog")
                    || Self.isDCHomeURL(target.url)
                if isSameGallery || isSpecialSource {
                    goBack()      // 보던 같은 갤러리 목록·실베·검색·갤로그·홈으로 정상 복귀
                } else {
                    // 알림·링크 등으로 다른 갤러리에서 바로 넘어온 글이면 이전에 들렀던 엉뚱한 갤러리가 아니라 현재 글의 갤러리 목록으로 이동
                    let fromRecommend = webView.url?.query?.contains("recommend=1") == true
                    load(fromRecommend ? g.recommendURL : g.url)
                }
            } else {
                // 돌아갈 곳이 없으면 (알림·링크로 바로 열었을 때 등) 갤러리 목록 1페이지로, 개념글에서 온 글이면 개념글로
                let fromRecommend = webView.url?.query?.contains("recommend=1") == true
                load(fromRecommend ? g.recommendURL : g.url)
            }
        } else {
            goBack()
        }
    }

    private func endRefreshing() {
        webView.scrollView.refreshControl?.endRefreshing()
    }

    /// 디시가 요청한 alert/confirm/prompt 창을 띄움. 닫히는 중인 팝업 위라서 안 뜨거나, 뜬 뒤 액션 없이 사라져도
    /// 반드시 한 번은 응답(giveUp)하게 함 — 응답이 없으면 웹 화면이 영영 멈춤(페이지 이동·새로고침 불가)
    private func presentPanel(_ alert: UIAlertController, giveUp: @escaping () -> Void) {
        Task { @MainActor in
            var shown = false
            for _ in 0..<8 {
                if let vc = presenter(), !vc.isBeingDismissed, !vc.isBeingPresented {
                    vc.present(alert, animated: true)
                    try? await Task.sleep(for: .milliseconds(350))
                    if alert.presentingViewController != nil || alert.isBeingPresented { shown = true; break }
                } else {
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            guard shown else { giveUp(); return }
            // 뜬 뒤 사용자가 누르지 않았는데 사라졌으면(부모 팝업이 닫히며 같이 사라짐 등) 응답 처리
            while true {
                try? await Task.sleep(for: .milliseconds(400))
                if alert.presentingViewController == nil && !alert.isBeingPresented && !alert.isBeingDismissed { giveUp(); return }
            }
        }
    }

    private func startNetworkMonitor() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            let kind = path.usesInterfaceType(.wifi) ? "wifi"
                : path.usesInterfaceType(.cellular) ? "cell" : "other"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let prev = self.lastNetworkKind
                self.lastNetworkKind = kind
                if let prev, prev != kind { Self.networkChangedSinceWrite = true }      // 글쓰기를 열지 않은 사이에 바뀐 것도 기억 (다음 글쓰기 진입 때 새로 받음)
                guard let prev, prev != kind,
                      let s = self.nativeWrite, !s.submitting, !s.showingWeb,
                      let cur = self.webView.url,
                      AutoImageStore.writeGalleryID(from: cur) == s.galleryID else { return }
                self.nativeWriteNeedsReread = true
                self.webView.reload()
            }
        }
        m.start(queue: DispatchQueue.global(qos: .utility))
        pathMonitor = m
    }

    deinit { pathMonitor?.cancel() }

    private func activeWindowRoot() -> UIViewController? {
        if let root = webView.window?.rootViewController { return root }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return (active?.windows.first { $0.isKeyWindow } ?? active?.windows.first)?.rootViewController
    }

    private func activeTopController() -> UIViewController? {
        var top = activeWindowRoot()
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    private func presenter() -> UIViewController? {
        var top = activeWindowRoot()
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    // MARK: - 페이지 스크립트

    private func installUserScript() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        let source = "window.__DCAPP_CONFIG__ = \(scriptConfigJSON);\n" + ContentScript.source
        // 본문이 앱 스타일 없이 잠깐 보이는 것 막기 (문서 맨 처음에 본문을 가려 두고, 스타일이 붙으면 풂)
        controller.addUserScript(WKUserScript(source: ContentScript.preload, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // 알림 주소 찾기용 네트워크 기록 (페이지 맨 처음에 넣어야 처음부터 기록됨)
        controller.addUserScript(WKUserScript(source: "window.__dcappSplitDetail = \(isDetailPane);\n" + ContentScript.netLog, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // 웹페이지가 화면 옆 안전 영역(듀오의 시계·카메라 줄)을 비워두지 않고 끝까지 쓰도록
        controller.addUserScript(WKUserScript(source: Self.viewportFitCover, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        // 앱 자체 광고 차단 (광고 서버 요청 막기)
        AdBlock.apply(to: controller)
        appliedFilterVersion = AdFilterStore.shared.version      // 원격 필터가 바뀌면 다음 페이지 시작 때 다시 붙임
    }

    private static let viewportFitCover = #"""
(function () {
  var m = document.querySelector('meta[name="viewport"]');
  if (!m) {
    m = document.createElement('meta');
    m.name = 'viewport';
    m.content = 'width=device-width, initial-scale=1';
    (document.head || document.documentElement).appendChild(m);
  }
  if (!/viewport-fit/.test(m.content)) m.content += ', viewport-fit=cover';
})();
"""#

    /// 듀오 세로 줄이 왼쪽↔오른쪽으로 바뀌었을 때 지금 페이지의 글자 여백 방향을 바로 바꿈
    func setColumnFlip(_ on: Bool) {
        // 듀오 세로 줄 클래스는 페이지 설정(setConfig)이 정함 (가로 바일 때 줄 여백을 붙이지 않도록 여기서 직접 붙이지 않음)
        applyFilters()
    }

    /// 크기가 바뀐 뒤 웹 화면을 새 크기로 다시 배치 (돌린 뒤 비어 보이는 일 대비)
    func nudgeLayout() {
        // 웹뷰가 들어 있는 상자의 현재 크기에 맞추고, 웹 화면(스크롤 영역 포함)을 다시 배치
        if let sv = webView.superview { webView.frame = sv.bounds }
        webView.setNeedsLayout()
        webView.scrollView.setNeedsLayout()
        webView.evaluateJavaScript("window.dispatchEvent(new Event('resize')); true", completionHandler: nil)
        pushDuoFlags()   // 자리가 바뀌었으니 이 화면의 옆 줄 여백도 맞춤
        scheduleViewportCheck()
    }

    /// 회전·접기 직후 웹의 화면 높이(innerHeight)가 예전 값에 머물면 아래 고정 요소(댓글 입력 바 position:fixed;bottom:0)가
    /// 옛 높이에 붙어 화면 중간에 뜸 → 실제 웹뷰 높이와 비교해 어긋나 있으면 높이를 1pt 흔들어 WebKit이 새 크기를 다시 받게 함
    private var viewportCheckToken = UUID()
    private func scheduleViewportCheck() {
        let token = UUID()
        viewportCheckToken = token
        Task { @MainActor [weak self] in
            for ms in [250, 600, 1200, 2200] {
                try? await Task.sleep(for: .milliseconds(ms == 250 ? 250 : ms == 600 ? 350 : ms == 1200 ? 600 : 1000))
                guard let self, self.viewportCheckToken == token, self.webView.window != nil else { return }
                await self.fixStaleViewport()
            }
        }
    }

    private func fixStaleViewport() async {
        let sv = webView.scrollView
        let expected = webView.bounds.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom
        guard expected > 100,
              let inner = (await call("return window.innerHeight;") as? NSNumber)?.doubleValue else { return }
        guard abs(CGFloat(inner) - expected) > 24 else { return }      // 맞으면 그대로
        guard let box = webView.superview else { return }
        webView.frame = CGRect(x: 0, y: 0, width: box.bounds.width, height: box.bounds.height + 1)
        webView.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(60))
        webView.frame = box.bounds
        webView.layoutIfNeeded()
        _ = try? await webView.evaluateJavaScript("window.dispatchEvent(new Event('resize')); true")
    }

    /// 세로 컨트롤바가 웹 화면 위에 떠서 가리는 폭 (왼쪽/오른쪽) — 글 아래 수정·삭제 버튼 줄을 그만큼 비워 겹치지 않게
    private var barInsetL: CGFloat = 0
    private var barInsetR: CGFloat = 0
    func setBarInset(left: CGFloat, right: CGFloat) {
        guard left != barInsetL || right != barInsetR else { return }
        barInsetL = left; barInsetR = right
        applyBarInset()
    }
    func applyBarInset() {
        let js = "(function(l,r){var s=document.documentElement&&document.documentElement.style;if(!s)return;s.setProperty('--dcapp-bar-l',l+'px');s.setProperty('--dcapp-bar-r',r+'px');document.documentElement.classList.toggle('dcapp-barl',l>0);document.documentElement.classList.toggle('dcapp-barr',r>0);})(\(Int(barInsetL)),\(Int(barInsetR))); true"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 위쪽 상단바가 웹 화면을 덮는 높이 → 페이지의 고정 창(디시콘 정보 등)이 바 밑으로 잘리지 않게 --dcapp-top으로 넘김
    func syncTopInset() {
        let top = Int(webView.scrollView.adjustedContentInset.top.rounded())
        let js = "(function(t){var s=document.documentElement&&document.documentElement.style;if(!s)return;s.setProperty('--dcapp-top',t+'px');})(\(top)); true"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 길게 누른 디시콘이 속한 패키지. 못 찾으면 nil (하나만 차단하고 '전체'라고 하지 않음)
    /// ① 보던 페이지에서 디시 '디시콘 정보' 요청(getDcconDetail, mode=u) ② 안 되면 PC 디시콘 API(gall.dcinside.com/dccon/package_detail)
    func dcconPackage(forKey key: String) async -> (pkg: String, name: String, keys: [String])? {
        let r = await call("if (!window.__dcapp) return null; return await window.__dcapp.dcconPackageFor(key);", ["key": key])
        if let d = r as? [String: Any], let pkg = d["pkg"] as? String, !pkg.isEmpty,
           let keys = d["keys"] as? [String], !keys.isEmpty {
            return (pkg, d["name"] as? String ?? "", keys)
        }
        return await fetchDcconPackageFromGall(code: key)
    }

    /// DCRefresher-Reborn의 fetchDcconPackage와 동일하게 gall.dcinside.com/dccon/package_detail에 ci_t + code로 요청
    private func fetchDcconPackageFromGall(code: String) async -> (pkg: String, name: String, keys: [String])? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "https://gall.dcinside.com/dccon/package_detail") else { return nil }

        // 1) WebView 쿠키 저장소에서 ci_c 확보, 없으면 gall.dcinside.com에서 새로 발급
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        var ciToken = cookies.first(where: { $0.name == "ci_c" && $0.domain.contains("dcinside.com") })?.value ?? ""
        let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

        if ciToken.isEmpty, let seedURL = URL(string: "https://gall.dcinside.com/board/lists/?id=dcbest") {
            var seedReq = URLRequest(url: seedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            seedReq.setValue(ua, forHTTPHeaderField: "User-Agent")
            if let (_, resp) = try? await URLSession.shared.data(for: seedReq),
               let http = resp as? HTTPURLResponse,
               let fields = http.allHeaderFields as? [String: String] {
                let parsed = HTTPCookie.cookies(withResponseHeaderFields: fields, for: seedURL)
                ciToken = parsed.first(where: { $0.name == "ci_c" })?.value ?? ""
            }
        }
        guard !ciToken.isEmpty else { return nil }

        // 2) POST https://gall.dcinside.com/dccon/package_detail (ci_t=...&code=...)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("https://gall.dcinside.com/", forHTTPHeaderField: "Referer")
        req.httpShouldHandleCookies = false      // 저장된 다른 ci_c가 섞여 토큰과 어긋나지 않게 아래 헤더만 보냄
        req.setValue("ci_c=\(ciToken)", forHTTPHeaderField: "Cookie")

        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "ci_t", value: ciToken),
            URLQueryItem(name: "code", value: trimmed)
        ]
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = json["info"] as? [String: Any],
              let detail = json["detail"] as? [[String: Any]] else {
            return nil
        }

        let pkgIdx: String
        if let s = info["package_idx"] as? String, !s.isEmpty {
            pkgIdx = s
        } else if let n = info["package_idx"] as? NSNumber {
            pkgIdx = n.stringValue
        } else {
            return nil
        }
        let title = info["title"] as? String ?? ""
        let paths = detail.compactMap { $0["path"] as? String }.filter { !$0.isEmpty }
        guard !paths.isEmpty else { return nil }          // 목록이 비면 '못 찾음' (하나만 차단하지 않게)
        let keys = Set(paths + [trimmed])
        return (pkgIdx, title, Array(keys).sorted())
    }

    func applyFilters() {
        webView.allowsBackForwardNavigationGestures = !Self.customSwipeEnabled
        installUserScript()   // 다음 페이지부터 적용
        AdBlock.apply(to: webView.configuration.userContentController)   // 본문 이미지 숨기기 규칙 바꾸기 (광고 차단 규칙은 그대로 다시 붙음)
        let js = "window.__dcapp && window.__dcapp.setConfig(\(scriptConfigJSON)); true"
        webView.evaluateJavaScript(js, completionHandler: nil)   // 지금 페이지에 즉시 적용
    }

    @discardableResult
    private func call(_ body: String, _ args: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript(body, arguments: args, contentWorld: .page)
    }

    // MARK: - 요소 숨기기 모드

    func setPickMode(_ on: Bool) {
        if on && isBlockPickMode { setBlockPickMode(false) }
        if on && isMemoPickMode { setMemoPickMode(false) }
        isPickMode = on
        Task { await call("if (window.__dcapp) window.__dcapp.setPickMode(on); return true;", ["on": on]) }
    }

    // MARK: - 탭해서 유저 차단 모드 / 글 작성자 차단

    func setBlockPickMode(_ on: Bool) {
        if on && isPickMode { setPickMode(false) }
        if on { isMemoPickMode = false }
        isBlockPickMode = on
        Task { await call("if (window.__dcapp) window.__dcapp.setBlockPickMode(on); return true;", ["on": on]) }
    }

    /// 탭해서 메모: 페이지 쪽은 '탭해서 차단'과 같은 고르기 모드를 씀
    func setMemoPickMode(_ on: Bool) {
        if on && isPickMode { setPickMode(false) }
        if on { isBlockPickMode = false }
        isMemoPickMode = on
        showToast(on ? "메모할 글이나 댓글의 작성자를 탭하세요" : "메모 모드를 끝냈어요")
        Task { await call("if (window.__dcapp) window.__dcapp.setBlockPickMode(on); return true;", ["on": on]) }
    }

    /// 지금 보고 있는 글의 작성자 정보 (글 보기 화면이 아니면 nil)
    func articleAuthor() async -> BlockRequest? {
        guard let dict = await call("return window.__dcapp ? window.__dcapp.articleAuthor() : null;") as? [String: Any]
        else { return nil }
        let r = BlockRequest(dict)
        return (r.userID.isEmpty && r.ip.isEmpty && r.nick.isEmpty) ? nil : r
    }

    // MARK: - 자짤

    /// 글쓰기 화면의 사진 첨부 칸에 자짤 1장 넣기. force=false(자동)이면 중복 방지 규칙을 따름
    func attachAutoImage(force: Bool) {
        let store = AutoImageStore.shared
        guard let url = webView.url, let galleryID = AutoImageStore.writeGalleryID(from: url) else { return }
        guard let img = store.pick(for: galleryID, account: AutoImageScope.currentAccount()),
              let data = try? Data(contentsOf: store.fileURL(img)) else {
            if force { showToast("등록된 자짤이 없어요 (설정 → 자짤)") }
            return
        }
        let args: [String: Any] = [
            "b64": data.base64EncodedString(),
            "name": "image_\(Int(Date().timeIntervalSince1970)).\(img.ext)",
            "mime": img.mime,
            "force": force,
        ]
        Task {
            let result = await call("return window.__dcapp ? await window.__dcapp.attachImage(b64, name, mime, force) : 'noscript';", args) as? String
            switch result {
            case "attached": showToast("자짤을 첨부했어요")
            case "already": break
            case "noinput": showToast("사진 첨부 칸을 찾지 못했어요")
            default: if force { showToast("자짤 첨부에 실패했어요") }
            }
        }
    }

    // MARK: - 글 보관

    /// 지금 보고 있는 글을 보관함에 저장 (본문 사본 포함)
    func savePost(folderID: UUID? = nil, keepFolder: Bool = true) async {
        guard let url = webView.url, let info = SavedPostStore.postInfo(url) else {
            showToast("글 보기 화면에서 쓸 수 있어요")
            return
        }
        showToast("보관하는 중…")
        await call("return window.__dcapp ? window.__dcapp.prepareCapture() : 0;")   // 지연 로딩 이미지까지 불러오기
        try? await Task.sleep(for: .milliseconds(800))
        let archive = await webArchive()
        let postTitle = Gallery.cleanTitle(self.title)
        let wasSaved = SavedPostStore.shared.contains(url: url)
        SavedPostStore.shared.add(url: url, title: postTitle, galleryID: info.galleryID, archive: archive,
                                  folderID: folderID, keepFolder: keepFolder)
        let place = SavedPostStore.shared.post(for: url).map { SavedPostStore.shared.folderName($0.folderID) } ?? ""
        showToast(wasSaved ? "보관한 글을 최신 내용으로 갱신했어요" : "보관함(\(place))에 저장했어요")
    }

    private func webArchive() async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            webView.createWebArchiveData { result in
                cont.resume(returning: try? result.get())
            }
        }
    }

    // MARK: - 임시저장

    private var currentWriteGalleryID: String? {
        webView.url.flatMap(AutoImageStore.writeGalleryID)
    }

    func saveDraftManually() async {
        guard let gid = currentWriteGalleryID,
              let d = await call("return window.__dcapp ? window.__dcapp.getDraft() : null;") as? [String: Any],
              (d["ok"] as? Bool) == true else {
            showToast("글쓰기 칸을 찾지 못했어요")
            return
        }
        let title = d["title"] as? String ?? ""
        let body = d["body"] as? String ?? ""
        let preview = d["text"] as? String ?? ""
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("저장할 내용이 없어요")
            return
        }
        DraftStore.shared.addManual(galleryID: gid, title: title, body: body, preview: preview,
                                    isHTML: d["html"] as? Bool ?? false, writeURL: webView.url)
        showToast("임시저장했어요")
    }

    func restoreDraft(_ draft: Draft, message: String = "임시저장 글을 불러왔어요") {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.setDraft(t, b, h) : 'noscript';",
                               ["t": draft.title, "b": draft.body, "h": draft.isHTML]) as? String
            showToast(r == "restored" ? message : "글쓰기 칸을 찾지 못했어요")
        }
    }

    /// 로그인·로그아웃으로 글쓰기 화면이 다시 열려도 쓰던 내용이 남도록: 지금 내용을 잡아 두었다가 다시 열리면 채움
    private var keptWrite: (draft: Draft, at: Date)?
    /// 로그인·로그아웃으로 글쓰기 화면을 떠났다가 돌아오면 이 시각까지 그 갤러리의 자동 저장본을 다시 채움 (keptWrite가 어디선가 지워져도 복구되게 하는 안전망)
    private var loginRestoreDeadline: Date?
    /// 로그아웃으로 글쓰기 페이지를 다시 열었을 때, 앱 글쓰기 화면은 두고 양식 정보만 다시 읽기
    private var nativeWriteNeedsReread = false
    /// 마지막으로 본 글쓰기 페이지 주소 (웹 프로세스가 종료돼 url이 비었을 때 복구용)
    private var lastWriteURL: URL?
    /// 웹 프로세스가 종료돼 글쓰기 페이지를 다시 여는 중 (이 화면·주소). 페이지가 다시 열리면 양식만 다시 읽고,
    /// 로그인 만료 등으로 글쓰기 페이지가 아닌 곳이 열리면 쓰던 글을 남겨 둠
    private var nativeRecovery: (session: NativeWriteSession, url: URL)?
    /// 백그라운드 상태에서 웹 프로세스가 종료된 글쓰기 세션 (포그라운드 복귀 후 Referer 포함 재로드)
    private var pendingWriteRecovery: (session: NativeWriteSession, url: URL)?
    /// 복구 로드 중 일시적 네트워크 오류 시 자동 재시도 횟수 (최대 2회)
    private var nativeRecoveryRetries = 0
    /// 앱 글쓰기 양식이 끝내 안 열릴 때 화면을 닫는 타이머 (다시 불러올 때 취소하고 새로 맞춤)
    private var nativeLoadTimeout: Task<Void, Never>?

    /// 미니·인물 글쓰기 주소면 "mini"·"person" (글쓰기 화면의 갤러리 ID에는 mi$·pr$가 없어 주소로 구분)
    nonisolated static func writeSection(_ url: URL?) -> String? {
        guard let url, AutoImageStore.writeGalleryID(from: url) != nil else { return nil }
        let p = url.pathComponents.filter { $0 != "/" }
        if p.first == "mini" || p.first == "writemini" { return "mini" }
        if p.first == "person" || p.first == "writepr" { return "person" }
        return nil
    }

    /// 미니·인물 갤러리에서 글을 쓴 뒤 일반 갤러리(/board/) 주소로 가려 하면 같은 ID의 미니·인물 주소로 바로잡음
    nonisolated static func fixSection(_ url: URL, from writeURL: URL?) -> URL {
        guard let section = writeSection(writeURL), let wid = writeURL.flatMap(AutoImageStore.writeGalleryID),
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let id = DCGalleryID.bare(wid)
        var parts = url.pathComponents.filter { $0 != "/" }
        if url.host?.lowercased() == "m.dcinside.com" {
            guard parts.count >= 2, parts[0] == "board", DCGalleryID.bare(parts[1]) == id else { return url }
            parts[0] = section; parts[1] = id
            c.path = "/" + parts.joined(separator: "/")
        } else if url.host?.lowercased() == "gall.dcinside.com" {
            guard parts.first == "board" || parts.first == "mgallery",
                  let qid = c.queryItems?.first(where: { $0.name == "id" })?.value, DCGalleryID.bare(qid) == id else { return url }
            if parts.first == "mgallery" { parts.removeFirst() }
            c.path = "/" + section + "/" + parts.joined(separator: "/") + "/"
            c.queryItems = c.queryItems?.map { $0.name == "id" ? URLQueryItem(name: "id", value: id) : $0 }
        } else { return url }
        return c.url ?? url
    }

    // MARK: - 글이 등록되면 보고 있는 그 갤러리 목록에 새 글 넣기

    static let postedNotification = Notification.Name("DCAppPosted")
    private var postedObserver: AnyCancellable?

    private func observePosted() {
        postedObserver = NotificationCenter.default.publisher(for: Self.postedNotification).sink { [weak self] note in
            guard let self, let id = note.userInfo?["id"] as? String, let section = note.userInfo?["section"] as? String else { return }
            Task { @MainActor in await self.insertPosted(id: id, section: section) }
        }
    }

    private func insertPosted(id: String, section: String) async {
        guard let url = webView.url, url.host == "m.dcinside.com", SavedPostStore.postInfo(url) == nil,
              AutoImageStore.writeGalleryID(from: url) == nil, let g = Gallery.parse(url), DCGalleryID.bare(g.id) == id,
              (g.kind == .mini ? "mini" : (g.kind == .person ? "person" : "board")) == section else { return }
        // 디시 목록에 바로 안 보일 수 있어 두 번까지 다시 확인
        for wait in [0, 2, 4] {
            try? await Task.sleep(for: .seconds(wait))
            guard webView.url?.path == url.path else { return }
            let n = await call("return window.__dcapp && window.__dcapp.refreshList ? await window.__dcapp.refreshList() : 0;") as? Int ?? 0
            if n > 0 { return }
        }
    }

    private static func galleryListURL(for galleryID: String, writeURL: URL? = nil) -> URL {
        let section = writeSection(writeURL) ?? (galleryID.hasPrefix("mi$") ? "mini" : (galleryID.hasPrefix("pr$") ? "person" : "board"))
        return URL(string: "https://m.dcinside.com/\(section)/\(DCGalleryID.bare(galleryID))")!
    }

    private static func writeRequest(for url: URL, galleryID: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(galleryListURL(for: galleryID, writeURL: url).absoluteString, forHTTPHeaderField: "Referer")
        return req
    }

    private func resumePendingWriteRecoveryIfNeeded() {
        guard let pending = pendingWriteRecovery else { return }
        pendingWriteRecovery = nil
        guard nativeWrite === pending.session else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.nativeWrite === pending.session else { return }
            self.armNativeLoadTimeout(for: pending.session, keepWritten: true)
            self.webView.load(Self.writeRequest(for: pending.url, galleryID: pending.session.galleryID))
        }
    }

    /// 앱 글쓰기 화면의 쓰던 내용을 자동 임시저장 (쓴 게 없으면 아무것도 안 함). 저장한 칸 목록을 돌려줌
    @discardableResult
    private func autosaveNativeWrite(_ s: NativeWriteSession, writeURL: URL?) -> [DraftPart]? {
        guard s.hasText || s.hasUserImages else { return nil }
        let parts = s.draftParts()
        DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                   preview: String(s.body.prefix(200)), isHTML: false, writeURL: writeURL, parts: parts)
        return parts
    }

    /// 자동 임시저장 + 다시 열린 글쓰기 화면에 채울 수 있게 잡아 둠 (로그인·로그아웃 등으로 글쓰기 화면을 떠날 때)
    private func keepNativeWrite(_ s: NativeWriteSession, writeURL: URL?) {
        guard let parts = autosaveNativeWrite(s, writeURL: writeURL) else { return }
        keptWrite = (Draft(id: UUID(), galleryID: s.galleryID, title: s.title, body: s.body,
                           preview: String(s.body.prefix(200)), isHTML: false, isAuto: true,
                           updatedAt: Date(), writeURL: writeURL, parts: parts), Date())
    }

    /// 앱 글쓰기 양식이 끝내 안 열리면 닫고 안내하는 타이머. 새로 열 때·웹 프로세스 종료로 다시 불러올 때마다
    /// 이전 타이머를 취소하고 새로 맞춤 (옛 타이머가 남아 있다가 다시 불러오는 중에 화면을 닫지 않게)
    /// keepWritten: 쓰던 글이 있으면 닫지 않고 안내만 (다시 불러오는 경우 — 내용은 임시저장돼 있고 페이지가 늦게라도 열리면 이어서 됨)
    private func armNativeLoadTimeout(for s: NativeWriteSession, seconds: Int = 20, keepWritten: Bool = false) {
        nativeLoadTimeout?.cancel()
        nativeLoadTimeout = Task { @MainActor [weak self] in
            // 앱이 화면에 떠 있던 시간만 1초씩 셈 — 백그라운드에 있다 돌아오는 순간 밀린 타이머가 한꺼번에 끝나, 페이지가 열리기도 전에 화면이 닫히지 않게
            var waited = 0
            while waited < seconds {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if UIApplication.shared.applicationState == .active { waited += 1 }
            }
            guard let self, self.nativeWrite === s, !s.loaded, !s.submitting, self.retrySession == nil else { return }
            if keepWritten, s.hasText || s.hasUserImages {
                self.showToast("글쓰기 페이지를 아직 못 불러왔어요. 쓰던 글은 임시저장에 있어요")
                return
            }
            self.forceCloseNativeWrite(quiet: true)
            self.showToast("글쓰기 화면을 불러오지 못했어요. 차단된 IP이거나 연결 문제일 수 있어요")
        }
    }

    /// 웹 프로세스 종료 뒤 글쓰기 페이지가 다시 열림: 앱 글쓰기 화면·내용은 그대로 두고 디시 양식(유동 닉·말머리·코드칸)만 다시 읽음
    /// 페이지 스크립트·양식이 준비되기 전에 읽으면 실패로 보고 화면이 닫히므로 준비될 때까지 기다림 (끝내 안 되면 화면은 두고 타이머가 안내)
    private func rereadNativeWrite(_ s: NativeWriteSession) {
        Task {
            var ready = false
            for _ in 0..<40 {
                guard nativeWrite === s else { return }
                ready = (await call("return !!(window.__dcapp && document.getElementById('subject'));") as? Bool) == true
                if ready { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard nativeWrite === s, ready else { return }
            // 새 양식은 닉네임·비밀번호를 저장된 값으로 채우므로, 쓰던 화면에서 고쳐 둔 값은 다시 넣음
            let wasAnon = s.isAnon, nick = s.nick, pw = s.pw
            guard await readWriteInfo(s) != nil, nativeWrite === s else { return }
            if wasAnon, s.isAnon {
                if !s.nickLocked, !nick.isEmpty { s.nick = nick }
                if !pw.isEmpty { s.pw = pw }
            }
            s.loaded = true
            nativeLoadTimeout?.cancel()
        }
    }

    private func keepWriteBeforeReload() async {
        if let s = nativeWrite {
            keepNativeWrite(s, writeURL: webView.url)
            return
        }
        guard let gid = currentWriteGalleryID,
              let d = await call("return window.__dcapp ? window.__dcapp.getDraft() : null;") as? [String: Any],
              (d["ok"] as? Bool) == true else { return }
        let title = d["title"] as? String ?? "", body = d["body"] as? String ?? "", preview = d["text"] as? String ?? ""
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let isHTML = d["html"] as? Bool ?? false
        // 혹시 몰라 자동 임시저장에도 남김 (불러오기에서 다시 꺼낼 수 있게)
        DraftStore.shared.autosave(galleryID: gid, title: title, body: body, preview: preview, isHTML: isHTML, writeURL: webView.url)
        keptWrite = (Draft(id: UUID(), galleryID: gid, title: title, body: body, preview: preview,
                           isHTML: isHTML, isAuto: true, updatedAt: Date(), writeURL: webView.url), Date())
    }

    // MARK: - 지금 화면에서 로그인 / 로그아웃 (글쓰기 화면 계정 버튼)

    /// 로그인 후 지금 보던 화면(글쓰기 등)으로 돌아오는 로그인 주소
    private func loginURL(returnTo url: URL?) -> URL {
        guard let url else { return DC.login }
        var comps = URLComponents(string: "https://msign.dcinside.com/login")!
        comps.queryItems = [URLQueryItem(name: "r_url", value: url.absoluteString)]
        return comps.url ?? DC.login
    }

    /// account가 있으면 그 계정으로 자동 로그인, nil이면 로그인 화면만 열기. 끝나면 지금 화면으로 돌아옴
    func loginHere(_ account: LoginCredential?) {
        let back = webView.url
        Task {
            await keepWriteBeforeReload()
            if AutoImageStore.writeGalleryID(from: back ?? DC.login) != nil { loginRestoreDeadline = Date().addingTimeInterval(1800) }
            if CredentialStore.currentAccountID != nil || account != nil {
                await DCSession.clear(notify: false)      // 다른 계정으로 바꿀 때는 기존 로그인 지우기
            }
            pendingLogin = account
            manualLogin = (account == nil)
            if account != nil { showLoginCover() } else { hideLoginCover() }   // 계정으로 로그인하면 가림막, 직접 로그인하면 원래 화면
            load(loginURL(returnTo: back))
            if let account { showToast("\(account.id) 계정으로 로그인하는 중…") }
        }
    }

    /// 로그아웃하고 지금 화면을 다시 열기 (유동으로 쓰기)
    func logoutHere() {
        let back = webView.url
        Task {
            if nativeWrite != nil {
                // 앱 글쓰기는 화면(사진 포함)을 그대로 두고, 페이지가 다시 열리면 양식(유동 닉·비번·코드)만 다시 읽음
                nativeWriteNeedsReread = true
            } else {
                await keepWriteBeforeReload()
            }
            if AutoImageStore.writeGalleryID(from: back ?? DC.login) != nil { loginRestoreDeadline = Date().addingTimeInterval(1800) }
            await DCSession.clear(notify: false)
            NotificationCenter.default.post(name: DC.sessionChanged, object: self)   // 다른 화면만 새로고침
            if let back { load(back) } else { reload() }
            showToast("로그아웃했어요")
        }
    }

    // MARK: - 댓글 새로고침

    /// 디시의 댓글 ⟳ 버튼을 대신 누르고, 못 찾으면 페이지를 새로고침한 뒤 댓글 위치로 이동
    /// 알림으로 지금 보는 글과 같은 글이 열릴 때: 주소를 바꿔 불러오면 WebKit이 새로 받지 않아 아무 일도 안 일어나므로 다시 받아 옴
    /// 댓글 알림이면 댓글 자리로. 보내는 중·체크 대기·재시도 중이면 댓글 등록이 끊기므로 새로고침하지 않고 알림만
    func reloadPost(commentsAnchor: Bool) {
        if commentCompose?.sending == true || tsCheckOn || isRetryingComment {
            showToast("댓글을 등록하는 중이라 새로고침은 등록이 끝난 뒤에 할게요")
            return
        }
        if let s = commentCompose {
            // 쓰던 댓글은 보관해 두고 입력창을 내림 (같은 칸을 다시 누르면 이어서 쓸 수 있음)
            if !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { CommentDraftStore.save(s) }
            withAnimation(.easeOut(duration: 0.2)) { commentCompose = nil }
        }
        if commentsAnchor { scrollToCommentsAfterLoad = true }
        reload()
    }

    func refreshComments() {
        // 댓글만 다시 받으면 다른 기기에서 쓴 새 댓글이 안 보여서, 글을 다시 불러온 뒤 댓글 쪽으로 이동
        scrollToCommentsAfterLoad = true
        reload()
    }

    /// 글 신고: 디시의 신고 창을 그대로 띄움
    func reportPost() {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.reportPost() : 'none';") as? String
            if r == "none" || r == nil { showToast("신고 화면을 열 수 없어요") }
        }
    }

    // MARK: - 댓글 등록 중 광고 차단 잠시 끄기

    private var adResumeTask: Task<Void, Never>?
    /// 마지막으로 차단 규칙을 붙일 때의 원격 필터 버전
    private var appliedFilterVersion = -1

    private func pauseAdBlock() {
        guard AdBlock.enabled else { return }
        adResumeTask?.cancel()          // 다시 켜기로 한 게 있으면 취소
        AdBlock.setPaused(true, controller: webView.configuration.userContentController)
    }

    private func resumeAdBlock(after seconds: Double) {
        guard AdBlock.paused else { return }
        adResumeTask?.cancel()
        adResumeTask = Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            AdBlock.setPaused(false, controller: webView.configuration.userContentController)
        }
    }

    // MARK: - 댓글 429 자동 재등록

    // MARK: - 앱 글쓰기 화면

    /// 퀵 글쓰기 요청: 글쓰기 주소로 가는 동안 기다렸다가 글쓰기 화면 대신 이 내용으로 채워 바로 등록
    private var pendingQuick: QuickWriteRequest?

    static let nativeWriteKey = "nativeWrite"
    static var nativeWriteEnabled: Bool { Profile.defaults.object(forKey: nativeWriteKey) as? Bool ?? true }

    /// 글쓰기 페이지가 열리면 앱 글쓰기 화면을 만들고, 디시 양식에서 유동 여부·말머리 등을 읽어 옴
    /// 앱 글쓰기 화면을 먼저 띄움 (디시 글쓰기 주소로 이동을 시작하는 순간) — 페이지 로딩 중에도 브라우저 상단바 대신 앱 상단바가 보이게
    /// 이어쓰기 / 로그인 후 돌아옴 복원도 여기서
    @discardableResult
    private func beginNativeWrite(_ gid: String) -> (session: NativeWriteSession, restored: Bool) {
        let s = NativeWriteSession(galleryID: gid)
        nativeWrite = s
        var restored = false
        // 퀵 글쓰기 요청이 같은 갤러리 것이면 글쓰기 화면 대신 그 내용으로 채우고, 양식을 읽은 뒤 바로 등록 (오래된 요청은 버림)
        if let q = pendingQuick, DCGalleryID.bare(q.galleryID) == DCGalleryID.bare(gid) {
            pendingQuick = nil
            if Date().timeIntervalSince(q.at) < 30 {
                s.title = q.title
                s.blocks = [WriteBlock(text: q.body)]
                s.quick = true
                s.quickListURL = q.listURL
                return (s, false)
            }
        }
        if let d = pendingDraft {
            pendingDraft = nil; keptWrite = nil
            s.apply(d); restored = true
            if d.galleryID != gid { convertRemotePhotos(s) }
        } else if let k = keptWrite {
            keptWrite = nil
            if k.draft.galleryID == gid, Date().timeIntervalSince(k.at) < 1800 { s.apply(k.draft); restored = true }
        }
        if !restored, let dl = loginRestoreDeadline {
            loginRestoreDeadline = nil
            if Date() < dl, let d = DraftStore.shared.drafts.first(where: { $0.isAuto && $0.galleryID == gid && Date().timeIntervalSince($0.updatedAt) < 1800 }) {
                s.apply(d); restored = true
            }
        }
        s.restoredFromDraft = restored
        return (s, restored)
    }

    private var retrySession: NativeWriteSession?

    /// 디시의 '너무 많은 요청으로 이용하실 수 없습니다' 안내 페이지가 뜨면 → 풀릴 때까지 빠르게 자동 새로고침
    @Published var isRateLimited = false
    @Published var rateLimitTries = 0
    private var tooManyTries = 0
    private func retryIfTooManyRequests() {
        let url = webView.url
        Task { @MainActor in
            let js = "(function(){var b=document.body;if(!b)return false;var t=b.innerText||'';return t.length<600 && t.indexOf('너무 많은 요청으로')>=0 && t.indexOf('이용하실 수 없습니다')>=0;})()"
            let hit = (try? await webView.evaluateJavaScript(js)) as? Bool ?? false
            guard hit else {
                tooManyTries = 0
                isRateLimited = false
                rateLimitTries = 0
                DCRateLimit.clear()
                return
            }
            tooManyTries += 1
            isRateLimited = true
            rateLimitTries = tooManyTries
            guard tooManyTries <= 40 else {
                showToast("요청 제한이 계속돼서 자동 새로고침을 멈췄어요")
                tooManyTries = 0
                return
            }
            // 429가 풀리길 점점 길게 기다림 (3 → 5 → 8 → 12 → 18 → 25초 + 지터). 0.6초마다 연타하면 디시의 제한 시간이 계속 늘어남
            let steps: [Double] = [3, 5, 8, 12, 18, 25]
            let wait = steps[min(tooManyTries - 1, steps.count - 1)] + Double.random(in: 0...1.5)
            DCRateLimit.cooldown(seconds: wait + 20)      // 이 사이에는 알림 확인 같은 백그라운드 요청도 쉼
            // 글·목록 등 열람 페이지 자체가 429로 안 열릴 때만 AppTunnel 자동 켜기 (글쓰기·댓글·추천 429는 VPN 차단 갤러리가 많아 제외)
            if !isUploader, url.flatMap(AutoImageStore.writeGalleryID) == nil {
                AppTunnelManager.shared.triggerOn429()
            }
            try? await Task.sleep(for: .seconds(wait))
            // 그 사이에 다른 페이지로 옮겼으면 멈춤
            guard webView.url == url, !webView.isLoading else { return }
            if let u = url { webView.load(URLRequest(url: u)) } else { webView.reload() }
        }
    }

    /// 퀵 글쓰기: 글쓰기 화면을 열지 않고 제목(첫 줄)·본문(둘째 줄부터)으로 바로 등록. 글쓰기 주소로 가서 양식을 읽은 뒤 등록하고,
    /// 말머리·코드·유동 비밀번호가 필요하거나 등록이 막히면 그때 글쓰기 화면을 띄워 채워 둠
    func quickWrite(gallery g: Gallery, title: String, body: String) {
        guard Self.nativeWriteEnabled else { showToast("앱 글쓰기를 켜야 퀵 글쓰기를 쓸 수 있어요"); return }
        guard nativeWrite == nil else { showToast("글쓰기 중이라 퀵 글쓰기를 열지 못했어요"); return }
        pendingQuick = QuickWriteRequest(galleryID: g.galleryID, title: title, body: body, listURL: g.url, at: Date())
        load(g.writeURL)
    }

    private func startNativeWrite(_ gid: String) {
        let (s, restored) = beginNativeWrite(gid)
        finishNativeWriteStart(s, gid, restored: restored)
        // 글쓰기 양식이 끝내 안 열리면(차단된 IP로 글쓰기 페이지가 막힌 경우 등) 무한 로딩 대신 닫고 안내
        armNativeLoadTimeout(for: s)
    }

    /// 페이지 로딩이 끝난 뒤: 디시 양식 읽기 → 자짤·글 수정 불러오기
    private func finishNativeWriteStart(_ s: NativeWriteSession, _ gid: String, restored: Bool) {
        s.infoRequested = true
        Task {
            guard let info = await readWriteInfo(s) else { return }
            // 자짤 (자동 첨부로 설정된 계정·갤러리): 유동/로그인은 글쓰기 양식을 읽은 뒤에야 알 수 있음
            // (퀵 글쓰기는 글만 올리므로 자짤을 붙이지 않음)
            if info["mode"] as? String != "modify" && !restored && !s.quick {
                let eff = AutoImageStore.shared.effective(for: gid, account: AutoImageScope.currentAccount(isAnon: s.isAnon))
                if eff.enabled && eff.mode == .auto { addAutoImage(to: s, silent: true) }
            }
            // 글 수정: 원래 제목·내용(글자·사진 순서 그대로) 불러오기
            if info["mode"] as? String == "modify" {
                s.modifyPostURL = webView.url.flatMap(Self.postURL(fromModifyURL:))
                s.title = info["title"] as? String ?? ""
                let parts = info["blocks"] as? [[String: Any]] ?? []
                if !parts.isEmpty {
                    s.blocks = parts.map { p in
                        if p["t"] as? String == "raw" {
                            return WriteBlock(image: WriteImage(data: Data(), mime: "", ext: "", preview: nil,
                                                                rawHTML: p["html"] as? String ?? "",
                                                                remoteURL: (p["src"] as? String).flatMap(URL.init(string:)),
                                                                label: p["label"] as? String))
                        }
                        return WriteBlock(text: p["text"] as? String ?? "")
                    }
                    s.normalize()
                    s.stripKnownFooter()      // 옛 꼬릿말은 떼고, 등록할 때 규칙에 맞는 꼬릿말만 다시 붙임
                    loadRemotePreviews(s)
                }
            }
            s.loaded = true
            s.startDone = true
            runNativeAutosave(s)
            // 퀵 글쓰기: 양식을 다 읽었으니 바로 등록 (막히는 게 있으면 submitNative가 글쓰기 화면을 띄움)
            if s.quick, !s.submitting { submitNative() }
        }
    }

    /// 디시 글쓰기 양식에서 유동 여부·닉네임·말머리·코드 입력칸을 읽어 앱 글쓰기에 반영 (못 읽으면 디시 화면으로)
    private func readWriteInfo(_ s: NativeWriteSession) async -> [String: Any]? {
        let info = await call("return window.__dcapp ? await window.__dcapp.writeInfo() : null;") as? [String: Any]
        guard nativeWrite === s else { return nil }
        guard let info, (info["ok"] as? Bool) == true else {
            if let info, info["banned"] as? Bool == true {
                // 갤러리에서 차단됨: 글쓰기 화면을 닫고 안내
                nativeWrite = nil
                swipeBack()
                showBanAlert(message: info["msg"] as? String ?? "")
                return nil
            }
            // 웹 프로세스가 종료돼 읽기가 끊긴 경우는 화면을 닫지 않음 (복구로 글쓰기 페이지가 다시 열리면 그때 다시 읽음)
            if let rec = nativeRecovery, rec.session === s { return nil }
            nativeWrite = nil
            showToast("글쓰기 양식을 못 읽어서 디시 화면으로 쓸게요")
            return nil
        }
        s.galleryName = info["gallery"] as? String ?? ""
        s.isAnon = info["anon"] as? Bool ?? false
        s.nickLocked = info["nickLocked"] as? Bool ?? false
        if s.isAnon {
            // 앱에 저장된 값(설정에서 바꾼 것·마지막에 쓴 것)이 우선. 디시가 기억해 둔 옛 값이나 잠긴 기본 닉네임은 저장된 값이 없을 때만 씀
            let pageNick = info["nick"] as? String ?? ""
            let saved = AnonStore.nick(for: s.galleryID)
            if s.nickLocked { s.nick = !pageNick.isEmpty ? pageNick : (saved.isEmpty ? "ㅇㅇ" : saved) }
            else { s.nick = !saved.isEmpty ? saved : (!pageNick.isEmpty ? pageNick : "ㅇㅇ") }
            let pagePw = info["pw"] as? String ?? ""
            let savedPw = AnonStore.password(for: s.galleryID)
            s.pw = !savedPw.isEmpty ? savedPw : pagePw
        } else {
            s.nick = ""; s.pw = ""
        }
        s.heads = (info["heads"] as? [[String: Any]] ?? []).compactMap { h in
            guard let no = h["no"] as? String, let name = h["name"] as? String else { return nil }
            // 말머리별 안내 문구는 디시 HTML 그대로(<br> 등) 오므로 글자만 남김
            return WriteHead(no: no, name: name, guide: NativeWriteSession.plainText(fromHTML: h["ph"] as? String ?? ""))
        }
        s.defaultGuide = NativeWriteSession.plainText(fromHTML: info["phDefault"] as? String ?? "")
        if s.head.isEmpty || !s.heads.contains(where: { $0.no == s.head }) { s.head = info["head"] as? String ?? "" }
        s.hasCaptcha = info["captcha"] as? Bool ?? false
        s.captchaImage = Self.imageFromDataURL(info["captchaImg"] as? String)
        s.captcha = ""
        return info
    }

    /// 글 수정: 원래 올라가 있던 사진 미리보기 (디시 이미지 서버는 Referer가 있어야 보여줌)
    func loadRemotePreviews(_ s: NativeWriteSession) {
        let targets = s.images.filter { $0.preview == nil }.compactMap { img in img.remoteURL.map { (img.id, $0) } }
        for (id, url) in targets {
            Task {
                var req = URLRequest(url: url)
                req.setValue("https://m.dcinside.com/", forHTTPHeaderField: "Referer")
                guard let (data, _) = try? await URLSession.shared.data(for: req) else { return }
                // 움직이는 디시콘·움짤은 프레임을 모아 움직이게
                guard let img = await Task.detached(operation: { ImageViewer.decode(data) }).value else { return }
                s.setPreview(img, for: id)
            }
        }
    }

    /// 다른 갤러리에서 쓴 글(글 수정으로 불러온 글 포함)을 불러왔을 때, 이미 디시에 올라가 있던 사진은 그 갤러리 기준 주소라
    /// 이 갤러리에 올리면 글에서 안 보임 → 사진을 내려받아 앱이 가진 사진으로 바꿔 등록할 때 이 갤러리에 새로 올림
    func convertRemotePhotos(_ s: NativeWriteSession) {
        let targets = s.blocks.compactMap { b -> (UUID, URL)? in
            guard let img = b.image, img.rawHTML != nil, img.label == "사진", let u = img.remoteURL else { return nil }
            return (img.id, u)
        }
        guard !targets.isEmpty else { return }
        s.convertingPhotos += targets.count
        let size = WriteImageSize.current
        let maxWidth = size.maxWidth
        Task {
            var failed = 0
            for (id, url) in targets {
                var req = URLRequest(url: url)
                req.setValue("https://m.dcinside.com/", forHTTPHeaderField: "Referer")
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let res: (p: (data: Data, mime: String, ext: String), preview: UIImage) = await Task.detached(operation: {
                       guard let p = AutoImageStore.prepareForUpload(data, maxWidth: maxWidth) else { return nil }
                       return (p, WriteImage.previewImage(from: p.data, mime: p.mime))
                   }).value {
                    s.replaceImage(id: id, with: WriteImage(data: res.p.data, mime: res.p.mime, ext: res.p.ext,
                                                            preview: res.preview,
                                                            originalData: data, size: size))
                } else {
                    failed += 1
                }
                s.convertingPhotos -= 1
            }
            if failed > 0 { showToast("사진 \(failed)장을 가져오지 못했어요. 다시 불러와 주세요") }
        }
    }

    private static func imageFromDataURL(_ s: String?) -> UIImage? {
        guard let s, let comma = s.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(s[s.index(after: comma)...])).flatMap(UIImage.init(data:))
    }

    /// 15초마다 바뀐 내용을 자동 임시저장 (사진은 빼고 제목·내용만)
    private func runNativeAutosave(_ s: NativeWriteSession) {
        Task {
            // 사진은 id와 용량으로 (크기만 바꿔도 id는 그대로라서, 용량까지 봐야 바뀐 걸 알아 다시 저장함). 글자 꾸밈만 바꾼 것도 봄
            let signature = { @MainActor in s.title + "\u{0}" + s.body + "\u{0}" + s.formatSignature + "\u{0}" + s.images.map { "\($0.id.uuidString):\($0.data.count)" }.joined() }
            var last = signature()
            while nativeWrite === s {
                try? await Task.sleep(for: .seconds(15))
                guard nativeWrite === s, !s.submitting else { continue }
                let sig = signature()
                guard sig != last, s.hasText || s.hasUserImages else { continue }
                last = sig
                DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                           preview: String(s.body.prefix(200)), isHTML: false, writeURL: webView.url,
                                           parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
            }
        }
    }

    /// 댓글 입력창의 코드 그림 새로고침
    func refreshCommentCode() {
        guard let s = commentCompose else { return }
        Task {
            await reattachCompose(s)
            let img = await call("return window.__dcapp ? await window.__dcapp.cmtRefreshCode(p) : null;", composeArgs(s)) as? String
            if commentCompose === s {
                if let i = CommentComposeSession.codeImage(from: img) { s.codeImage = i } else { showToast("코드를 새로 받지 못했어요") }
                s.code = ""
            }
        }
    }

    func refreshNativeCaptcha() {
        guard let s = nativeWrite else { return }
        Task {
            let img = await call("return window.__dcapp ? await window.__dcapp.refreshCaptcha() : null;") as? String
            s.captchaImage = Self.imageFromDataURL(img)
            s.captcha = ""
        }
    }

    /// 자짤 하나를 앱 글쓰기 사진 목록에 넣기
    func addAutoImage(to s: NativeWriteSession? = nil, silent: Bool = false) {
        guard let s = s ?? nativeWrite else { return }
        let store = AutoImageStore.shared
        guard let img = store.pick(for: s.galleryID, account: AutoImageScope.currentAccount(isAnon: s.isAnon)),
              let data = try? Data(contentsOf: store.fileURL(img)) else {
            if !silent { showToast("등록된 자짤이 없어요 (설정 → 자짤)") }
            return
        }
        if silent, s.images.contains(where: \.isAuto) { return }
        s.addImages([WriteImage(data: data, mime: img.mime, ext: img.ext,
                                preview: WriteImage.previewImage(from: data, mime: img.mime), isAuto: true, originalData: data)], atTop: true)
    }

    // MARK: 사진 크기 (앱 글쓰기)

    /// 사진 하나의 업로드 크기를 바꿈 (원본에서 다시 만들어서, 줄였다가 다시 키워도 화질이 안 떨어짐)
    func setImageSize(_ size: WriteImageSize, for imageID: UUID) {
        guard let s = nativeWrite else { return }
        resizeImages(in: s, ids: [imageID], to: size)
    }

    /// 키보드 위 도구열의 일괄 변경: 기본 크기(이후 넣는 사진·등록)를 바꾸고, 이미 넣은 사진도 모두 이 크기로 (따로 정해 둔 사진도 통일)
    func setAllImageSizes(_ size: WriteImageSize) {
        Profile.defaults.set(size.rawValue, forKey: WriteImageSize.key)
        guard let s = nativeWrite else { return }
        let ids = s.blocks.compactMap(\.image).filter(\.isResizable).map(\.id)
        resizeImages(in: s, ids: ids, to: size)
    }

    private func resizeImages(in s: NativeWriteSession, ids: [UUID], to size: WriteImageSize) {
        // 이미 그 크기인 사진은 건너뜀. 지금 사진이 줄인 것이어도 원본이 있으면 원본에서 다시 만듦
        let targets: [(id: UUID, source: Data)] = ids.compactMap { id in
            guard let img = s.image(id), img.isResizable, img.size != size else { return nil }
            return (id, img.originalData ?? img.data)
        }
        guard !targets.isEmpty else { return }
        let ticket = UUID()
        for t in targets { s.resizeTickets[t.id] = ticket }
        s.convertingPhotos += targets.count         // 다 준비되기 전에는 등록하지 않음
        let maxWidth = size.maxWidth
        Task {
            var failed = 0
            for t in targets {
                let source = t.source
                let p = await Task.detached(priority: .userInitiated) { AutoImageStore.prepareForUpload(source, maxWidth: maxWidth) }.value
                s.convertingPhotos -= 1
                // 그 사이 같은 사진을 또 바꿨으면 마지막 요청 결과만 반영
                guard s.resizeTickets[t.id] == ticket else { continue }
                s.resizeTickets[t.id] = nil
                if let p { s.applyPrepared(p, size: size, to: t.id) } else { failed += 1 }
            }
            if failed > 0 { showToast("사진 \(failed)장은 크기를 바꾸지 못했어요") }
        }
    }

    /// 앱 글쓰기 '임시' → 임시저장 목록에 새로 저장
    func saveNativeDraft() {
        guard let s = nativeWrite else { return }
        guard s.hasText || s.hasUserImages else { showToast("저장할 내용이 없어요"); return }
        DraftStore.shared.addManual(galleryID: s.galleryID, title: s.title, body: s.body,
                                    preview: String(s.body.prefix(200)), isHTML: false, writeURL: webView.url,
                                    parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
        showToast(s.images.isEmpty ? "임시저장했어요" : "임시저장했어요 (사진 \(s.images.count)장 포함)")
    }

    /// 앱 글쓰기 '등록' → 디시 양식에 채우고 등록
    func submitNative() {
        guard let s = nativeWrite, !s.submitting else { return }
        // 퀵 글쓰기는 막히는 게 있으면 quick을 끄고 알림 → 글쓰기 화면이 나와서 채울 수 있음
        func reject(_ message: String) { s.quick = false; showToast(message) }
        if !s.loaded { reject("디시 글쓰기 양식을 불러오는 중이에요. 잠시 뒤에 눌러 주세요"); return }
        if s.convertingPhotos > 0 { reject("사진을 준비하는 중이에요. 잠시 뒤에 눌러 주세요"); return }
        let title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count < 2 { reject("제목을 2자 이상 입력해 주세요"); return }
        if title.count > 40 { reject("제목은 40자까지 쓸 수 있어요"); return }
        // 퀵 글쓰기는 제목만 있어도 등록 (본문이 비면 아래에서 보이지 않는 글자 하나로 채움)
        if s.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.images.isEmpty && !s.quick {
            reject("내용을 입력해 주세요"); return
        }
        if s.isAnon {
            if s.nick.trimmingCharacters(in: .whitespaces).isEmpty { reject("닉네임을 입력해 주세요"); return }
            if s.pw.count < 4 { reject("비밀번호를 4자리 이상 입력해 주세요"); return }
            AnonStore.update(gallery: s.galleryID, nick: s.nickLocked ? nil : s.nick, password: s.pw)
        }
        if s.hasCaptcha && s.captcha.isEmpty { reject("코드를 입력해 주세요"); return }
        if !s.heads.isEmpty && s.head.isEmpty { reject("말머리를 골라 주세요"); return }
        // 쓰던 내용은 혹시 몰라 자동 저장에도
        DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                   preview: String(s.body.prefix(200)), isHTML: false, writeURL: webView.url,
                                   parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
        s.submitting = true
        let token = UUID()
        s.submitToken = token
        // 분할 화면의 글 수정: 등록 뒤 디시가 글 목록을 열면 수정한 글을 오른쪽에 다시 띄움
        if isDetailPane, let u = s.modifyPostURL { pendingModifyReturn = (u, Date()) }
        // 본문의 유튜브 링크는 그 자리에 영상 칸으로 (등록할 때 디시 편집기의 유튜브 삽입으로 만듦)
        var youtubeIDs: [String] = []
        var bodyBlocks: [[String: Any]] = s.blocks.flatMap { b -> [[String: Any]] in
            if let img = b.image {
                if let raw = img.rawHTML { return [["t": "raw", "html": raw]] }      // 수정: 원래 있던 칸 그대로
                return [["t": "image", "b64": img.data.base64EncodedString(), "mime": img.mime, "ext": img.ext]]
            }
            if b.text.isEmpty { return [] }
            let pieces = YouTubeLinks.split(b.text)
            if !pieces.contains(where: { $0.videoID != nil }) {
                return [["t": "text", "text": b.text, "html": RichText.html(b.rich)]]   // 꾸미기 포함
            }
            // 유튜브 링크가 든 줄: 글자 조각과 영상 칸을 나온 순서대로 (그 줄의 꾸밈은 글자만 남김)
            var out: [[String: Any]] = []
            for piece in pieces {
                switch piece {
                case .video(let id):
                    out.append(["t": "youtube", "id": id])
                    if !youtubeIDs.contains(id) { youtubeIDs.append(id) }
                case .text(let t):
                    if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    out.append(["t": "text", "text": t])
                }
            }
            return out
        }
        // 퀵 글쓰기 제목만: 디시는 본문이 비면 막고, 같은 본문이 이어지면 같은 내용으로 막음.
        // 제목에 "ㅋㅋ"가 있으면 ㅋ 4~16개, 아니면 제목과 같은 본문으로 채워 글마다 본문이 달라지게 함 (QuickBodyFiller)
        let hasRealBody = !s.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !s.images.isEmpty
        if s.quick, !hasRealBody { bodyBlocks = [["t": "text", "text": QuickBodyFiller.body(forTitle: title)]] }
        // 꼬릿말: 계정(유동 포함)·갤러리에 맞는 한 줄을 본문 맨 아래에 (글 수정으로 이미 들어 있으면 또 붙이지 않음)
        let footerAccount: String? = s.isAnon ? FooterRule.anon : CredentialStore.currentAccountID
        if let f = FooterStore.shared.text(account: footerAccount, gallery: s.galleryID) {
            let line = FooterFormat.plain(f)
            let already = s.blocks.contains { ($0.image?.rawHTML?.contains(line) ?? false) || $0.text.contains(line) }
            if !already { bodyBlocks.append(["t": "text", "text": "\n" + line, "html": FooterFormat.html(f)]) }
        }
        let payload: [String: Any] = [
            "title": title,
            "nick": s.isAnon && !s.nickLocked ? s.nick : NSNull(),
            "pw": s.isAnon ? s.pw : NSNull(),
            "captcha": s.hasCaptcha ? s.captcha : NSNull(),
            "head": s.head,
            "imgSize": Self.submitImageSize(for: s).rawValue,
            // 본문 순서 그대로: 글자 칸 / 사진 칸 (+ 꼬릿말)
            "blocks": bodyBlocks,
            "youtube": youtubeIDs,   // 본문에서 찾은 유튜브 영상 ID (등록할 때 영상으로 붙임)
        ]
        // 새 글(수정·코드 입력·퀵·투표/동영상 등 웹 양식 첨부 제외): 숨은 웹뷰가 올리게 하고 글쓰기 화면은 바로 닫음
        // 투표·동영상 등은 메인 웹뷰의 글쓰기 폼(hidden input 등)에 등록 상태가 묶여 있으므로 메인 웹뷰에서 바로 제출해야 유지됨
        let hasWebInsert = s.images.contains { $0.rawHTML != nil }
        if Self.backgroundPostEnabled, s.modifyPostURL == nil, !s.hasCaptcha, !s.quick, !isDetailPane, !hasWebInsert,
           let writeURL = webView.url, AutoImageStore.writeGalleryID(from: writeURL) != nil {
            s.submitting = false
            startBackgroundPost(s, title: title, payload: payload, writeURL: writeURL)
            return
        }
        if !youtubeIDs.isEmpty { showToast("유튜브 영상 \(youtubeIDs.count)개를 넣어요") }
        Task {
            let r = await call("return window.__dcapp ? await window.__dcapp.nativeSubmit(p) : 'noscript';", ["p": payload]) as? String ?? "error"
            // 재시도로 이미 새 등록으로 넘어갔으면(또는 페이지가 바뀌며 이 호출이 오류로 끝났으면) 이 결과는 버림
            guard nativeWrite === s, s.submitToken == token else { return }
            // 퀵 글쓰기가 등록되지 않았으면(성공 외 결과) 글쓰기 화면을 보여 줌
            if r != "submitted" { s.quick = false }
            switch r {
            case "submitted":
                // 디시가 등록하고 글 화면으로 넘어가면 닫힘. 안 넘어가면(인페이지 차단 팝업·오류) 주기적으로 확인해 안내
                for waitSec in [2, 3, 4, 6] {
                    try? await Task.sleep(for: .seconds(waitSec))
                    guard nativeWrite === s, s.submitting, s.submitToken == token else { return }
                    if let msg = await call("return window.__dcapp && window.__dcapp.submitPopupText ? window.__dcapp.submitPopupText() : '';") as? String,
                       !msg.isEmpty {
                        s.submitting = false
                        showBanAlert(message: msg)
                        return
                    }
                }
                if nativeWrite === s, s.submitting, s.submitToken == token {
                    s.submitting = false
                    if s.quick {
                        s.quick = false
                        showToast("등록이 넘어가지 않아서 글쓰기 화면을 열었어요. 확인해 주세요")
                    } else {
                        showToast("등록 응답이 없어요. 글쓰기 제한(통신사 IP 등)이나 연결 상태를 확인해 주세요")
                    }
                }
            case _ where r.hasPrefix("blocked:"):
                s.submitting = false
                showBanAlert(message: String(r.dropFirst("blocked:".count)))
            case "needcheck":
                s.submitting = false
                s.webFeature = nil
                s.showingWeb = true
                showToast("Cloudflare 체크박스를 눌러 주세요 (체크하면 이어서 등록돼요)")
            case "imgtimeout":
                s.submitting = false
                showToast("사진을 올리는 데 실패했어요. 다시 등록해 주세요")
            case _ where r.hasPrefix("imgmissing"):
                // 사진이 본문에 다 들어가지 않은 채로는 등록하지 않음 (사진이 빠진 글이 올라가는 것 방지)
                s.submitting = false
                let n = r.dropFirst("imgmissing:".count)
                showToast("사진이 다 올라가지 않아 등록하지 않았어요 (\(n)). 다시 등록해 주세요")
            default:
                s.submitting = false
                showToast("등록하지 못했어요 (\(r))")
            }
        }
    }

    // MARK: 글 등록을 숨은 웹뷰로 (글쓰기 화면은 바로 닫음)

    private enum BackgroundPostOutcome { case success(URL?), failure(String, retryable: Bool) }

    /// 명확히 재시도해도 소용없는 실패(차단·통신사 IP·로그인·금칙어·도배·보안코드·입력 누락)만 제외하고 나머지는 모두 자동 재시도 허용
    private static func isRetryablePostMessage(_ msg: String) -> Bool {
        // 429·일시적 오류는 "제한" 단어보다 우선해 재시도 허용
        let forceRetryable = ["너무 많은 요청", "다시 시도", "잠시 후", "잠시 뒤", "429", "일시적", "네트워크", "접속"]
        if forceRetryable.contains(where: { msg.contains($0) }) && !msg.contains("통신사") && !msg.contains("차단") { return true }
        if looksLikeBan(msg) { return false }
        let nonRetryable = ["차단", "권한", "로그인", "금칙어", "금지어", "도배", "연속", "코드", "비밀번호", "제목", "내용", "말머리", "통신사", "글쓰기 불가", "비회원 제한"]
        if nonRetryable.contains(where: { msg.contains($0) }) { return false }
        return true
    }

    /// 쓰던 글을 숨은 웹뷰에 넘겨 올리고 글쓰기 화면은 바로 닫음. 일시적 실패(429·사진 실패·양식 로딩 실패 등) 시 최대 3회 자동 재시도. 성공하면 "눌러서 보기" 토스트, 실패하면 임시저장에 둔 채 "눌러서 다시 열기" 토스트
    private func startBackgroundPost(_ s: NativeWriteSession, title: String, payload: [String: Any], writeURL: URL) {
        let gid = s.galleryID
        let id = UUID()
        let photos = s.images.count
        backgroundPostStatus = photos > 0 ? "글 올리는 중… (사진 \(photos)장)" : "글 올리는 중…"
        closeNativeWrite(silent: true)       // 쓰던 내용은 위에서 이미 임시저장에 있음
        let bg = BackgroundTaskBox("dcapp.post")      // 앱을 잠깐 벗어나도 마저 올림
        Task {
            // 글쓰기 화면이 닫히며 메인 웹뷰가 글쓰기 페이지를 떠날 때까지 잠깐 기다림 (같은 글쓰기 양식을 두 곳에서 동시에 열면 디시가 새 양식·확인을 요구해 꼬일 수 있음)
            for _ in 0..<16 {
                if let u = webView.url, AutoImageStore.writeGalleryID(from: u) != nil { try? await Task.sleep(for: .milliseconds(250)) } else { break }
            }
            let startedAt = Date()
            let maxRetries = 3
            let retryDelays = [3, 6, 10]
            var finalOutcome: BackgroundPostOutcome = .failure("등록하지 못했어요", retryable: false)
            for attempt in 0...maxRetries {
                if attempt > 0 {
                    let wait = retryDelays[min(attempt - 1, retryDelays.count - 1)]
                    backgroundPostStatus = "글 다시 올리는 중… (\(attempt)/\(maxRetries))"
                    try? await Task.sleep(for: .seconds(wait))
                }
                let up = WebViewModel(url: writeURL)
                up.isUploader = true
                postUploaders[id] = up
                // 화면에 붙어 있어야 페이지 스크립트가 확실히 돎 (완전 투명, 터치 안 받음)
                if let win = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) {
                    up.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
                    up.webView.alpha = 0.01      // 완전 투명(0)이면 WebKit이 타이머·렌더링을 줄여 확인·등록이 멈출 수 있어 거의 투명하게
                    up.webView.isUserInteractionEnabled = false
                    win.addSubview(up.webView)
                }
                let outcome = await up.runBackgroundUpload(payload: payload)
                up.webView.stopLoading()
                up.webView.removeFromSuperview()
                finalOutcome = outcome
                switch outcome {
                case .success:
                    break
                case .failure(_, let retryable) where retryable && attempt < maxRetries && Date().timeIntervalSince(startedAt) < 150:
                    continue
                case .failure:
                    break
                }
                break
            }
            postUploaders[id] = nil
            if postUploaders.isEmpty { backgroundPostStatus = nil }
            bg.end()
            switch finalOutcome {
            case .success(let url):
                DraftStore.shared.removeAuto(galleryID: gid)
                let section = gid.hasPrefix("mi$") ? "mini" : (gid.hasPrefix("pr$") ? "person" : "board")
                let target = url.map { Self.fixSection($0, from: writeURL) } ?? Self.galleryListURL(for: gid, writeURL: writeURL)
                showToast("글이 등록됐어요 · 탭해서 보기", seconds: 7) { [weak self] in self?.load(target) }
                NotificationCenter.default.post(name: Self.postedNotification, object: nil,
                                                userInfo: ["id": DCGalleryID.bare(gid), "section": Self.writeSection(writeURL) ?? section])
            case .failure(let reason, _):
                // 임시저장(사진 포함)은 그대로 남아 있음 → 눌러서 이어 쓰기
                let draft = DraftStore.shared.drafts.first { $0.isAuto && $0.galleryID == gid }
                let reopen = draft?.writeURL ?? writeURL
                showToast("글이 등록되지 않았어요\n\(reason)\n탭해서 다시 열기", seconds: 10) { [weak self] in
                    guard let self else { return }
                    self.pendingDraft = draft
                    self.load(reopen)
                }
            }
        }
    }

    /// 정해진 시간 안에 끝나지 않거나 숨은 업로더에 JS alert가 뜨면 즉시 nil 반환.
    /// callAsyncJavaScript는 취소할 수 없어 영영 안 끝날 수 있으므로, 먼저 오는 쪽(결과·알림·시간 초과)으로 바로 돌아옴
    private func jsResult(_ body: String, _ args: [String: Any] = [:], timeout: Double) async -> Any? {
        final class Flag { var done = false }
        let flag = Flag()
        return await withCheckedContinuation { (cont: CheckedContinuation<Any?, Never>) in
            Task { @MainActor in
                let r = await self.call(body, args)
                if !flag.done { flag.done = true; cont.resume(returning: r) }
            }
            Task { @MainActor in
                let deadline = Date().addingTimeInterval(timeout)
                while !flag.done && Date() < deadline {
                    if self.isUploader && self.uploaderAlertMessage != nil { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if !flag.done { flag.done = true; cont.resume(returning: nil) }
            }
        }
    }

    /// (숨은 화면에서) 글쓰기 페이지가 완전히 준비(DOM + jQuery + summernote 초기화)되길 기다렸다가 등록하고, 글 화면이나 목록으로 넘어가는지 확인.
    /// 단계마다 상한이 있어 어디서도 영원히 기다리지 않음: 준비 20초 · 등록 호출(사진 있으면 45초, 없으면 20초) · 등록 뒤 확인 20초
    private func runBackgroundUpload(payload: [String: Any]) async -> BackgroundPostOutcome {
        func alertFailure() -> BackgroundPostOutcome? {
            uploaderAlertMessage.map { .failure($0, retryable: Self.isRetryablePostMessage($0)) }
        }
        var ready = false
        let readyDeadline = Date().addingTimeInterval(20)
        while Date() < readyDeadline {
            if let f = alertFailure() { return f }
            try? await Task.sleep(for: .milliseconds(400))
            if let f = alertFailure() { return f }
            if let u = webView.url, AutoImageStore.writeGalleryID(from: u) == nil, !webView.isLoading {
                return .failure("글쓰기 페이지가 열리지 않았어요 (로그인이 필요하거나 차단됐을 수 있어요)", retryable: false)
            }
            // 페이지 로딩과 summernote 편집기·#upload 이벤트 바인딩까지 완전히 끝난 뒤에 등록해야 사진 업로드가 동작함
            if webView.isLoading { continue }
            if let is429 = await jsResult(
                "var t = (document.body && document.body.innerText) || ''; return t.length < 600 && t.indexOf('너무 많은 요청으로') >= 0 && t.indexOf('이용하실 수 없습니다') >= 0;",
                timeout: 3
            ) as? Bool, is429 {
                DCRateLimit.cooldown(seconds: 15)
                return .failure("요청이 몰려 잠시 후 다시 시도해요 (429)", retryable: true)
            }
            ready = (await jsResult(
                "return document.readyState === 'complete' && !!(window.__dcapp && window.__dcapp.nativeSubmit && document.getElementById('subject') && window.jQuery && (document.querySelector('.note-editable') || document.getElementById('textbox')));",
                timeout: 4
            ) as? Bool) == true
            if ready { break }
        }
        if let f = alertFailure() { return f }
        guard ready else { return .failure("글쓰기 페이지를 불러오지 못했어요", retryable: true) }
        // $(document).ready 핸들러(사진 #upload change 리스너 등) 부착 안정화 대기
        try? await Task.sleep(for: .milliseconds(400))
        if let f = alertFailure() { return f }
        let hasPhotos = ((payload["blocks"] as? [[String: Any]]) ?? []).contains { ($0["t"] as? String) == "image" }
        // 등록 호출이 시간 안에 안 돌아오면(nil) 올라갔는지 알 수 없으므로 다시 보내지 않고 알림 (단, JS alert가 뜬 경우는 alertFailure로 즉시 반환)
        let rawResult = await jsResult("return await window.__dcapp.nativeSubmit(p);", ["p": payload], timeout: hasPhotos ? 45 : 20)
        if let f = alertFailure() { return f }
        guard let r = rawResult as? String else {
            return .failure("등록 응답이 없어요. 글이 올라갔는지 목록에서 확인해 주세요", retryable: false)
        }
        switch r {
        case "submitted": break
        case _ where r.hasPrefix("blocked:"):
            let msg = String(r.dropFirst("blocked:".count))
            return .failure(msg, retryable: Self.isRetryablePostMessage(msg))
        case "needcheck":
            if let fail = await presentUploaderTurnstileCheck() { return fail }
        case "imgtimeout": return .failure("사진을 올리는 데 실패했어요", retryable: true)
        case _ where r.hasPrefix("imgmissing"): return .failure("사진이 다 올라가지 않았어요", retryable: true)
        case "notwrite", "nofield", "noinput", "noscript": return .failure("글쓰기 양식을 읽지 못했어요 (\(r))", retryable: true)
        default: return .failure("등록하지 못했어요 (\(r))", retryable: true)
        }
        // 등록 뒤: 글 화면(또는 목록)으로 넘어가면 성공, 안내 창이 뜨면 그 내용으로 실패
        let doneDeadline = Date().addingTimeInterval(20)
        while Date() < doneDeadline {
            if let f = alertFailure() { return f }
            try? await Task.sleep(for: .seconds(1))
            if let f = alertFailure() { return f }
            if let u = webView.url, AutoImageStore.writeGalleryID(from: u) == nil {
                if PostKey.from(u) != nil { return .success(u) }
                if Gallery.parse(u) != nil { return .success(nil) }
            }
            if let msg = await jsResult("return window.__dcapp && window.__dcapp.submitPopupText ? window.__dcapp.submitPopupText() : '';", timeout: 3) as? String, !msg.isEmpty {
                return .failure(msg, retryable: Self.isRetryablePostMessage(msg))
            }
        }
        return .failure("등록 응답이 없어요. 글이 올라갔는지 목록에서 확인하거나 글쓰기 제한(통신사 IP 등)을 확인해 주세요", retryable: false)
    }

    /// 숨은 업로더에서 Cloudflare 체크박스가 필요할 때, 이미 본문·사진이 채워진 `webView`를 그대로 모달 시트로 띄워 체크만 받음.
    /// 체크가 끝나 `nativeWait`가 자동 등록을 재개하면 시트를 닫고 `webView`를 다시 숨긴 채 완료 확인으로 이어감 (반환 nil = 통과).
    private func presentUploaderTurnstileCheck() async -> BackgroundPostOutcome? {
        uploaderCheckResumed = false
        guard let hostVC = presenter() else {
            return .failure("보안 확인(Cloudflare) 화면을 열지 못했어요", retryable: false)
        }
        var cancelled = false
        let sheetVC = UploaderTurnstileSheetController(webView: webView) {
            cancelled = true
        }
        let nav = UINavigationController(rootViewController: sheetVC)
        nav.modalPresentationStyle = .pageSheet
        nav.presentationController?.delegate = sheetVC
        hostVC.present(nav, animated: true)

        // 시트가 뜬 직후 Cloudflare 체크박스가 화면 가운데 보이도록 한 번 더 스크롤
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            _ = await self.call("""
            try {
                var el = document.querySelector('.cf-turnstile, #dc-turnstile, #turnstile-widget, iframe[src*="turnstile"], iframe[src*="challenges.cloudflare.com"]');
                if (el) el.scrollIntoView({ block: 'center' });
            } catch (e) {}
            """)
        }

        let deadline = Date().addingTimeInterval(120)
        var timedOut = true
        while Date() < deadline {
            if cancelled { timedOut = false; break }
            if uploaderAlertMessage != nil { timedOut = false; break }
            if uploaderCheckResumed { timedOut = false; break }
            if let u = webView.url, AutoImageStore.writeGalleryID(from: u) == nil { timedOut = false; break }
            if nav.presentingViewController == nil && !nav.isBeingPresented {
                cancelled = true
                timedOut = false
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }

        if nav.presentingViewController != nil {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                nav.dismiss(animated: true) { cont.resume() }
            }
        }

        // 시트에서 떼어낸 webView를 다시 숨은 상태로 keyWindow에 복귀
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        if let win = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow) {
            webView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            webView.alpha = 0.01
            webView.isUserInteractionEnabled = false
            win.addSubview(webView)
        }

        if let msg = uploaderAlertMessage {
            return .failure(msg, retryable: Self.isRetryablePostMessage(msg))
        }
        if cancelled {
            return .failure("보안 확인(Cloudflare)이 취소되었어요", retryable: false)
        }
        if timedOut {
            return .failure("보안 확인(Cloudflare) 시간이 초과되었어요", retryable: false)
        }
        return nil
    }

    private final class UploaderTurnstileSheetController: UIViewController, UIAdaptivePresentationControllerDelegate {
        private let targetWebView: WKWebView
        private let onCancel: () -> Void
        private var didNotifyCancel = false

        init(webView: WKWebView, onCancel: @escaping () -> Void) {
            self.targetWebView = webView
            self.onCancel = onCancel
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLoad() {
            super.viewDidLoad()
            title = "Cloudflare 보안 확인"
            view.backgroundColor = .systemBackground
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: "취소", style: .plain, target: self, action: #selector(cancelTapped))
            targetWebView.removeFromSuperview()
            targetWebView.alpha = 1
            targetWebView.isUserInteractionEnabled = true
            targetWebView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(targetWebView)
            NSLayoutConstraint.activate([
                targetWebView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                targetWebView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                targetWebView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                targetWebView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }

        @objc private func cancelTapped() {
            notifyCancel()
            dismiss(animated: true)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            notifyCancel()
        }

        private func notifyCancel() {
            guard !didNotifyCancel else { return }
            didNotifyCancel = true
            onCancel()
        }
    }

    /// 등록할 때 디시 imgSize 칸에 넣을 크기: 사진마다 크기가 다를 수 있으니 그중 가장 큰 것
    /// (작게 줄인 사진은 앱이 이미 줄였으니 더 줄어들 일이 없고, 큰 사진이 디시 쪽 설정에 다시 줄어드는 일도 없음)
    private static func submitImageSize(for s: NativeWriteSession) -> WriteImageSize {
        let sizes = s.blocks.compactMap(\.image).filter { $0.rawHTML == nil }.map { $0.size ?? WriteImageSize.current }
        return sizes.max(by: { $0.rank < $1.rank }) ?? WriteImageSize.current
    }

    /// 앱 시리즈 화면에서 쓴 제목·게시물 주소를 디시 시리즈 창에 채워 만듦 (디시 시리즈 창은 띄우지 않음).
    /// 성공하면 생긴 시리즈 칸을 앱 글쓰기 끝에 붙임. 결과 문자열을 돌려줌
    func submitSeries(title: String, urls: [String], existing: Int) async -> String {
        guard let s = nativeWrite else { return "nowrite" }
        let payload: [String: Any] = ["title": title, "urls": urls, "existing": existing]
        let r = await call("return window.__dcapp ? window.__dcapp.submitSeries(p) : 'noscript';", ["p": payload]) as? String ?? "error"
        guard nativeWrite === s else { return "gone" }
        switch r {
        case "ok":
            s.webFeature = "시리즈"
            finishWebFeature()
        case "limit": showToast("시리즈는 글 하나에 5개까지 만들 수 있어요")
        case "nourl": showToast("시리즈에 넣을 게시물 주소를 찾지 못했어요")
        case "notallowed": showToast("시리즈에 넣을 수 없는 게시물 주소가 있어요")
        case "invalid": showToast("시리즈 제목과 게시물 주소를 확인해 주세요")
        case "nofeature", "notwrite", "noscript": showToast("이 글에서는 시리즈를 만들 수 없어요")
        default: showToast("시리즈를 만들지 못했어요")
        }
        return r
    }

    /// 앱 투표 화면에서 만든 투표를 디시 투표 양식에 채워 등록 (디시 투표 창은 띄우지 않음).
    /// 보기 사진·기간·결과 공개·권한까지 디시 폼 칸과 같은 값으로 넣음. 성공하면 투표 칸을 앱 글쓰기 끝에 붙임
    func submitVote(title: String, options: [VoteSubmitOption], multi: Bool, multiCount: Int,
                    endDate: Bool, date: String, hour: String, minute: String,
                    preview: Bool, permission: String) async -> String {
        guard let s = nativeWrite else { return "nowrite" }
        let opts: [[String: Any]] = options.map { o in
            var d: [String: Any] = ["text": o.text]
            if let img = o.image {
                d["b64"] = img.data.base64EncodedString()
                d["mime"] = img.mime
                d["ext"] = img.ext
            }
            return d
        }
        let payload: [String: Any] = [
            "title": title, "options": opts, "multi": multi, "multiCount": multiCount,
            "endDate": endDate, "date": date, "hour": hour, "minute": minute,
            "preview": preview, "permission": permission,
        ]
        let r = await call("return window.__dcapp ? await window.__dcapp.submitVote(p) : 'noscript';", ["p": payload]) as? String ?? "error"
        guard nativeWrite === s else { return "gone" }
        switch r {
        case "ok":
            s.webFeature = "투표"
            finishWebFeature()
        case "hasPoll": showToast("투표는 하나만 등록할 수 있어요")
        case "invalid": showToast("제목과 보기를 확인해 주세요")
        case "nofeature", "notwrite", "noscript": showToast("이 글에서는 투표를 쓸 수 없어요")
        case _ where r.hasPrefix("imgfail"):
            let n = r.split(separator: ":").last.map(String.init) ?? ""
            showToast("보기 \(n)번 사진을 올리지 못했어요")
        default: showToast("투표를 만들지 못했어요")
        }
        return r
    }

    /// 동영상·디시콘·유튜브·투표: 디시 화면에서 그 기능을 열어 넣게 하고, 다 넣으면 앱 화면으로 가져옴
    func openWebFeature(_ kind: String, name: String) {
        guard let s = nativeWrite else { return }
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.openWebFeature(k) : 'none';", ["k": kind]) as? String
            guard nativeWrite === s else { return }
            if r == "opened" {
                s.webFeature = name
                s.showingWeb = true
            } else {
                showToast("이 갤러리에서는 \(name)을(를) 쓸 수 없어요")
            }
        }
    }

    /// 디시 화면에서 넣은 것(디시콘·동영상 등)을 앱 글쓰기 끝에 붙이고 앱 화면으로
    func finishWebFeature() {
        guard let s = nativeWrite else { return }
        Task {
            let added = Self.writeBlocks(from: await call("return window.__dcapp ? window.__dcapp.collectWebInserts() : [];"))
            let name = s.webFeature ?? "첨부"
            s.webFeature = nil
            s.showingWeb = false
            guard !added.isEmpty else { return }
            appendBlocks(added, to: s)
            showToast("\(name)을(를) 넣었어요")
        }
    }

    // MARK: 디시콘 바로 넣기

    /// 디시콘 목록 첫 화면: 탭(보유·최근 디시콘 묶음)과 지금 탭의 디시콘
    func dcconTabs() async -> (tabs: [DcconTab], current: String, items: [DcconItem])? {
        guard let r = await call("return window.__dcapp ? await window.__dcapp.dcconTabs() : null;") as? [String: Any] else { return nil }
        let tabs = (r["tabs"] as? [[String: Any]] ?? []).map { t in
            DcconTab(idx: t["idx"] as? String ?? "", folder: t["folder"] as? String ?? "",
                     name: t["name"] as? String ?? "", thumb: (t["thumb"] as? String).flatMap(URL.init(string:)))
        }
        let current = r["current"] as? String ?? ""
        var items = Self.dcconItems(r["items"])
        var all = tabs
        if !RecentDccon.load().isEmpty {
            if !all.contains(where: { $0.idx == "0" }) { all.insert(DcconTab(idx: "0", folder: "", name: "최근", thumb: nil), at: 0) }
            if current == "0" { items = RecentDccon.merged(with: items) }
        }
        return (all, current, items)
    }

    func dcconItems(_ tab: DcconTab) async -> [DcconItem] {
        let list = Self.dcconItems(await call("return window.__dcapp ? await window.__dcapp.dcconItems(i, f) : [];",
                                              ["i": tab.idx, "f": tab.folder]))
        return tab.idx == "0" ? RecentDccon.merged(with: list) : list
    }

    private static func dcconItems(_ any: Any?) -> [DcconItem] {
        (any as? [[String: Any]] ?? []).map { d in
            DcconItem(pkg: d["pkg"] as? String ?? "", detail: d["detail"] as? String ?? "",
                      alt: d["alt"] as? String ?? "", src: (d["src"] as? String).flatMap(URL.init(string:)))
        }
    }

    /// 고른 디시콘을 디시 방식 그대로 칸으로 만들어 글 끝에 붙임
    func insertDccon(_ item: DcconItem, preview: UIImage?) async -> Bool {
        guard let s = nativeWrite else { return false }
        let r = await call("return window.__dcapp ? window.__dcapp.dcconMake(p, d) : {error:'noscript'};",
                           ["p": item.pkg, "d": item.detail]) as? [String: Any] ?? [:]
        if let err = r["error"] as? String {
            showToast(err == "denied" ? "이 디시콘은 쓸 수 없어요" : "디시콘을 넣지 못했어요")
            return false
        }
        var blocks = Self.writeBlocks(from: r["blocks"])
        guard !blocks.isEmpty else { showToast("디시콘을 넣지 못했어요"); return false }
        if let preview, blocks.count == 1 { blocks[0].image?.preview = preview }
        appendBlocks(blocks, to: s)
        RecentDccon.add([item])
        return true
    }

    /// 페이지에서 받은 칸 목록 → 앱 글쓰기 칸
    private static func writeBlocks(from any: Any?) -> [WriteBlock] {
        (any as? [[String: Any]] ?? []).compactMap { p in
            if p["t"] as? String == "raw" {
                return WriteBlock(image: WriteImage(data: Data(), mime: "", ext: "", preview: nil,
                                                    rawHTML: p["html"] as? String ?? "",
                                                    remoteURL: (p["src"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) },
                                                    label: p["label"] as? String))
            }
            if let t = p["text"] as? String { return WriteBlock(text: t) }
            return nil
        }
    }

    /// 글 끝(마지막 빈 글자 칸 앞)에 칸 붙이기 → 길게 눌러 끌어서 옮길 수 있음
    private func appendBlocks(_ added: [WriteBlock], to s: NativeWriteSession) {
        guard !added.isEmpty else { return }
        if let last = s.blocks.last, last.image == nil, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s.blocks.insert(contentsOf: added, at: s.blocks.count - 1)
        } else {
            s.blocks.append(contentsOf: added)
        }
        s.normalize()
        loadRemotePreviews(s)
    }

    /// 디시 원래 글쓰기 화면으로 (지금까지 쓴 제목·내용은 옮김)
    func switchToWebWrite() {
        guard let s = nativeWrite else { return }
        nativeSkipURL = webView.url
        let draft = Draft(id: UUID(), galleryID: s.galleryID, title: s.title, body: s.body, preview: "",
                          isHTML: false, isAuto: true, updatedAt: Date(), writeURL: webView.url)
        let hadImages = !s.images.isEmpty
        nativeWrite = nil
        if s.hasText { restoreDraft(draft, message: hadImages ? "제목·내용을 옮겼어요 (사진은 다시 첨부해 주세요)" : "디시 화면으로 옮겼어요") }
    }

    /// 앱 글쓰기 ← : 쓰던 게 있으면 자동 저장하고 뒤로
    // MARK: - 갤러리 차단 (매니저에게 차단당한 경우): 디시가 준 문구를 보여 주고 이전 화면으로

    /// 디시가 글·댓글을 막으며 띄우는 안내 문구인지 (사용자가 직접 한 차단·해제 안내는 제외)
    nonisolated static func looksLikeBan(_ message: String) -> Bool {
        // 금지어 안내(등록 문구만 막힘)는 글쓰기를 닫지 않음 — 금지어 자리를 선택해 보여 주기 위해
        if message.contains("금지어") || message.contains("금칙어") || message.contains("금지 단어") || message.contains("금칙") { return false }
        guard message.contains("차단") || message.contains("이용 제한") || message.contains("이용제한") else { return false }
        let own = ["차단 등록", "차단 해제", "차단이 해제", "숨김 적용", "차단 및 삭제", "일일 차단", "차단 기간", "차단 사유", "차단할", "고정닉", "이미지 차단", "차단하시"]
        return !own.contains { message.contains($0) }
    }

    /// 차단 안내: 디시가 준 문구만 그대로 보여 줌 (문구를 못 받았으면 짧게 알림)
    private func showBanAlert(message: String) {
        guard let vc = presenter(), !(vc is UIAlertController) else { return }
        let text = message.isEmpty ? "차단된 갤러리예요" : message
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "확인", style: .default))
        vc.present(alert, animated: true)
    }

    /// 새 글을 등록하고 글 목록으로 돌아왔을 때, 목록에서 방금 쓴 글(제목이 같은 글)을 찾아 오른쪽 화면에서 엶 (목록에 늦게 뜨면 몇 번 다시 찾음)
    private func openWrittenPostFromList(title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Task {
            for attempt in 0..<4 {
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 700 : 1300))
                // 그 사이 다른 곳으로 옮겼거나 글이 이미 열렸으면 그만둠
                guard let u = webView.url, Gallery.parse(u) != nil, PostKey.from(u) == nil else { return }
                if let href = await call("return window.__dcapp ? window.__dcapp.findPostByTitle(t) : null;", ["t": t]) as? String,
                   let url = URL(string: href), openWrittenPost?(url) == true { return }
                if attempt == 2 { reload() }      // 목록에 아직 없으면 새로고침해서 다시 찾음
            }
        }
    }

    /// 글 수정 주소(/write/갤ID/modify/글번호) → 그 글 주소
    nonisolated static func postURL(fromModifyURL url: URL) -> URL? {
        let p = url.pathComponents.filter { $0 != "/" }
        guard p.count >= 4, p[2] == "modify", let no = Int(p[3]) else { return nil }
        let prefix = p[0] == "writemini" ? "mi$" : (p[0] == "writepr" ? "pr$" : "")
        return DCGalleryID.postURL(prefix + p[1], no: no, comments: false)
    }

    /// 등록이 오래 걸릴 때 강제로 나가기: 진행 중인 로딩을 멈추고 글쓰기 화면을 닫고 이전 화면으로 (내용은 등록 직전에 자동 저장돼 있음)
    /// 등록이 오래 걸릴 때 '재시도': 글쓰기 페이지를 새로 불러온 뒤 같은 내용으로 다시 등록
    /// (새로고침이 아니라 주소를 다시 여는 것이라 등록 요청이 한 번 더 전송되지는 않음. 코드 입력이 있으면 새 코드를 받아 두고 직접 입력하게 함)
    func retrySubmitNative() {
        guard let s = nativeWrite, s.submitting else { return }
        guard let u = webView.url, AutoImageStore.writeGalleryID(from: u) != nil else {
            showToast("글쓰기 페이지를 다시 불러올 수 없어요. 글쓰기 취소 후 임시저장에서 이어 쓰세요")
            return
        }
        DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                   preview: String(s.body.prefix(200)), isHTML: false, writeURL: u,
                                   parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
        retrySession = s
        s.loaded = false
        s.submitToken = UUID()      // 진행 중이던 등록 호출이 페이지가 바뀌며 '오류'로 끝나도 결과를 무시하게
        showToast("글쓰기 페이지를 다시 불러와요…")
        webView.stopLoading()
        webView.load(URLRequest(url: u))
        // 40초 안에 다시 열리지 않으면 '등록 중'을 풀어 직접 다시 등록할 수 있게
        Task {
            try? await Task.sleep(for: .seconds(40))
            if retrySession === s {
                retrySession = nil
                if nativeWrite === s, s.submitting {
                    s.submitting = false
                    s.loaded = true
                    showToast("페이지를 다시 불러오지 못했어요. 등록을 다시 눌러 주세요")
                }
            }
        }
    }

    /// 재시도로 글쓰기 페이지가 다시 열렸을 때: 양식을 읽고 → (코드 입력이 없으면) 바로 다시 등록
    private func continueRetry(_ s: NativeWriteSession) {
        Task {
            // 페이지 스크립트·글쓰기 양식이 준비될 때까지 기다림 (준비 전에 읽으면 앱 글쓰기 화면이 닫힐 수 있음)
            var ready = false
            for _ in 0..<40 {
                ready = (await call("return !!(window.__dcapp && document.getElementById('subject'));") as? Bool) == true
                if ready { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard nativeWrite === s else { return }
            let info: [String: Any]? = ready ? await readWriteInfo(s) : nil
            guard nativeWrite === s else { return }
            s.loaded = true
            s.submitting = false
            if s.hasCaptcha {
                s.captcha = ""
                showToast("새 코드를 입력하고 등록을 눌러 주세요")
            } else if info != nil {
                submitNative()
            } else {
                showToast("글쓰기 페이지를 읽지 못했어요. 다시 등록을 눌러 주세요")
            }
        }
    }

    /// 글쓰기 화면을 닫을 때 안전하게 현재 글쓰던 갤러리 목록으로 복귀 (이중 뒤로가기 및 이전 갤러리 튕김 방지)
    private func leaveWritePageSafely(for galleryID: String) {
        let bareGID = DCGalleryID.bare(galleryID)
        if let cur = webView.url, AutoImageStore.writeGalleryID(from: cur) == nil {
            if let g = Gallery.parse(cur), DCGalleryID.bare(g.id) == bareGID {
                return   // 이미 현재 글쓰던 갤러리 목록으로 돌아온 상태 → 추가 swipeBack 금지
            }
        }
        if let cur = webView.url, AutoImageStore.writeGalleryID(from: cur) != nil {
            if let target = backTarget(),
               let tg = Gallery.parse(target.url),
               DCGalleryID.bare(tg.id) == bareGID {
                swipeBack()
            } else {
                load(Self.galleryListURL(for: galleryID, writeURL: webView.url))
            }
            return
        }
        swipeBack()
    }

    func forceCloseNativeWrite(quiet: Bool = false) {
        guard let s = nativeWrite else { return }
        webView.stopLoading()
        DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                   preview: String(s.body.prefix(200)), isHTML: false, writeURL: webView.url,
                                   parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
        s.submitting = false
        nativeRecovery = nil
        pendingWriteRecovery = nil
        nativeWrite = nil
        if !quiet { showToast("글쓰기를 취소했어요. 쓰던 내용은 임시저장에 있어요") }
        leaveWritePageSafely(for: s.galleryID)
    }

    /// 나가는 글쓰기 화면을 목록 페이지가 그려진 뒤에 닫음 (150ms 여유: 첫 프레임 전에 /write가 비치지 않게)
    private func scheduleCloseNativeWrite(_ s: NativeWriteSession) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.nativeWrite === s else { return }
            self.nativeWrite = nil
        }
    }

    func closeNativeWrite(silent: Bool = false) {
        guard let s = nativeWrite, !s.closing else { return }
        if !silent, s.hasText || s.hasUserImages {
            DraftStore.shared.autosave(galleryID: s.galleryID, title: s.title, body: s.body,
                                       preview: String(s.body.prefix(200)), isHTML: false, writeURL: webView.url,
                                       parts: s.draftParts(), head: s.head.isEmpty ? nil : s.head)
            showToast("쓰던 글을 자동 임시저장했어요")
        }
        // 바로 닫으면 뒤의 웹뷰가 아직 /write 페이지라 디시 원본 글쓰기가 잠깐 비침 → 가림막을 덮어 두고 목록으로 옮긴 뒤 닫음
        // (목록 페이지가 열리면 didFinish에서 nativeWrite가 비워짐)
        s.closing = true
        nativeRecovery = nil
        pendingWriteRecovery = nil
        leaveWritePageSafely(for: s.galleryID)
        Task { @MainActor [weak self] in
            // 목록으로 가는 이동이 시작되지 않았으면(돌아갈 곳 없음 등) 바로 닫음
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, self.nativeWrite === s else { return }
            if !self.webView.isLoading { self.nativeWrite = nil; return }
            // 이동이 오래 걸려도 10초 뒤에는 닫음
            try? await Task.sleep(for: .seconds(10))
            if self.nativeWrite === s { self.nativeWrite = nil }
        }
    }

    // MARK: - 읽은 글 / 작성한 글 기록

    private func recordHistory() {
        guard let url = webView.url else { return }
        if let key = PostKey.from(url) {
            ReadPostStore.shared.markRead(key, title: Gallery.cleanTitle(title))
            NotificationCenter.default.post(name: Self.postReadNotification, object: self)
            let pending = pendingWritten
            Task {
                let info = await call("return window.__dcapp ? window.__dcapp.articleIdentity() : null;") as? [String: Any]
                let realTitle = info?["title"] as? String ?? ""
                if !realTitle.isEmpty { ReadPostStore.shared.setTitle(realTitle, for: key) }
                // 글쓰기 등록 직후 2분 안에 같은 갤러리 글이 열리면 = 방금 쓴 글
                guard let p = pending, Date().timeIntervalSince(p.at) < 120,
                      DCGalleryID.bare(PostKey.gallery(key)) == DCGalleryID.bare(p.gallery) else { return }
                pendingWritten = nil
                let account = CredentialStore.currentAccountID
                let who = WriterIdentity(account: account,
                                         nick: account == nil ? ((info?["nick"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? p.nick) : nil,
                                         ip: account == nil ? (info?["ip"] as? String) : nil)
                WrittenStore.shared.add(WrittenItem(kind: .post, key: key, title: realTitle.isEmpty ? p.title : realTitle,
                                                    snippet: "", date: Date(), who: who))
            }
        } else if Gallery.parse(url) != nil, isGalleryListPage {
            refreshReadMarks()
        }
    }

    /// 글 목록에서 읽은 글을 보라색으로 (분할 화면에서 오른쪽 글을 읽으면 왼쪽 목록도 바로 갱신)
    func refreshReadMarks() {
        guard let url = webView.url, let g = Gallery.parse(url), isGalleryListPage else { return }
        let prefix = g.kind == .mini ? "mi$" : (g.kind == .person ? "pr$" : "")
        let keys = ReadPostStore.shared.readKeys(gallery: prefix + g.id)
        Task {
            await call("if (window.__dcapp) window.__dcapp.setReadPosts(k); return true;", ["k": Array(keys)])
            applyListFilter()
        }
    }

    /// 지금 글 목록의 갤러리 키 (읽은 글과 같은 형식: 미니 mi$, 인물 pr$) — 말머리 필터는 갤러리마다 따로 둠
    /// 주소가 어느 갤러리인지 (galleryFilterKey와 같은 형식: 미니 mi$, 인물 pr$). 갤러리 밖이면 nil
    static func headGalleryKey(_ url: URL?) -> String? {
        guard let u = url, let g = Gallery.parse(u) else { return nil }
        return (g.kind == .mini ? "mi$" : (g.kind == .person ? "pr$" : "")) + g.id
    }

    var galleryFilterKey: String? {
        guard let u = webView.url, let g = Gallery.parse(u) else { return nil }
        return (g.kind == .mini ? "mi$" : (g.kind == .person ? "pr$" : "")) + g.id
    }

    /// 게시물 필터를 지금 글 목록에 적용 (말머리 줄 깔때기)
    func applyListFilter() {
        let f = ListFilterStore.shared.filter
        let key = galleryFilterKey
        let arg: Any = f.activeIn(key) ? f.script(for: key) : NSNull()
        Task { await call("if (window.__dcapp) window.__dcapp.setListFilter(f); return true;", ["f": arg]) }
    }

    // MARK: - 글쓰기 등록

    /// 상단바 '등록' → 디시 글쓰기 화면의 등록 버튼을 대신 누름
    func submitWrite() {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.submitWrite() : 'none';") as? String
            if r != "clicked" { showToast("등록 버튼을 못 찾았어요 (페이지 구조 진단을 보내주세요)") }
        }
    }

    // MARK: - 글쓰기 제목 ⇄ 내용 이동

    /// 키보드 위 < > : 제목 칸 ⇄ 내용 칸으로 커서 옮기기
    func moveWriteFocus(forward: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        FocusUnlock.allow(for: 1.0)          // 앱 버튼으로 옮기는 거라 스크립트 focus로도 키보드 유지
        Task { await call("return window.__dcapp ? window.__dcapp.moveWriteFocus(f) : 'none';", ["f": forward]) }
    }

    // MARK: - 키보드 내리기

    /// 웹페이지 입력칸의 포커스를 풀어 키보드를 내림
    func dismissKeyboard() {
        webView.evaluateJavaScript("document.activeElement && document.activeElement.blur && document.activeElement.blur(); true", completionHandler: nil)
        webView.endEditing(true)
    }

    // MARK: - 갤러리 정보 보기

    func openGalleryInfo() {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.openGalleryInfo() : 'none';") as? String
            if r == "none" || r == nil {
                showToast("갤러리 정보를 열 수 없는 화면이에요 (갤러리 목록 화면에서 눌러 주세요)")
            }
        }
    }

    // MARK: - 갤러리 관리 내역

    func openManageLog() {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.openManageLog() : 'none';") as? String
            if r == "none" || r == nil {
                // 글 보기 등 '갤러리 정보' 창이 없는 화면: 관리 내역 주소로 바로 이동 (디시가 모든 갤러리에 같은 주소를 씀)
                if let url = webView.url, let g = Gallery.parse(url), g.kind == .board,
                   let target = URL(string: "https://m.dcinside.com/managehistory/minor/\(g.id)") {
                    load(target)
                } else {
                    showToast("관리 내역을 열 수 없는 화면이에요 (갤러리 목록 화면에서 눌러 주세요)")
                }
            }
        }
    }

    // MARK: - 갤러리 공지

    func openNotice() {
        Task {
            let r = await call("return window.__dcapp ? window.__dcapp.openNotice() : 'none';") as? String
            if r == "none" || r == nil {
                showToast("공지를 열 수 없는 화면이에요 (갤러리 목록 화면에서 눌러 주세요)")
            }
        }
    }

    // MARK: - 말머리

    /// 지금 갤러리 페이지의 말머리 탭 (이름, 주소)
    func headTabs() async -> [HeadTab] {
        guard let list = await call("return window.__dcapp ? window.__dcapp.headTabs() : [];") as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let name = d["name"] as? String, let s = d["url"] as? String, let u = URL(string: s) else { return nil }
            return HeadTab(name: name, url: u)
        }
    }

    // MARK: - 토스트 알림

    /// onTap이 있으면 토스트를 눌러 그 동작을 실행하고 토스트를 닫음 (화살표 표시, 터치도 받음)
    func showToast(_ text: String, seconds given: Double? = nil, onTap: (() -> Void)? = nil) {
        toastTask?.cancel()
        toast = text
        toastAction = onTap
        // 제목과 이유·재시도 권유가 함께 나오는 여러 줄 알림은 읽을 시간을 더 줌 (필요하면 호출하는 쪽에서 지정)
        let seconds: Double = given ?? (text.contains("\n") ? 4.5 : 1.8)
        toastTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { toast = nil; toastAction = nil }
        }
    }

    /// 검색어가 바뀔 때마다 (살짝 기다렸다가) 페이지에서 찾아 하이라이트
    func runFind() {
        findTask?.cancel()
        let q = findQuery
        findTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let r = await call("return window.__dcapp && window.__dcapp.findInPage ? window.__dcapp.findInPage(q) : null;", ["q": q]) as? [String: Any]
            guard !Task.isCancelled else { return }
            findCount = (r?["count"] as? NSNumber)?.intValue ?? 0
            findIndex = (r?["index"] as? NSNumber)?.intValue ?? 0
        }
    }

    func findStep(_ delta: Int) {
        guard findCount > 0 else { return }
        Task { @MainActor in
            let r = await call("return window.__dcapp && window.__dcapp.findStep ? window.__dcapp.findStep(d) : null;", ["d": delta]) as? [String: Any]
            findCount = (r?["count"] as? NSNumber)?.intValue ?? 0
            findIndex = (r?["index"] as? NSNumber)?.intValue ?? 0
        }
    }

    private func clearFind() {
        findTask?.cancel()
        findCount = 0; findIndex = 0
        Task { _ = await call("if (window.__dcapp && window.__dcapp.findClear) window.__dcapp.findClear(); return true;") }
    }

    /// 토스트를 눌렀을 때: 동작을 실행하고 닫음
    func tapToast() {
        let action = toastAction
        toastTask?.cancel()
        toast = nil
        toastAction = nil
        action?()
    }

    /// 보안 확인(Cloudflare)이 늦거나 실패했을 때 댓글 입력창에 띄우는 알림: 첫 줄은 상태, 다음 줄은 이유와 재시도 권유
    static func tsWaitToast(_ result: String?) -> String {
        let title = result == "tserror" ? "보안 확인에 실패했어요" : "보안 확인이 아직 진행 중이에요"
        return title + "\n데이터 속도가 느려 보안 확인(Cloudflare) 처리가 지연되고 있어요. 잠시 기다린 뒤 다시 등록을 눌러 주세요."
    }

    /// 데이터가 느려 보안 확인이 늦어질 때 디시가 띄우는 안내에 이유와 재시도 권유를 덧붙임 (해당하지 않으면 nil)
    nonisolated static func slowNetworkNote(for message: String) -> String? {
        let tsWait = message.contains("보안 확인") && (message.contains("진행") || message.contains("확인 중"))
        guard tsWait || message.contains("등록되지 않았") else { return nil }
        return "데이터 속도가 느려 보안 확인 처리가 지연되고 있을 수 있어요. 잠시 기다린 뒤 다시 등록을 눌러 주세요."
    }

    func pickParent() {
        Task { await call("if (window.__dcapp) window.__dcapp.pickParent(); return true;") }
    }

    func clearPick() {
        Task { await call("if (window.__dcapp) window.__dcapp.clearPick(); return true;") }
    }

    // MARK: - 알림: 차단한 사람이 보낸 것 거르기

    /// 디시 알림에는 작성자가 없어서, 새 알림마다 그 글을 한 번 불러와 해당 댓글 작성자를 확인
    private func addAlarmsSkippingBlocked(_ raw: [[String: Any]]) {
        let cands = AlarmStore.shared.candidates(raw)
        guard !cands.isEmpty else { return }
        Task {
            var keep: [AlarmItem] = [], skip: [AlarmItem] = []
            for item in cands {
                guard let cno = item.commentNo, !FilterStore.shared.settings.users.isEmpty else { keep.append(item); continue }
                // 알림마다 글 한 쪽씩 받으므로 요청 제한 중에는 건너뛰고(그냥 보여 줌), 평소에도 간격을 둠
                if DCRateLimit.active { keep.append(item); continue }
                try? await Task.sleep(for: .milliseconds(1200))
                let a = await call("return window.__dcapp ? await window.__dcapp.alarmAuthor(g, n, c) : null;",
                                   ["g": item.galleryID, "n": item.postNo, "c": cno]) as? [String: Any]
                let nick = a?["nick"] as? String ?? "", ip = a?["ip"] as? String ?? "", id = a?["id"] as? String ?? ""
                if a != nil, FilterStore.shared.isBlocked(nick: nick, ip: ip, id: id, gallery: DCGalleryID.bare(item.galleryID)) {
                    skip.append(item)
                } else {
                    keep.append(item)      // 못 찾으면(댓글이 다른 페이지 등) 그냥 보여줌
                }
            }
            AlarmStore.shared.finishCheck(keep: keep, skip: skip)
        }
    }

    // MARK: - 진단

    func diagnose() async -> String {
        let page = (await call("return window.__dcapp ? window.__dcapp.diagnose() : '스크립트가 로드되지 않았어요: ' + location.href;") as? String)
            ?? "진단 정보를 가져오지 못했어요."
        return StatusBarStyler.diagnostics() + "\n" + barHideDiagnostics() + "\n" + commentDiagnostics() + "\n" + shareDiagnostics() + "\n" + page
    }

    /// 진단: 공유 기능 상태 (현재 URL, 윈도우/프레젠터 준비 여부, 마지막 공유 시도 결과)
    func shareDiagnostics() -> String {
        let top = activeTopController()
        let topName = top.map { String(describing: type(of: $0)) } ?? "nil"
        let dismissing = top?.isBeingDismissed == true ? "Y" : "N"
        let curURL = url?.absoluteString ?? "nil"
        return "share: url=\(curURL) webWin=\(webView.window != nil ? "Y" : "N") top=\(topName) dismissing=\(dismissing) last=\(lastShareDiag)"
    }

    /// 진단: 앱 댓글 입력창 상태 (열림·등록 중), 체크 대기 여부, 재시도 말풍선, 체크 신호 횟수와 마지막 시각
    func commentDiagnostics() -> String {
        let box = commentCompose.map { $0.sending ? "열림(등록 중)" : "열림" } ?? "없음"
        let last = lastCheckSignalAt.map { "\(Int(Date().timeIntervalSince($0)))초 전" } ?? "없음"
        return "comment: 앱 입력창=\(box) 체크대기=\(tsCheckOn ? "Y" : "N") 재시도말풍선=\(isRetryingComment ? "Y" : "N") 체크신호=\(tsCheckCount)회 마지막=\(last)"
    }

    private func noteCheckSignal() {
        tsCheckCount += 1
        lastCheckSignalAt = Date()
    }

    /// 컨트롤바 숨김 판정에 쓰는 값 (실기기에서 숨김이 안 먹힐 때 이 줄들로 원인을 좁힘)
    /// samples: user=손가락·관성 / flap=깃발만 꺼진(직전 0.3초 안에 손가락 있었음) / idle=손가락과 무관 / windowSkip=상단바 변화 직후 0.5초 건너뜀 / widthChg=화면 폭 변화
    /// toggles: hide·show 횟수와 마지막 전환 (hide가 0이면 판정이 안 걸린 것, 0이 아닌데 안 숨으면 화면 쪽 문제)
    private func barHideDiagnostics() -> String {
        let sv = webView.scrollView
        let style = Profile.defaults.string(forKey: ControlBarItem.autoHideStyleKey) ?? ControlBarItem.autoHideStyleScrolling
        let autoHide = Profile.defaults.object(forKey: ControlBarItem.autoHideKey) as? Bool ?? true
        let st = barStats
        let ago = st.lastToggleAt == .distantPast ? "-" : String(format: "%.0fs", Date().timeIntervalSince(st.lastToggleAt))
        return [
            "--- 컨트롤바 숨김 ---",
            "autoHideBar=\(autoHide) autoHideStyle=\(style)",
            "barHiddenByDirection=\(barHiddenByDirection) commentsInView=\(commentsInView) isScrolling=\(isScrolling)",
            "off=\(Int(sv.contentOffset.y)) insetTop=\(Int(sv.adjustedContentInset.top)) bounds=\(Int(sv.bounds.width))x\(Int(sv.bounds.height)) barRefY=\(Int(barRefY))",
            "samples: user=\(st.user) flap=\(st.flap) idle=\(st.idle) windowSkip=\(st.windowSkip) widthChg=\(st.widthChanges)",
            "toggles: hide=\(st.hide) show=\(st.show) cmtShow=\(st.cmtShow) last=\(st.lastToggle) \(ago) ago | navReset=\(st.navResets)",
            "view: tucked=\(viewTucked) tuckCount=\(viewTuckCount) changedAgo=\(viewTuckChangedAt == .distantPast ? "-" : String(format: "%.0fs", Date().timeIntervalSince(viewTuckChangedAt)))",
            "tracking=\(sv.isTracking) dragging=\(sv.isDragging) decelerating=\(sv.isDecelerating)",
        ].joined(separator: "\n")
    }

    // MARK: - 캡처

    func captureVisible() async {
        await call("if (window.__dcapp) window.__dcapp.clearPick(); return true;")
        guard let image = try? await webView.takeSnapshot(configuration: nil) else { return }
        captured = PageCapture.makeCaptured(image)
    }

    func captureFullPage() async {
        isCapturing = true
        defer { isCapturing = false }
        await call("return window.__dcapp ? window.__dcapp.prepareCapture() : 0;")
        try? await Task.sleep(for: .milliseconds(1000))   // 지연 로딩 이미지 기다리기
        guard let data = try? await webView.pdf(configuration: WKPDFConfiguration()),
              let image = PageCapture.image(fromPDF: data) else { return }
        captured = PageCapture.makeCaptured(image)
    }

    // MARK: - 로그인 자동 입력 / 저장

    /// 계정 전환 로그인 중: 디시 로그인 화면 대신 '로그인 중…'을 보여 줌. 오래 걸리면(오류·캡차 등) 풀어서 원래 화면이 보이게
    private var loginCoverTask: Task<Void, Never>?

    private func showLoginCover() {
        loginCover = "로그인 중…"
        loginCoverTask?.cancel()
        loginCoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.loginCover = nil
        }
    }

    private func hideLoginCover() {
        loginCoverTask?.cancel()
        loginCoverTask = nil
        loginCover = nil
    }

    private func autofillLogin() {
        if manualLogin { return }
        let switching = pendingLogin != nil
        guard let cred = pendingLogin ?? CredentialStore.load() else { return }
        let auto = switching || Profile.defaults.bool(forKey: "autoLogin")
        Task {
            let result = await call("return window.__dcapp ? window.__dcapp.fillLogin(id, pw, auto, 0, force) : 'none';",
                                    ["id": cred.id, "pw": cred.password, "auto": auto, "force": switching]) as? String
            // 자동 입력을 할 수 없었으면(앱 스크립트가 없음) 가림막을 풀어 디시 화면이 보이게. 칸을 기다리는 중('waiting')이면 그대로 둠
            if switching, result == "none" || result == "skipped" { hideLoginCover() }
        }
    }

    private func offerToSaveCredential() {
        // 로그인에 성공한 계정을 "현재 계정"으로 표시
        let loggedIn = pendingCredential ?? pendingLogin
        pendingLogin = nil
        if let loggedIn { CredentialStore.currentAccountID = loggedIn.id }

        guard let cred = pendingCredential else { return }
        pendingCredential = nil
        if CredentialStore.contains(cred) { return }     // 이미 저장된 계정
        let isUpdate = CredentialStore.all().contains { $0.id == cred.id }

        let alert = UIAlertController(
            title: isUpdate ? "비밀번호 갱신" : "계정 저장",
            message: isUpdate
                ? "'\(cred.id)' 계정의 저장된 비밀번호를 새 비밀번호로 바꿀까요?"
                : "'\(cred.id)' 계정을 이 기기 키체인에 암호화해서 저장할까요?\n설정 → 계정에서 눌러서 바로 전환할 수 있어요.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "나중에", style: .cancel))
        alert.addAction(UIAlertAction(title: "저장", style: .default) { _ in
            CredentialStore.save(cred)
        })
        presenter()?.present(alert, animated: true)
    }
}

// MARK: - 페이지에서 오는 메시지

extension WebViewModel: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "cmttext":   // 댓글 글자를 길게 누름 → 댓글 내용만 따로 띄움
            let t = (body["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            var item = CommentTextItem(nick: body["nick"] as? String ?? "", text: t)
            item.point = CGPoint(x: (body["x"] as? NSNumber)?.doubleValue ?? 0, y: (body["y"] as? NSNumber)?.doubleValue ?? 0)
            commentTextPrompt = item
            // 잠깐 뒤 저절로 사라짐 (그 사이 다른 댓글을 누르면 새 것으로 바뀜)
            let id = item.id
            Task {
                try? await Task.sleep(for: .seconds(4))
                if commentTextPrompt?.id == id { commentTextPrompt = nil }
            }
        case "longpress":
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if isMemoPickMode {
                setMemoPickMode(false)                       // 한 번 고르면 모드 종료
                memoRequest = BlockRequest(body)
                return
            }
            if isBlockPickMode { setBlockPickMode(false) }   // 한 번 고르면 모드 종료
            var req = BlockRequest(body)
            req.pageURL = webView.url
            blockRequest = req
        case "draft":
            if let gid = currentWriteGalleryID {
                DraftStore.shared.autosave(galleryID: gid,
                                           title: body["title"] as? String ?? "",
                                           body: body["body"] as? String ?? "",
                                           preview: body["text"] as? String ?? "",
                                           isHTML: body["html"] as? Bool ?? false,
                                           writeURL: webView.url)
            }
        case "mediaPlay":   // 웹 화면에서 영상·소리가 시작됨 → 배경 음악 유지 중이면 오디오 세션을 다시 맞춤
            BackgroundAudio.reassertAfterMediaStart()
        case "voteImage":   // 투표 보기 썸네일 → 디시 전체 화면 대신 앱의 미리보기 창
            if let s = body["url"] as? String, let u = URL(string: s), u.scheme == "https", Self.isDCURL(u) {   // dcinside.co.kr 사진 서버도 허용
                // Referer: 투표 iframe의 주소 (없으면 보던 글 주소)
                let ref = (body["ref"] as? String).flatMap { URL(string: $0) }
                votePreview = VotePreviewItem(url: u, pageURL: webView.url, referer: ref)
            }
        case "images":
            let urls = (body["urls"] as? [String] ?? []).compactMap(URL.init(string:))
            if !urls.isEmpty {
                imageViewer = ImageViewerItem(urls: urls, index: (body["index"] as? NSNumber)?.intValue ?? 0, pageURL: webView.url,
                                              keys: body["keys"] as? [String],
                                              slots: (body["slots"] as? [NSNumber])?.map(\.intValue),
                                              allCount: (body["allCount"] as? NSNumber)?.intValue ?? 0,
                                              allFilenos: (body["allFilenos"] as? [NSNumber])?.map(\.intValue))
            }
        case "checkimg":   // 차단한 사진과 키는 안 맞지만 사진이 있음 → 사진 생김새를 받아 같은 사진이면 페이지에서 가림
            let key = body["key"] as? String ?? "", urlString = body["url"] as? String ?? ""
            guard !key.isEmpty, !urlString.isEmpty else { break }
            Task {
                let filters = FilterStore.shared
                var blocked = false
                if filters.settings.images.contains(where: { $0.hash != nil }), let h = await ImageBlockHash.fetch(urlString) {
                    filters.recordImageHash(key: key, hash: h)      // 차단 상태 판별·해제에 쓰려고 키↔해시를 기억
                    blocked = filters.imageHashBlocked(h)
                }
                // 같은 사진이 아니면 (실험적 기능이 켜져 있을 때) 생김새가 비슷한지 확인
                if !blocked { blocked = await filters.checkSimilarImage(key: key, src: urlString) }
                await call("if (window.__dcapp && window.__dcapp.finishImageCheck) window.__dcapp.finishImageCheck(k, b); else if (b && window.__dcapp) window.__dcapp.markBlockedImageKey(k); return true;", ["k": key, "b": blocked])
            }
        case "headfunnel":   // 말머리 줄 깔때기의 자리 (없으면 on = false) → 불러오는 링을 그 위에 그림
            if body["on"] as? Bool == true, let x = body["x"] as? NSNumber, let top = body["top"] as? NSNumber, let dy = body["dy"] as? NSNumber {
                funnelSpot = FunnelSpot(x: x.doubleValue, top: top.doubleValue, dy: dy.doubleValue, dark: body["dark"] as? Bool ?? false)
            } else {
                funnelSpot = nil
            }
        case "homebusy":   // 홈 순위를 받는 중인지
            let on = body["on"] as? Bool ?? false
            if homeDataLoading != on { homeDataLoading = on }
        case "listfilter":   // 말머리 줄 맨 왼쪽 깔때기 버튼 → 게시물 필터 시트
            listFilterTick += 1
        case "headnames":   // 글 목록 말머리 이름들 → 필터 시트의 말머리 고르기
            let names = (body["names"] as? [String]) ?? []
            headNames = names
            headNamesGallery = Self.headGalleryKey(webView.url)
            if let k = headNamesGallery {
                if names.isEmpty { headNamesCache[k] = nil } else { headNamesCache[k] = names }
            }
        case "gotolist":   // 분할 화면 오른쪽 글 화면의 '글목록' 버튼
            if let u = webView.url, let g = Gallery.parse(u) {
                showListInMain?(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
            }
        case "automemo":   // 자동메모: 글 목록에서 메모 없는 로그인 계정을 아이디로 메모
            MemoStore.shared.addAuto(body["items"] as? [[String: Any]] ?? [])
        case "anon":   // 유동 닉네임/비밀번호를 입력하면 기억 (다음에 빈 칸이면 채움)
            let v = body["value"] as? String ?? ""
            // 직접 입력한 값은 지금 갤러리의 설정에 저장 (공통 설정은 설정 화면에서만 바뀜)
            if let g = currentGalleryID {
                if body["kind"] as? String == "pw" {
                    AnonStore.setGallery(g, nick: AnonStore.galleryNick(g), password: v)
                } else {
                    AnonStore.setGallery(g, nick: v, password: AnonStore.galleryPassword(g))
                }
            } else if body["kind"] as? String == "pw" { AnonStore.password = v } else { AnonStore.nick = v }
            // 페이지 스크립트에 넣어 둔 설정은 설치할 때 값이라, 다시 설치해야 다음 페이지(로그아웃 후 등)에서 새 값으로 채움
            installUserScript()
        case "adpause":   // 댓글 칸을 누름 → 등록할 때까지 광고 차단 끄기
            pauseAdBlock()
        case "nativewrite":   // Cloudflare 체크가 끝나 디시 화면에서 이어서 등록함 → 앱 화면으로 돌아옴
            if body["state"] as? String == "resumed" {
                if isUploader {
                    uploaderCheckResumed = true
                } else {
                    nativeWrite?.showingWeb = false
                    nativeWrite?.submitting = true
                }
            }
        case "websubmit":   // 글쓰기 등록을 누름 (앱 글쓰기·디시 원래 화면 모두)
            if let gid = currentWriteGalleryID {
                pendingWritten = (gid, body["title"] as? String ?? "", body["nick"] as? String ?? "", Date())
            }
        case "cmtwritten":   // 댓글 등록 성공 → 작성한 댓글 기록
            if let url = webView.url, let key = PostKey.from(url) {
                let account = CredentialStore.currentAccountID
                let who = WriterIdentity(account: account,
                                         nick: account == nil ? (body["nick"] as? String) : nil,
                                         ip: account == nil ? (body["ip"] as? String) : nil)
                let title = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Gallery.cleanTitle(self.title)
                WrittenStore.shared.add(WrittenItem(kind: .comment, key: key, title: title,
                                                    snippet: body["memo"] as? String ?? "", date: Date(), who: who))
            }
        case "cmtmissing":   // 댓글은 등록됐는데 목록에 안 보임 → 글을 다시 불러와 댓글 위치로 (나갔다 들어온 것과 같게)
            scrollToCommentsAfterLoad = true
            reload()
        case "cmtview":   // 댓글 영역이 화면에 닿음/벗어남 → 컨트롤바 '내리면 숨기기'에서 댓글에 새로 닿으면 한 번 다시 꺼내 줌
            let on = (body["on"] as? Bool) ?? false
            if commentsInView != on {
                commentsInView = on
                if on, barHiddenByDirection {
                    // 닿은 순간 한 번만 꺼냄 (그 뒤 아래로 더 내리면 다시 숨음). 같은 스크롤의 관성으로 바로 다시 숨어 깜빡이지 않게 잠깐 유지
                    setBarHidden(false, at: webView.scrollView.contentOffset.y)
                    barHoldUntil = Date().addingTimeInterval(1.0)
                    barStats.cmtShow += 1
                }
            }
        case "tdock":
            let h = CGFloat((body["h"] as? NSNumber)?.doubleValue ?? 0)
            if writeToolbarHeight != h { writeToolbarHeight = h }
        case "cmtdone":   // 댓글 등록 요청 끝 → 광고 차단 다시 켜기 (429면 자동으로 다시 누르는 중이라 그대로)
            let st = (body["status"] as? NSNumber)?.intValue ?? -1
            if st != 429 {
                resumeAdBlock(after: 1)
                // 0 = 연결이 끊기거나 제한 시간(20초)을 넘김 → 알리고, 입력창은 다시 쓸 수 있게 풀어 둠
                if st == 0, commentCompose?.sending == true {
                    showToast("연결이 느려 댓글을 등록하지 못했어요\n데이터 속도가 느리거나 연결이 불안정해요. 잠시 뒤 다시 등록을 눌러 주세요.")
                }
                commentCompose?.sending = false      // 성공이면 이미 닫혔고, 실패면 입력창을 다시 쓸 수 있게
            }
        case "cmtsubmit":   // 페이지가 만든 댓글 등록 요청 → 앱이 대신 보냄 (사용자 쿠키를 붙이므로 디시 본 화면에서 온 것만)
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == "m.dcinside.com" else { break }
            sendCommentInBackground(body)
        case "vote":   // 추천·비추천 요청 → 앱이 대신 보냄 (글을 옮겨도 끝까지)
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == "m.dcinside.com" else { break }
            sendVoteInBackground(body)
        case "cmtjobsync":   // 뒤로 가기로 되살아난 페이지가, 떠나 있던 사이 끝난 등록의 결과를 물어봄
            for id in body["ids"] as? [String] ?? [] {
                guard let r = finishedComments.removeValue(forKey: id) else { continue }
                Task { _ = await deliverCommentResult(id, r, late: true) }
            }
        case "cmtretry":   // 429 뒤 자동 재등록 상태 — 댓글이 달리거나 멈출 때까지 '댓글을 다는 중' 말풍선을 띄움
            switch body["state"] as? String {
            case "start": isRetryingComment = true
            case "check":      // Cloudflare 체크가 필요: 말풍선은 내리고 안내 (체크가 끝나면 페이지가 start를 다시 보냄)
                isRetryingComment = false
                noteCheckSignal()
                showToast("Cloudflare 체크박스를 눌러주세요 (누르면 이어서 등록해요)", seconds: 8)
                closeComposerForCheck(clearDraft: true)
            case "done":
                isRetryingComment = false
                showToast("댓글이 등록됐어요 (\((body["tries"] as? NSNumber)?.intValue ?? 0)번 다시 눌렀어요)")
            case "stop": isRetryingComment = false
            default: break
            }
        case "tscheck":   // 페이지가 Cloudflare 체크를 기다리기 시작/끝남 — 기다리기 시작하면 등록 중이던 입력창은 내려서 체크박스가 보이게 함
            let on = (body["on"] as? Bool) ?? false
            tsCheckOn = on
            if on {
                noteCheckSignal()
                // 사용자가 댓글을 입력 중(s.sending == false)일 때는 키보드·입력창을 멋대로 닫지 않음.
                // 실제로 등록 버튼을 눌러 전송 중(s.sending == true)일 때만 입력창을 내려 체크박스를 누를 수 있게 함.
                if let s = commentCompose, s.sending {
                    closeComposerForCheck(clearDraft: false)
                }
            }
        case "cmtcheckhint":   // 체크가 끝나기 전에 댓글 칸을 누름 → 입력창은 열지 않고 안내만
            showToast("Cloudflare 체크박스를 눌러주세요 (누르면 이어서 등록해요)", seconds: 8)
        case "cmtcompose":   // 댓글·대댓글 칸을 누름 → 앱 댓글 입력창
            if let s = commentCompose, s.sameTarget(body) { break }
            let ns = CommentComposeSession(info: body, gallery: currentGalleryID)
            ns.draftKey = CommentDraftStore.draftKey(url: webView.url, isReply: ns.isReply, replyNick: ns.replyNick)
            ns.pageKey = CommentDraftStore.pageKey(webView.url)
            if let old = commentCompose, !old.sending {
                // 쓰던 댓글(대댓글)에서 다른 댓글을 눌러 입력창이 바뀌면 쓰던 내용을 새 입력창으로 옮김
                if ns.text.isEmpty { ns.text = old.text }
                if ns.code.isEmpty { ns.code = old.code }
                CommentDraftStore.remove(old.draftKey)
            } else if ns.text.isEmpty, let c = commentCarry, c.page == ns.pageKey, Date().timeIntervalSince(c.at) < 600 {
                // 쓰다 닫고 다른 댓글을 눌러 연 새 입력창 → 쓰던 내용을 옮김
                ns.text = c.text
                if ns.code.isEmpty { ns.code = c.code }
                commentCarry = nil
            } else if ns.text.isEmpty, let d = CommentDraftStore.text(for: ns.draftKey) {
                // 입력창이 닫히기 전에 쓰던 글이 있으면 이어서
                ns.text = d
            }
            commentCarry = nil
            withAnimation(.easeOut(duration: 0.2)) { commentCompose = ns }
        case "banword":   // 글 등록이 디시 금지어로 막힘 (안내창을 닫은 뒤) → 앱 글쓰기에서 금지어 자리를 선택해 둠
            // 디시 웹 글쓰기 화면이면 디시 스크립트가 그 자리를 직접 잡으므로 여기서는 하지 않음
            if let s = nativeWrite, !s.showingWeb {
                if !s.showBannedWord(body["word"] as? String ?? "") { showToast("금지어가 있는 자리를 찾지 못했어요") }
            }
        case "banned":   // 디시가 등록을 막는 안내 창(차단된 IP·매니저 차단)을 띄움 → 웹 안내는 숨기고, 같은 문구를 앱이 띄우고 이전 화면으로
            let msg = body["msg"] as? String ?? ""
            commentCompose = nil
            if nativeWrite != nil {
                forceCloseNativeWrite(quiet: true)
            } else if webView.url.flatMap(AutoImageStore.writeGalleryID) != nil {
                swipeBack()
            }
            showBanAlert(message: msg)
        case "cmtcaptcha":   // 디시가 코드를 요구함 → 앱 입력창에 코드 칸을 띄우고 다시 등록하게
            if let s = commentCompose {
                s.hasCode = true
                s.codeImage = CommentComposeSession.codeImage(from: body["img"] as? String)
                if let ph = body["ph"] as? String, !ph.isEmpty { s.codePlaceholder = ph }
                s.code = ""
                s.sending = false
                showToast((body["wrong"] as? Bool ?? false) ? "코드가 달라요. 다시 입력해 주세요" : "코드를 입력한 뒤 다시 등록해 주세요")
            }
        case "cmtok":   // 댓글 등록 성공 → 입력창 닫기
            if let k = commentCompose?.draftKey { CommentDraftStore.remove(k) }
            commentCarry = nil
            if commentCompose != nil { withAnimation(.easeOut(duration: 0.2)) { commentCompose = nil } }
        case "voteCopy":   // 투표 '공유하기' → 팝업 없이 <iframe src="…"></iframe> 소스만 클립보드에
            if let text = body["text"] as? String, !text.isEmpty {
                UIPasteboard.general.string = text
                showToast("투표 소스를 복사했어요")
            }
        case "cmtlink":   // 댓글 안의 링크를 누름 → 대댓글 달기 / 링크로 이동 선택
            if var s = body["href"] as? String {
                // 디시가 <br>·다음 링크까지 한 주소로 묶어 둔 경우 첫 주소만 (스크립트가 옛 버전이어도 안전하게)
                if let r = s.range(of: "(%3C|<)br|%0[AD]|\\s|(?<=.)https?://", options: [.regularExpression, .caseInsensitive],
                                   range: s.index(s.startIndex, offsetBy: min(8, s.count))..<s.endIndex) {
                    s = String(s[..<r.lowerBound])
                }
                if let u = URL(string: s) {
                    let all = (body["links"] as? [String] ?? []).compactMap(URL.init(string:))
                    commentLinkChoices = all.count > 1 ? all : []
                    commentLink = u
                }
            }
        case "wantfocus":   // 댓글을 눌러 답글 칸이 열림 → 키보드 띄우기 (스크립트 focus 허용)
            FocusUnlock.allow(for: 1.5)
            Task {
                try? await Task.sleep(for: .milliseconds(60))
                await call("return window.__dcapp ? window.__dcapp.focusReply() : false;")
            }
        case "pw429":   // 글 수정·삭제 비밀번호 확인이 디시 요청 제한(429)에 걸림 → 페이지가 자동으로 다시 시도
            let n = (body["n"] as? NSNumber)?.intValue ?? 0
            showToast(n == 0 ? "디시가 요청을 잠시 막았어요. 자동으로 다시 시도해요" : "다시 시도하는 중… (\(n)회)")
        case "pw429end":
            showToast("계속 막혀서 멈췄어요. 잠시 뒤 다시 시도해 주세요")
        case "cmt429":   // 댓글 등록이 429로 막힘 → 자동 재등록이 처리함 (기기 클립보드는 건드리지 않음)
            break
        case "alarms":   // 디시 알림 응답(/alarm/notification) → 갤러리 창의 알림 탭에 쌓기
            if let list = body["items"] as? [[String: Any]] { addAlarmsSkippingBlocked(list) }
        case "pwskip":
            showToast("비밀번호 변경 안내를 건너뛰었어요")
        case "blockmiss":
            showToast("글 목록이나 댓글을 탭해주세요")
        case "picked":
            pickRequest = PickRequest(selector: body["selector"] as? String ?? "",
                                      count: (body["count"] as? NSNumber)?.intValue ?? 0,
                                      snippet: body["snippet"] as? String ?? "")
        case "deferimg":   // 본문 이미지 숨기기: '이미지 불러오기' 버튼 → 디시 사진 서버에서 받아 페이지에 넣어 줌
            let id = body["id"] as? String ?? ""
            let src = body["src"] as? String ?? ""
            let page = body["page"] as? String ?? ""
            let agent = body["ua"] as? String ?? ""
            Task { [weak self] in
                let url = await DeferredImages.fetchDataURL(src, page: page, userAgent: agent)
                guard let self else { return }
                // 값은 문자열 조립 대신 인자로 넘김 (사진 한 장이 수 MB라서 스크립트에 끼워 넣지 않음)
                let urlArg: Any = url.map { $0 as Any } ?? NSNull()
                let args: [String: Any] = ["id": id, "url": urlArg]
                _ = try? await self.webView.callAsyncJavaScript("return window.__dcapp ? window.__dcapp.deferredImage(id, url) : false;",
                                                                arguments: args, in: nil, contentWorld: .page)
            }
        case "credentials":
            if let id = body["id"] as? String, let pw = body["pw"] as? String, !id.isEmpty, !pw.isEmpty {
                pendingCredential = LoginCredential(id: id, password: pw)
            }
        default:
            break
        }
    }
}

// MARK: - 페이지를 열지 못함 / VPN 단축어

/// 페이지를 열지 못하거나 늦을 때의 안내 내용
struct PageLoadFailure: Equatable {
    enum Kind: Equatable {
        case failed           // 새 페이지를 열지 못함
        case blank            // 응답은 왔는데 내용이 없음
        case slow             // 응답이 늦음 (계속 불러오는 중)
        case status(Int)      // 차단·서버 오류 응답 (화면은 그대로 보임)
    }
    var kind: Kind
    /// 다시 열 주소
    var url: URL
    var message: String
    /// 안내 아래에 보던 화면이 남아 있음 (새 화면은 아직 안 그려짐)
    var hasPageBelow: Bool

    /// 화면 전체를 덮는 안내인지 (아니면 말풍선 모양)
    var coversPage: Bool { kind == .failed || kind == .blank }
    var canClose: Bool { kind == .failed ? hasPageBelow : true }
    var backReturnsBelow: Bool { hasPageBelow && (kind == .failed || kind == .slow) }

    var title: String {
        switch kind {
        case .failed: return "페이지를 불러오지 못했어요"
        case .blank: return "빈 페이지가 왔어요"
        case .slow: return "연결이 지연되고 있어요"
        case .status(let code): return [403, 407, 451, 511].contains(code) ? "접속이 막힌 것 같아요" : "서버 오류가 왔어요"
        }
    }

    /// 차단·서버 오류로 볼 응답이면 안내 문구 (없는 글 404, 요청 제한 429 등은 nil)
    static func message(forStatus code: Int) -> String? {
        switch code {
        case 403, 451: return "접속이 거절됐어요 (HTTP \(code)). VPN이 필요한 망이면 켜 보세요."
        case 407, 511: return "이 망에서 로그인(인증)을 요구해요 (HTTP \(code))."
        case 500...599: return "서버 응답 오류예요 (HTTP \(code)). 계속되면 VPN을 켜 보세요."
        default: return nil
        }
    }

    /// 연결 문제면 안내 문구, 그 밖(취소·열 수 없는 주소 형식 등)이면 nil
    static func message(for error: NSError) -> String? {
        guard error.domain == NSURLErrorDomain || error.domain == (kCFErrorDomainCFNetwork as String) else { return nil }
        switch error.code {
        case NSURLErrorCancelled, NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            return nil
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return "인터넷에 연결되어 있지 않아요."
        case NSURLErrorTimedOut:
            return "응답이 없어 시간이 초과됐어요."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "서버 주소를 찾지 못했어요."
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return "서버에 연결하지 못했거나 연결이 끊겼어요."
        case NSURLErrorServerCertificateNotYetValid ... NSURLErrorSecureConnectionFailed,
             NSURLErrorClientCertificateRequired ... NSURLErrorClientCertificateRejected:
            return "보안 연결에 실패했어요."
        default:
            return "연결에 문제가 생겼어요. (오류 \(error.code))"      // 시스템 문구는 영어로 나올 수 있음
        }
    }
}

// MARK: - 페이지 이동 처리

extension WebViewModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        noteLinkBetweenPosts(navigationAction)
        // 미니·인물 갤러리에서 등록한 뒤 /board/ 로 옮겨 가면 다른 갤러리가 열림 → 미니·인물 주소로
        if navigationAction.targetFrame?.isMainFrame ?? true, let from = webView.url, let to = navigationAction.request.url {
            let fixed = Self.fixSection(to, from: from)
            if fixed != to {
                webView.load(URLRequest(url: fixed))
                return .cancel
            }
        }
        // 뒤로·앞으로 간 페이지는 예전에 연 화면이라 메모 설정이 옛날 것일 수 있음 → 열린 뒤 설정을 다시 넣음
        if navigationAction.navigationType == .backForward {
            // 캐시에서 되살아난 페이지는 didFinish가 안 올 수 있어서, 잠깐 뒤에 설정을 넣음
            let js = "window.__dcapp && window.__dcapp.setConfig(\(scriptConfigJSON)); true"
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                _ = try? await webView.evaluateJavaScript(js)
            }
        }
        if navigationAction.targetFrame?.isMainFrame ?? true {
            pendingNavURL = navigationAction.request.url
            pendingNavIsPost = navigationAction.request.httpMethod?.uppercased() == "POST"
        }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            return .allow
        }
        // 다른 글·목록으로 가면 앱 댓글 입력창은 닫음 (같은 페이지를 다시 불러오는 건 그대로 둠 — 쓰던 글이 남아 있고 새 댓글칸에 이어서 등록)
        // (대댓글 입력창도 등록할 때 그 댓글의 답글 칸을 다시 열어 연결함)
        if let c = commentCompose, navigationAction.targetFrame?.isMainFrame ?? true,
           CommentDraftStore.pageKey(url) != c.pageKey {
            if !c.sending {
                CommentDraftStore.save(c)
                commentCompose = nil
            } else if BackgroundComment.enabled, scheme == "https" || scheme == "http", Self.isDCURL(url) {
                leaveSendingComposer(c)      // 등록 중에 다른 글로 감
            }
        }
        if !["http", "https", "about", "data", "blob", "javascript"].contains(scheme) {
            _ = await UIApplication.shared.open(url)
            return .cancel
        }
        // 디시 밖 링크(본 화면 이동만 — 광고·유튜브 같은 칸 안 이동은 그대로) → 물어보고 기본 브라우저로
        if ["http", "https"].contains(scheme), navigationAction.targetFrame?.isMainFrame ?? true, !Self.isDCURL(url) {
            noteBlockedRedirect(to: url)
            askOpenExternal(url)
            return .cancel
        }
        // 분할 화면: 글 목록에서 글을 누르면 이 화면은 그대로 두고 오른쪽 화면에서 열기
        if navigationAction.targetFrame?.isMainFrame ?? true, let interceptor = postInterceptor,
           navigationAction.navigationType != .reload, navigationAction.navigationType != .backForward,
           PostKey.from(url) != nil, webView.url.flatMap({ PostKey.from($0) }) == nil, interceptor(url) {
            return .cancel
        }
        // 글쓰기 주소로 이동을 시작하면 앱 글쓰기 화면부터 띄움 (양식은 로딩이 끝난 뒤 읽음)
        if navigationAction.targetFrame?.isMainFrame ?? true, Self.nativeWriteEnabled, !isUploader, nativeSkipURL != url,
           let gid = AutoImageStore.writeGalleryID(from: url),
           nativeWrite?.galleryID != gid, nativeWrite?.submitting != true {
            beginNativeWrite(gid)
        }
        return .allow
    }

    /// 디시 주소인지 (m.dcinside.com, msign.dcinside.com, dcimg*.dcinside.co.kr 등)
    /// 디시 모바일 홈 주소인지 (https://m.dcinside.com/ 또는 /index.php)
    nonisolated static func isDCHomeURL(_ url: URL?) -> Bool {
        guard let u = url, u.scheme == "https", u.host?.lowercased() == "m.dcinside.com" else { return false }
        return u.path.isEmpty || u.path == "/" || u.path == "/index.php"
    }

    /// 디시의 웹 페이지 주소 (http·https)
    nonisolated static func isDCWebPage(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil && isDCURL(url)
    }

    /// 홈·글 목록·글 주소 (정상이라면 디시 밖으로 돌려지지 않는 화면)
    nonisolated static func isDCContentPage(_ url: URL) -> Bool {
        isDCHomeURL(url) || (isDCWebPage(url) && ["/board/", "/mini/", "/person/"].contains { url.path.hasPrefix($0) })
    }

    nonisolated static func isDCURL(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return true }
        return ["dcinside.com", "dcinside.co.kr", "dcinside.kr"].contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// "외부 링크를 열까요?" → 열기면 기본 웹브라우저(사파리 등)로
    private func askOpenExternal(_ url: URL) {
        guard let vc = presenter() else { return }
        if vc is UIAlertController { return }      // 이미 묻는 중 (연달아 오는 이동)
        var shown = url.absoluteString
        if shown.count > 120 { shown = String(shown.prefix(120)) + "…" }
        let alert = UIAlertController(title: "외부 링크 열기", message: "\(url.host ?? "")\n\n\(shown)\n\n기본 웹브라우저에서 열까요?", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "취소", style: .cancel))
        alert.addAction(UIAlertAction(title: "링크 복사", style: .default) { _ in UIPasteboard.general.url = url })
        alert.addAction(UIAlertAction(title: "열기", style: .default) { _ in UIApplication.shared.open(url) })
        alert.preferredAction = alert.actions.last
        vc.present(alert, animated: true)
    }

    /// 다른 페이지로 가거나 새로고침 시작 → 꺼 둔 광고 차단 다시 켜기 (새 페이지는 차단된 채로 불러옴)
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // 원격 필터(백그라운드 갱신)가 새로 적용됐으면 이 웹뷰에도 새 차단 규칙을 붙임
        if AdFilterStore.shared.version != appliedFilterVersion {
            appliedFilterVersion = AdFilterStore.shared.version
            AdBlock.apply(to: webView.configuration.userContentController)
        }
        commentTextPrompt = nil      // 다른 페이지로 가면 '텍스트 선택' 버튼은 사라짐
        if loadFailure != nil { loadFailure = nil }
        pendingStatusProblem = nil
        blankCheckTask?.cancel()
        openingNavigation = navigation
        openingURL = webView.url
        watchSlowLoad()
        // 말머리: 같은 갤러리로 이동하거나 새로고침하는 동안에는 기존 말머리를 그대로 둠 → 깔때기 버튼이 깜빡이지 않게
        // 다른 갤러리나 갤러리 밖 페이지로 갈 때만 비움 (새 페이지의 말머리는 그 페이지가 다시 알려 줌)
        let headTarget = Self.headGalleryKey(pendingNavURL ?? webView.url)
        if let k = headTarget, k == headNamesGallery {
            // 같은 갤러리: 그대로 둠
        } else if let k = headTarget, let cached = headNamesCache[k] {
            // 기억해 둔 갤러리: 그 말머리를 바로 씀 (페이지가 다시 알려 주면 갱신)
            headNames = cached
            headNamesGallery = k
        } else {
            headNames = []
            headNamesGallery = nil
        }
        tsCheckOn = false            // 새 페이지는 체크 상태도 새로 시작
        isRetryingComment = false    // 새 페이지로 가면 댓글 재시도 말풍선도 내림 (남아 있으면 영구히 떠 있게 됨)
        barHiddenByDirection = false     // 새 페이지에서는 컨트롤바를 다시 보임
        barRefY = webView.scrollView.contentOffset.y
        barStats.navResets += 1
        commentsInView = false
        if AdBlock.paused {
            adResumeTask?.cancel()
            AdBlock.setPaused(false, controller: webView.configuration.userContentController)
        }
    }

    /// 새 페이지가 글 목록이면 깔때기 자리를 그대로 두어 링이 끊기지 않게 함 (새 페이지가 곧 자리를 다시 알려 줌).
    /// 글·홈 등으로 바뀌면 치움 (그 화면의 불러오는 표시는 제목 옆 스피너)
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if !isGalleryListPage { funnelSpot = nil }
        if homeDataLoading { homeDataLoading = false }      // 새 페이지가 홈이면 다시 알려 줌
        if navigation === openingNavigation { openingURL = nil }      // 응답이 옴
        if loadFailure != nil { loadFailure = nil }
        // 페이지가 열렸음 (오류 응답이면 화면을 확인한 뒤에 안내)
    }

    /// 차단·서버 오류 응답인지 확인 (화면은 그대로 보여 주고 안내만 띄움)
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame { noteStatus(navigationResponse.response) }
        return navigationResponse.canShowMIMEType ? .allow : .cancel      // 이 함수를 두지 않았을 때의 WebKit 기본 동작과 같게
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endRefreshing()
        slowLoadTask?.cancel()
        if loadFailure?.kind == .slow { loadFailure = nil }
        checkStatusProblem()
        warnIfBlankPage()
        syncTopInset()                     // 새 페이지에도 상단바 높이를 넘겨 고정 창이 바 밑으로 잘리지 않게
        if barInsetL > 0 || barInsetR > 0 { applyBarInset() }     // 새 페이지에도 컨트롤바 비움 폭 다시 넣음
        if commentBusyText != nil { syncCommentBusy() }          // 새 페이지에도 등록 중 표시 다시 넣음
        retryIfTooManyRequests()
        if findOpen { findOpen = false; findQuery = "" }      // 다른 글·새로고침이면 찾기를 닫음 (하이라이트는 페이지와 함께 사라짐)
        webView.removeInputAccessoryBar()   // 웹 프로세스가 다시 시작된 경우 대비
        // 로그인 과정에서 다크모드가 풀렸으면(디시가 쿠키를 덮어씀) 다시 맞춤
        if DarkMode.needsRepair { Task { _ = try? await webView.evaluateJavaScript(DarkMode.pageScript); DarkMode.restoreCookie() } }
        if let u = webView.url, PostKey.from(u) != nil { postLanded?(u) }
        // 분할 화면에서 글을 수정하고 등록하면 디시가 목록으로 보내기도 함 → 수정한 글로
        if let ret = pendingModifyReturn, let u = webView.url, AutoImageStore.writeGalleryID(from: u) == nil {
            pendingModifyReturn = nil
            if Date().timeIntervalSince(ret.at) < 120, PostKey.from(u) == nil { load(ret.url) }
        }

        // 읽은 글 기록 + 방금 쓴 글이면 작성한 글 기록 + 목록이면 읽은 글 보라색
        recordHistory()

        // 알림이 온 글을 열면 → 알림 탭에서도 그 글 알림은 읽음으로
        if let url = webView.url, let info = SavedPostStore.postInfo(url), let no = Int(info.no) {
            AlarmStore.shared.markRead(galleryID: info.galleryID, postNo: no)
        }

        // 방문한 갤러리 기록 (하단 바 "갤러리" → 방문한 갤러리)
        if let url = webView.url, let g = Gallery.parse(url) {
            VisitedStore.shared.record(galleryID: g.id, kind: g.kind,
                                       name: Gallery.guessName(title: webView.title ?? "", url: url, id: g.id))
        }
        let host = webView.url?.host

        if lastHost == DC.loginHost, host != DC.loginHost {
            // 로그인 완료
            NotificationCenter.default.post(name: DC.sessionChanged, object: self)
            offerToSaveCredential()
            // 쓰던 글이 있는데 디시가 원래 글쓰기 화면으로 돌려보내지 않았으면(메인 등으로 감) 글쓰기 화면을 다시 열어 쓰던 내용을 채움
            if let k = keptWrite, Date().timeIntervalSince(k.at) < 1800, let w = k.draft.writeURL,
               webView.url.flatMap(AutoImageStore.writeGalleryID) == nil {
                load(w)
            }
        }
        if host != DC.loginHost { manualLogin = false; hideLoginCover() }      // 로그인 화면을 벗어나면 원래대로 (가림막도 풀기)
        if host == DC.loginHost {
            autofillLogin()
        }
        // 웹페이지의 로그아웃 링크로 로그아웃한 경우 → 앱이 기억하는 '지금 계정'도 비움
        if host == "m.dcinside.com", CredentialStore.currentAccountID != nil {
            Task {
                let state = await call("return window.__dcapp ? window.__dcapp.loginState() : 'unknown';") as? String
                if state == "out", CredentialStore.currentAccountID != nil {
                    CredentialStore.currentAccountID = nil
                }
            }
        }
        if isPickMode { setPickMode(true) }   // 새 페이지에도 선택 모드 유지
        if isBlockPickMode { setBlockPickMode(true) }
        if isMemoPickMode { Task { await call("if (window.__dcapp) window.__dcapp.setBlockPickMode(true); return true;") } }


        if scrollToCommentsAfterLoad {
            scrollToCommentsAfterLoad = false
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                await call("return window.__dcapp ? window.__dcapp.scrollToComments() : false;")
                showToast("댓글을 새로고침했어요")
            }
        }

        // 글쓰기 화면이면 자짤 자동 첨부
        let writeGID = webView.url.flatMap(AutoImageStore.writeGalleryID)
        if writeGID != nil { lastWriteURL = webView.url }
        // 앱 글쓰기 화면: 글쓰기 페이지면 덮고, 다른 페이지로 가면(등록 완료 등) 닫음
        var nativeHandled = false
        if let gid = writeGID, Self.nativeWriteEnabled, !isUploader, nativeSkipURL != webView.url {
            // 네트워크가 바뀐 뒤 처음 여는 글쓰기: 옛 연결·캐시로 받은 양식이 아니라 서버에서 새로 받음 (앱 글쓰기 화면은 이미 떠 있어 이어서 양식을 읽음)
            if Self.networkChangedSinceWrite {
                Self.networkChangedSinceWrite = false
                webView.reloadFromOrigin()
                return
            }
            if let s = retrySession, nativeWrite === s {
                retrySession = nil
                continueRetry(s)           // 재시도: 같은 화면·내용을 유지한 채 다시 등록
            } else if let rec = nativeRecovery, nativeWrite === rec.session, rec.session.galleryID == gid, rec.session.infoRequested {
                // 웹 프로세스가 종료돼 다시 연 글쓰기 페이지 → 앱 글쓰기 화면·내용은 그대로 두고 양식만 다시 읽음
                // 처음 양식을 읽는 도중에 끊겼던 화면(startDone 아님)만 처음 시작 과정(자짤·글 수정 불러오기 포함)을 마저 함
                // (화면이 먼저 뜨고 페이지가 아직 안 열린 채 끊긴 경우는 아래 기존 시작 경로가 맡음)
                if rec.session.startDone { rereadNativeWrite(rec.session) }
                else { finishNativeWriteStart(rec.session, gid, restored: rec.session.restoredFromDraft) }
            } else if let s = nativeWrite, s.galleryID == gid, s.submitting, s.hasText || s.hasUserImages {
                // 등록 중이던 화면(쓴 내용 있음)이 있는데 같은 글쓰기 페이지가 새로 열림 → 빈 화면으로 덮어쓰지 않고 같은 화면·내용에서 양식만 다시 읽음
                // 등록이 됐는지 알 수 없으니 자동으로 다시 등록하지는 않음 (끊긴 등록 호출의 결과는 버림)
                s.submitToken = UUID()
                s.submitting = false
                s.loaded = false
                showToast("등록 중에 페이지가 다시 열렸어요. 글이 올라갔는지 확인한 뒤 필요하면 다시 등록해 주세요")
                armNativeLoadTimeout(for: s, keepWritten: true)
                rereadNativeWrite(s)
            } else if nativeWrite?.galleryID != gid || nativeWrite?.submitting == true {
                startNativeWrite(gid)
            } else if let s = nativeWrite, !s.infoRequested {
                finishNativeWriteStart(s, gid, restored: s.restoredFromDraft)   // 이동을 시작할 때 먼저 띄운 화면 → 로딩이 끝났으니 양식 읽기
            } else if nativeWriteNeedsReread, let s = nativeWrite {
                Task { _ = await readWriteInfo(s) }
            }
            nativeWriteNeedsReread = false
            nativeRecovery = nil
            focusTitleOnWrite = false
            nativeHandled = true      // 자짤·이어쓰기·자동 저장은 앱 화면에서 처리
        }
        if writeGID == nil { nativeSkipURL = nil }
        if writeGID == nil, let s = nativeWrite {
            if let rec = nativeRecovery, rec.session === s {
                // 웹 프로세스 종료 뒤 글쓰기 페이지를 다시 열었는데 다른 곳(로그인 만료 등)으로 보내짐 → 조용히 닫지 않고, 쓰던 글을 임시저장해 두고
                // 로그인 뒤 글쓰기 페이지로 돌아오면(또는 로그인 완료 뒤 이 글쓰기 주소를 다시 열면) 다시 채워지게 함
                nativeRecovery = nil
                if s.hasText || s.hasUserImages {
                    keepNativeWrite(s, writeURL: rec.url)
                    loginRestoreDeadline = Date().addingTimeInterval(1800)
                    showToast("글쓰기 페이지로 돌아가지 못했어요. 쓰던 글은 로그인 뒤 다시 채워지고, 임시저장에도 있어요")
                } else {
                    showToast("글쓰기 페이지로 돌아가지 못했어요")
                }
            } else if s.submitting {
                DraftStore.shared.removeAuto(galleryID: s.galleryID)   // 등록됨 → 자동 저장본 지움
                if s.quick, let list = s.quickListURL {
                    // 퀵 글쓰기: 등록 뒤 글 화면 대신 목록으로 돌아가 새로고침 (지금 넘어가는 글 화면 요청을 목록이 덮음)
                    showToast("퀵 글쓰기 등록했어요")
                    Task { @MainActor in self.load(list) }
                } else if s.modifyPostURL == nil, openWrittenPost != nil { openWrittenPostFromList(title: s.title) }   // 분할 화면: 방금 쓴 글을 오른쪽에
            }
            if s.closing {
                // ← 로 나가는 중: 목록이 실제로 그려진 뒤에 가림막을 내림 (그리기 전 /write 화면이 한 프레임 비치는 것 방지)
                scheduleCloseNativeWrite(s)
            } else {
                nativeWrite = nil
            }
        }
        if let gid = writeGID, !nativeHandled, !isUploader {
            let eff = AutoImageStore.shared.effective(for: gid, account: AutoImageScope.currentAccount())   // 계정·갤러리별 설정 반영
            if eff.enabled && eff.mode == .auto { attachAutoImage(force: false) }
        }

        // 글쓰기 화면: 15초마다 자동 임시저장 + 이어쓰기 요청이 있으면 내용 채우기
        if writeGID != nil, !nativeHandled, !isUploader {
            Task { await call("if (window.__dcapp) window.__dcapp.startAutosave(); return true;") }
            if let d = pendingDraft {
                pendingDraft = nil
                keptWrite = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    restoreDraft(d)
                }
            } else if let k = keptWrite {
                keptWrite = nil
                // 로그인·로그아웃 뒤 같은 갤러리 글쓰기로 돌아왔으면 (10분 안) 쓰던 내용 다시 채우기
                if k.draft.galleryID == writeGID, Date().timeIntervalSince(k.at) < 1800 {
                    Task {
                        try? await Task.sleep(for: .milliseconds(700))
                        restoreDraft(k.draft, message: "쓰던 내용을 다시 채웠어요")
                    }
                }
            }
            if focusTitleOnWrite {
                focusTitleOnWrite = false
                let page = webView.url
                Task {
                    try? await Task.sleep(for: .milliseconds(400))   // 자짤 첨부 등이 먼저 끝나도록
                    // 키보드가 실제로 올라올 때까지 몇 번 다시 시도 (페이지 스크립트가 포커스를 뺏거나, 칸이 늦게 생기는 경우)
                    for attempt in 0..<8 {
                        guard webView.url == page, !keyboardUp else { break }
                        // 갤러리 창·하단 바처럼 앱 버튼으로만 이동해 와서 웹뷰를 한 번도 안 눌렀으면
                        // 웹뷰가 입력 대상(first responder)이 아니라서 키보드가 안 뜸 → 먼저 웹뷰를 입력 대상으로
                        if attempt == 0 { webView.becomeFirstResponder() }
                        FocusUnlock.allow(for: 1.5)
                        await call("return window.__dcapp ? window.__dcapp.focusTitle() : 'none';")
                        try? await Task.sleep(for: .milliseconds(600))
                    }
                }
            }
        } else {
            focusTitleOnWrite = false
        }
        lastHost = host
    }

    private func retryNativeRecoveryIfNeeded(_ error: Error) -> Bool {
        guard (error as NSError).code != NSURLErrorCancelled,
              let rec = nativeRecovery, nativeWrite === rec.session,
              nativeRecoveryRetries < 2 else { return false }
        nativeRecoveryRetries += 1
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.nativeWrite === rec.session, self.nativeRecovery?.session === rec.session else { return }
            self.webView.load(Self.writeRequest(for: rec.url, galleryID: rec.session.galleryID))
        }
        return true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        if retryNativeRecoveryIfNeeded(error) { return }
        dropUnreadNativeWrite(error)
        endSlowWatch(navigation)
        checkStatusProblem()
        warnIfBlankPage(after: error as NSError)      // 내용을 받기 전에 끊겨 빈 화면이 된 경우
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        if retryNativeRecoveryIfNeeded(error) { return }
        dropUnreadNativeWrite(error)
        endSlowWatch(navigation)
        noteLoadFailure(error as NSError)
    }

    /// 지금 이동이 실패·취소로 끝남 → 지연 감시와 지연 안내를 거둠
    private func endSlowWatch(_ navigation: WKNavigation!) {
        guard navigation === openingNavigation else { return }
        slowLoadTask?.cancel()
        openingURL = nil
        if loadFailure?.kind == .slow { loadFailure = nil }
    }

    /// 응답이 늦으면(막힌 망에서는 60초 동안 아무 일도 없음) 기다리는 중에도 'VPN 켜기'를 쓸 수 있게 안내.
    /// 불러오기는 멈추지 않음 — 늦게라도 열리면 안내는 사라짐
    private func watchSlowLoad() {
        slowLoadTask?.cancel()
        guard !pendingNavIsPost, let url = openingURL, Self.isDCWebPage(url) else { return }
        slowLoadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.slowLoadSeconds))
            guard !Task.isCancelled, let self, self.webView.isLoading, self.loadFailure == nil else { return }
            let answered = self.openingURL == nil
            if answered {      // 응답은 왔는데 화면이 빈 채로 멈춘 경우만
                guard await self.isPageBlank(), !Task.isCancelled, self.webView.isLoading, self.loadFailure == nil else { return }
            }
            let now = self.webView.url.flatMap { Self.isDCWebPage($0) ? $0 : nil }
            self.showLoadProblem(PageLoadFailure(kind: .slow, url: now ?? url,
                                                 message: "\(Self.slowLoadSeconds)초가 지나도록 응답이 없어요. VPN이 필요한 망이면 켜 보세요.",
                                                 hasPageBelow: !answered && self.webView.backForwardList.currentItem != nil))
        }
    }

    private func noteStatus(_ response: URLResponse) {
        pendingStatusProblem = nil
        guard !pendingNavIsPost, let http = response as? HTTPURLResponse, let url = http.url, Self.isDCWebPage(url),
              let message = PageLoadFailure.message(forStatus: http.statusCode) else { return }
        pendingStatusProblem = PageLoadFailure(kind: .status(http.statusCode), url: url, message: message, hasPageBelow: false)
    }

    /// 디시는 삭제·숨김 글도 403으로 보냄 → 디시가 직접 보낸 안내 화면이면 막힌 것이 아니므로 그대로 두고, 그 밖의 오류 응답만 알림
    private func checkStatusProblem() {
        guard let problem = pendingStatusProblem else { return }
        pendingStatusProblem = nil
        let page = webView.url
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fromDC = (try? await self.webView.evaluateJavaScript(Self.dcAssetsJS)) as? Bool ?? false
            guard self.webView.url == page, !self.webView.isLoading, self.loadFailure == nil else { return }
            if !fromDC { self.showLoadProblem(problem) }
        }
    }

    /// 화면이 디시의 정적 파일(nstatic)을 쓰는지 — 통신망의 차단 안내에는 없음
    private static let dcAssetsJS = #"!!document.querySelector('link[href*="//nstatic.dcinside."],script[src*="//nstatic.dcinside."],img[src*="//nstatic.dcinside."]')"#

    /// 디시 글·목록을 열었는데 응답이 오기 전에 다른 사이트로 돌려짐 → 와이파이 로그인·차단 안내 페이지일 가능성
    private func noteBlockedRedirect(to url: URL) {
        guard !pendingNavIsPost, let from = openingURL, Self.isDCContentPage(from) else { return }
        slowLoadTask?.cancel()
        showLoadProblem(PageLoadFailure(kind: .failed, url: from,
                                        message: "이 망에서 다른 사이트(\(url.host ?? ""))로 돌렸어요. VPN이 필요한 망이면 켜 보세요.",
                                        hasPageBelow: webView.backForwardList.currentItem != nil))
    }

    /// 응답은 왔는데 내용이 하나도 없는 화면(막는 망이 빈 응답을 보내는 경우) → 안내.
    /// 스크립트로 곧바로 넘어가는 중간 페이지는 잠깐 기다려서 제외
    private func warnIfBlankPage(after error: NSError? = nil) {
        blankCheckTask?.cancel()
        guard !pendingNavIsPost, error?.code != NSURLErrorCancelled, let url = webView.url, Self.isDCWebPage(url) else { return }
        blankCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self, self.loadFailure == nil, !self.webView.isLoading, self.webView.url == url,
                  await self.isPageBlank(),
                  !Task.isCancelled, self.loadFailure == nil, !self.webView.isLoading, self.webView.url == url else { return }
            let reason = error.flatMap { PageLoadFailure.message(for: $0) } ?? "내용이 없는 페이지가 왔어요."
            self.showLoadProblem(PageLoadFailure(kind: .blank, url: url, message: reason + " VPN이 필요한 망이면 켜 보세요.", hasPageBelow: false))
        }
    }

    private func isPageBlank() async -> Bool {
        (try? await webView.evaluateJavaScript(Self.blankPageJS)) as? Bool ?? false
    }

    /// 앱이 넣은 요소(dcapp-…)와 스크립트를 빼고 글자·그림·입력칸·링크가 하나도 없으면 true
    private static let blankPageJS = #"""
    (function () {
      var b = document.body; if (!b) return true;
      var skip = /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|LINK|META)$/;
      var media = 'img,video,audio,iframe,canvas,svg,form,input,button,select,textarea,object,embed,a[href]';
      for (var n = b.firstChild; n; n = n.nextSibling) {
        if (n.nodeType === 3) { if (n.nodeValue.trim()) return false; continue; }
        if (n.nodeType !== 1 || skip.test(n.tagName.toUpperCase())) continue;
        if (/^dcapp/.test(n.id || '') || /(^|\s)dcapp/.test(n.getAttribute('class') || '')) continue;
        if (n.matches(media) || n.querySelector(media) || (n.textContent || '').trim()) return false;
      }
      return true;
    })()
    """#

    /// 새 페이지를 아예 못 열었으면(연결 실패·시간 초과 등) 안내를 띄움.
    /// 취소(다른 곳으로 이동)·앱 밖 주소는 실패로 치지 않고, 보내기(POST)는 다시 열면 안 되므로 그대로 둠
    private func noteLoadFailure(_ error: NSError) {
        guard !pendingNavIsPost,
              let message = PageLoadFailure.message(for: error),
              let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? pendingNavURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), Self.isDCURL(url) else { return }
        showLoadProblem(PageLoadFailure(kind: .failed, url: url, message: message, hasPageBelow: webView.backForwardList.currentItem != nil))
    }

    private func showLoadProblem(_ problem: PageLoadFailure) {
        loadFailure = problem
    }

    /// 뒤로: 안내 아래에 보던 화면이 남아 있으면 그 화면에 머묾 (늦는 불러오기는 멈춤)
    private func backToPageBelow() -> Bool {
        guard let f = loadFailure, f.backReturnsBelow else { return false }
        if f.kind == .slow { webView.stopLoading() }
        dismissLoadFailure()
        return true
    }

    /// 안내의 '다시 시도'
    func retryFailedLoad() {
        reopenFailedPage()
    }

    /// 안내의 '닫기': 아래 화면을 그대로 봄 (늦는 안내를 닫으면 계속 기다림)
    func dismissLoadFailure() {
        loadFailure = nil
    }

    /// 안내의 'VPN 켜기': 내장 AppTunnel을 켜고 페이지를 다시 열거나, 프로필이 없으면 AppTunnel 설정을 엶
    func enableAppTunnelAndRetry() {
        let mgr = AppTunnelManager.shared
        mgr.refreshState()
        guard mgr.hasProfile else {
            ATNPresentSettingsFromVC(nil)
            showToast("AppTunnel에서 VPN 프로필을 먼저 설정해 주세요")
            return
        }
        if !mgr.isRunning {
            mgr.toggleTunnel(true)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                self?.reopenFailedPage()
            }
        } else {
            reopenFailedPage()
        }
    }

    private func reopenFailedPage() {
        guard let f = loadFailure else { return }
        loadFailure = nil
        if f.kind == .slow { webView.stopLoading() }
        // 그 주소가 이미 화면에 있으면 새로고침 (#위치가 붙은 주소를 다시 load하면 새로 받지 않음)
        if Self.samePage(webView.backForwardList.currentItem?.url, f.url) { webView.reload() } else { load(f.url) }
    }

    private static func samePage(_ a: URL?, _ b: URL) -> Bool {
        a?.absoluteString.split(separator: "#").first == b.absoluteString.split(separator: "#").first
    }

    /// 먼저 띄운 앱 글쓰기 화면인데 페이지가 안 열렸으면(연결 실패 등) 닫아서 디시 화면의 오류를 보이게 (다른 이동으로 바뀐 '취소'는 무시)
    private func dropUnreadNativeWrite(_ error: Error) {
        guard let s = nativeWrite, !s.infoRequested, (error as NSError).code != NSURLErrorCancelled else { return }
        nativeWrite = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 앱 글쓰기 중 웹 프로세스가 (백그라운드에서) 종료됐으면: 화면·내용은 그대로 두고 쓰던 글을 임시저장, 글쓰기 페이지만 다시 열어 양식을 다시 읽음
        if let s = nativeWrite,
           let u = [webView.url, lastWriteURL].compactMap({ $0 }).first(where: { AutoImageStore.writeGalleryID(from: $0) == s.galleryID }) {
            if s.submitting {
                // 등록 도중에 끊겼다면 글이 올라갔는지 알 수 없음 → 자동으로 다시 등록하지 않고(글이 두 번 올라갈 수 있음) '등록 중'만 풀어 직접 확인하게 함
                // 토큰을 바꿔 끊긴 등록 호출이 오류로 돌아와도 결과를 버림. (페이지만 reload하면 didFinish가 이 화면을 빈 화면으로 덮어쓰던 경로이기도 했음)
                s.submitToken = UUID()
                s.submitting = false
                showToast("등록 중에 화면이 다시 시작됐어요. 글이 올라갔는지 확인한 뒤 필요하면 다시 등록해 주세요")
            }
            autosaveNativeWrite(s, writeURL: u)
            s.loaded = false              // 양식을 다시 읽기 전에는 등록하지 못하게
            nativeRecovery = (s, u)
            nativeRecoveryRetries = 0
            nativeWriteNeedsReread = false      // 다시 읽기는 nativeRecovery가 맡음 (didFinish에서 양식이 준비되길 기다린 뒤 읽음)
            nativeSkipURL = nil
            retrySession = nil                  // 끊긴 재시도는 이어가지 않음 (화면·내용은 위에서 그대로 유지)
            if UIApplication.shared.applicationState != .active {
                // 백그라운드 상태에서는 네트워크가 불안정할 수 있어 바로 로드하지 않고 포그라운드 복귀 시 지연 복구
                nativeLoadTimeout?.cancel()
                pendingWriteRecovery = (s, u)
            } else {
                armNativeLoadTimeout(for: s, keepWritten: true)     // 이전 타이머는 취소하고 지금부터 새로 맞춤
                webView.load(Self.writeRequest(for: u, galleryID: s.galleryID))
            }
            return
        }
        webView.reload()
    }
}

// MARK: - 새 창 / alert / confirm

/// 디시 alert 응답을 한 번만 하게 하는 상자 (액션과 안전장치가 겹쳐도 두 번 응답하지 않음)
final class PanelOnce {
    private var done = false
    func run(_ f: () -> Void) { if !done { done = true; f() } }
}

extension WebViewModel: WKUIDelegate {
    /// 디시 로그인 후 뜨는 '비밀번호 변경 권장' 창인지 ("다음에 변경할까요?"처럼 확인=건너뛰기인 문구는 제외)
    nonisolated static func isPasswordChangeNag(_ message: String) -> Bool {
        guard message.contains("비밀번호"), message.contains("변경") else { return false }
        if message.contains("다음에") || message.contains("나중에") { return false }
        return message.contains("권장") || message.contains("지났") || message.contains("변경하시겠") ||
            message.contains("변경해 주세요") || message.contains("변경해주세요") || message.contains("오래")
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            // 새 창으로 여는 디시 밖 링크도 물어보고 기본 브라우저로
            if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !Self.isDCURL(url) {
                askOpenExternal(url)
            } else {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        if Self.isPasswordChangeNag(message) {           // 안내만 하는 알림창은 그냥 닫기
            showToast("비밀번호 변경 안내를 건너뛰었어요")
            return
        }
        if isUploader {
            if uploaderAlertMessage == nil { uploaderAlertMessage = message }
            return
        }
        // 로그인 화면에서 안내창이 뜨면(아이디·비밀번호 틀림 등) 가림막을 풀어 디시 화면과 안내를 보이게
        if webView.url?.host == DC.loginHost { hideLoginCover() }
        nativeWrite?.submitting = false      // 디시가 안내창을 띄우면(입력 누락 등) 앱 글쓰기 '등록 중' 풀기
        commentCompose?.sending = false
        // 글·댓글을 쓰는 중에 차단 안내가 오면 → 디시 문구를 그대로 보여 주고, 쓰던 화면은 닫고 이전 화면으로 (막지는 않음)
        // 앱 글쓰기가 양식을 불러오는 중(아직 입력 전)에 디시가 안내창을 띄우면 문구에 상관없이 글쓰기를 막는 안내(차단 등)로 봄
        let opening = nativeWrite.map { !$0.loaded && !$0.submitting && !$0.startDone && !$0.hasText && !$0.hasUserImages } ?? false
        let closeAfter = (nativeWrite != nil || commentCompose != nil) && (Self.looksLikeBan(message) || opening)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let once = PanelOnce()
            let shown = Self.slowNetworkNote(for: message).map { message + "\n\n" + $0 } ?? message
            let alert = UIAlertController(title: nil, message: shown, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "확인", style: .default) { _ in once.run { cont.resume() } })
            presentPanel(alert) {
                self.showToast(shown)
                once.run { cont.resume() }
            }
        }
        // 안내를 확인한 뒤에 글쓰기 화면을 닫음 (먼저 닫으면 안내창이 같이 사라져 문구가 안 보임)
        if closeAfter {
            commentCompose = nil
            if nativeWrite != nil { forceCloseNativeWrite(quiet: true) }
        }
        // 관리 내역 비공개 등으로 거절 알림 후 갤러리 목록으로 돌아올 때 갤러리 정보 팝업이 남아 있으면 닫기
        let closePopJS = """
        (function(){
          var close = function(){
            try { if (typeof window.mgall_popClose === 'function') window.mgall_popClose(); } catch (e) {}
            document.querySelectorAll('#minor_info_pop, #major_info_pop, .layer-center-popup[id*="info_pop"]').forEach(function(el){
              el.style.setProperty('display', 'none', 'important');
            });
          };
          close(); setTimeout(close, 150); setTimeout(close, 450);
        })(); true
        """
        webView.evaluateJavaScript(closePopJS, completionHandler: nil)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        // 로그인 후 "비밀번호를 변경하시겠습니까?" 확인창 → 자동으로 '취소'(다음에)
        if Self.isPasswordChangeNag(message) {
            showToast("비밀번호 변경 안내를 건너뛰었어요")
            return false
        }
        if isUploader {
            if uploaderAlertMessage == nil { uploaderAlertMessage = message }
            return false
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = PanelOnce()
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in once.run { cont.resume(returning: false) } })
            alert.addAction(UIAlertAction(title: "확인", style: .default) { _ in once.run { cont.resume(returning: true) } })
            presentPanel(alert) { once.run { cont.resume(returning: false) } }
        }
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = PanelOnce()
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in once.run { cont.resume(returning: nil) } })
            alert.addAction(UIAlertAction(title: "확인", style: .default) { [weak alert] _ in
                let t = alert?.textFields?.first?.text
                once.run { cont.resume(returning: t) }
            })
            presentPanel(alert) { once.run { cont.resume(returning: nil) } }
        }
    }
}

// MARK: - SwiftUI 래퍼

struct WebView: UIViewRepresentable {
    let model: WebViewModel
    func makeUIView(context: Context) -> WebViewContainer { WebViewContainer(model: model) }
    func updateUIView(_ uiView: WebViewContainer, context: Context) {
        uiView.model = model
        uiView.attachWebView()
    }
}

/// 웹 화면을 담는 빈 상자. 웹뷰(model.webView)는 항상 한 상자 안에만 있도록 옮겨 붙임
/// 분할·접기 전환 때 옛 화면이 뒤늦게 사라져도, 이미 새 상자로 옮겨 간 웹뷰는 옛 상자와 함께 지워지지 않음
final class WebViewContainer: UIView {
    var model: WebViewModel

    init(model: WebViewModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .clear
        attachWebView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 웹뷰를 이 상자의 자식으로 (다른 상자에 있으면 옮겨 옴), 상자 크기에 맞춤
    func attachWebView() {
        let web = model.webView
        if web.superview !== self {
            // 이미 창(window)에 붙어 있는 다른 상자가 들고 있는데 이 상자는 아직 창에 안 붙었으면(분기 전환 중 해제될 옛 상자) 빼앗지 않음
            if let sv = web.superview, sv.window != nil, self.window == nil { return }
            web.removeFromSuperview()
            addSubview(web)
        }
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { attachWebView() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if model.webView.superview === self { model.webView.frame = bounds }
    }
}

// MARK: - 스와이프 제스처가 웹 스크롤과 같이 동작하도록

extension WebViewModel: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// 앱에서 쓴 디시콘 (껐다 켜도 남게 프로필별로 저장)
enum RecentDccon {
    static let key = "recentDccon"

    static func load() -> [DcconItem] {
        (Profile.defaults.array(forKey: key) as? [[String: String]] ?? []).compactMap { d in
            guard let pkg = d["pkg"], let detail = d["detail"], let src = d["src"].flatMap(URL.init(string:)) else { return nil }
            return DcconItem(pkg: pkg, detail: detail, alt: d["alt"] ?? "", src: src)
        }
    }

    static func add(_ used: [DcconItem]) {
        var list = load()
        for item in used where item.src != nil {
            list.removeAll { $0.id == item.id }
            list.insert(item, at: 0)
        }
        Profile.defaults.set(list.prefix(24).map { ["pkg": $0.pkg, "detail": $0.detail, "alt": $0.alt, "src": $0.src?.absoluteString ?? ""] },
                             forKey: key)
    }

    /// 앱에 저장한 것 먼저, 그 뒤에 디시가 준 최근 목록(겹치는 것 제외)
    static func merged(with server: [DcconItem]) -> [DcconItem] {
        let mine = load()
        let seen = Set(mine.map(\.id))
        return Array((mine + server.filter { !seen.contains($0.id) }).prefix(24))
    }
}
