import SwiftUI
import Combine
import WebKit

/// 디시인사이드 관련 주소 모음. 사이트 구조가 바뀌면 여기만 고치면 됩니다.
enum DC {
    /// 홈·통합검색은 모바일 디시가 PC UA에도 모바일 화면을 주므로 그대로 씀 (원본 DCApp과 같은 외형)
    static let home = URL(string: "https://m.dcinside.com/")!
    static let login = URL(string: "https://sign.dcinside.com/login?s_url=https%3A%2F%2Fwww.dcinside.com")!
    static let dccon = URL(string: "https://dccon.dcinside.com/")!
    /// 올해의 디시 리캡 (모바일 전용 화면 — PC 주소로 바꾸지 않음). 해가 바뀌면 이름의 연도도 함께
    static let recap = URL(string: "https://m.dcinside.com/recap")!
    static let recapTitle = "2026 디시 리캡"
    static let loginHost = "sign.dcinside.com"

    /// 디시 모바일 통합검색 결과 주소 (검색이 안 되면 이 형식만 고치면 됩니다)
    static func search(_ keyword: String) -> URL {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?")
        let q = keyword.addingPercentEncoding(withAllowedCharacters: allowed) ?? keyword
        return URL(string: "https://m.dcinside.com/search?keyword=\(q)") ?? home
    }

    /// 로그인/로그아웃 시 모든 탭을 새로고침하기 위한 알림
    static let sessionChanged = Notification.Name("DCSessionChanged")
    /// 차단 목록/숨김 설정이 바뀌었을 때
    static let filtersChanged = Notification.Name("DCFiltersChanged")
    /// 저장된 로그인 정보가 바뀌었을 때
    static let credentialsChanged = Notification.Name("DCCredentialsChanged")
}

/// 앱 화면 위로 띄우는 창 (보관함 / 검색 / 설정)
enum AppSheet: String, Identifiable {
    case library, posts, search, settings, quickWrite
    var id: String { rawValue }
}

/// 화면 하나(메인 브라우저) + 위로 띄우는 창들을 관리합니다.
/// 보관함·검색에서 고른 페이지는 모두 메인 브라우저에서 열려요.
@MainActor
final class AppRouter: ObservableObject {
    @Published var sheet: AppSheet?
    /// 퀵 글쓰기 창의 대상 (글쓰기 버튼 길게 누르기에서 채움)
    @Published var quickWriteTarget: QuickWriteTarget?
    /// 설정을 열 때 바로 보여줄 칸 (예: "block" = 차단)
    var settingsAnchor: String?
    let mainBrowser: WebViewModel
    private var syncBag = Set<AnyCancellable>()
    private var lastWriteSyncURL: URL?
    /// 분할 화면의 오른쪽(글) 화면 — 분할이 켜졌을 때만 화면에 붙음
    let detailBrowser: WebViewModel
    /// 가로로 넓은 화면에서 글 목록(왼쪽)과 글(오른쪽)을 나란히 보여 주는 중인지
    @Published private(set) var splitActive = false
    /// 설정에서 '분할화면 영역 조절하기'를 누름 → 분할 화면이 보이면 조절 막대를 띄움
    @Published var splitAdjusting = false
    /// 분할 화면 모드에서 갤로그(/gallog/)를 열 때는 분할하지 않고 전체 화면으로 표시
    @Published private(set) var isGallogFullScreen = false
    /// 분할 화면에서 왼쪽이 디시 홈이고 오른쪽 글 화면이 비어 있으면 홈을 창 전체 폭으로 씀 (오른쪽 빈 칸 숨김, 홈 카드 2×2)
    @Published private(set) var homeFullWidth = false
    /// 분할 화면에서 PC 갤러리 관리 내역 팝업이 열려 있으면 양쪽 분할 위로 전체 폭 표시
    @Published private(set) var mainManageLogFull = false
    @Published private(set) var detailManageLogFull = false
    /// 한 화면으로 접었을 때 오른쪽(글) 화면이 보던 글을 새로고침 없이 그대로 이어 보려고, 그 화면을 한 화면 자리에 보여 주는 중인지
    @Published private(set) var singleUsesDetail = false
    /// 접는 판단을 기다리는 동안(900ms) 글 화면을 미리 한 화면 자리에 보여 주는 중인지 (글목록이 먼저 떴다가 글로 바뀌는 깜빡임 방지)
    @Published private(set) var foldPreview = false
    /// 지금 한 화면(또는 분할의 왼쪽) 자리에 보이는 브라우저 — 주소 열기·계정 전환 등은 이 화면으로
    var primaryBrowser: WebViewModel { (singleUsesDetail || foldPreview) ? detailBrowser : mainBrowser }
    /// 분할 화면 오른쪽(글) 화면의 상단바 높이 — 왼쪽(목록) 상단바를 같은 높이로 맞추는 데 씀
    @Published var splitTopHeight: CGFloat = 0
    /// 세로 컨트롤바가 화면 위에 떠서 가리는 폭 (분할 화면이면 오른쪽 글 화면이 이 값을 씀) / 컨트롤바가 왼쪽에 있는지
    @Published var barOverlayWidth: CGFloat = 0
    @Published var barOverlayLeft = false

    init() {
        DuoStatusBar.migrate()      // 웹 화면을 만들기 전에 (페이지 여백이 상태바 방향을 따름)
        ButtonLift.normalizeBars()
        mainBrowser = WebViewModel(url: DC.home)
        detailBrowser = WebViewModel(url: URL(string: "about:blank")!)
        detailBrowser.isDetailPane = true
        detailBrowser.onSubmissionSuccess = { [weak self] in
            guard let self, self.splitActive else { return }
            self.mainBrowser.refreshSplitList()
        }
        // 오른쪽 글 화면의 '글목록' 버튼 → 왼쪽 목록을 그 갤러리 목록으로 (이미 그 갤러리 목록이면 그대로 둠)
        detailBrowser.showListInMain = { [weak self] url in
            guard let self else { return }
            if self.mainBrowser.isGalleryListPage, let cur = self.mainBrowser.url,
               Gallery.parse(cur)?.id == Gallery.parse(url)?.id { return }
            self.mainBrowser.load(url)
        }
        // 오른쪽(글) 칸에서 올린 글·수정 뒤 디시가 목록을 열면: 목록은 왼쪽에, 오른쪽은 그 글(새 글은 목록에서 찾아 엶, 못 찾으면 빈 안내)
        detailBrowser.writeEndedOnList = { [weak self] url, title, modify in
            guard let self, self.splitActive || self.singleUsesDetail, let g = Gallery.parse(url) else { return false }
            let list = Gallery(galleryID: g.id, name: g.id, kind: g.kind).url
            self.suppressDetailClearUntil = Date().addingTimeInterval(2.0)
            // 같은 갤러리는 성공 콜백에서 현재 검색·말머리·페이지 그대로 갱신한다.
            if !self.splitActive || !self.mainBrowser.isGalleryListPage ||
                WebViewModel.headGalleryKey(self.mainBrowser.webView.url) != WebViewModel.headGalleryKey(url) {
                self.mainBrowser.load(list)
            }
            if self.singleUsesDetail {
                // 접은 화면: 고친 글은 그대로 다시, 새 글이면 목록 화면으로
                if let modify { self.detailBrowser.load(modify) } else { self.closeSingleDetail() }
            } else if let modify {
                self.detailBrowser.load(modify)
            } else {
                self.detailBrowser.load(URL(string: "about:blank")!)
                self.mainBrowser.openWrittenPostFromList(title: title)
            }
            return true
        }
        // 오른쪽(글) 칸에서 연 목록·검색(작성글 검색 등)은 왼쪽 목록 칸에서. 오른쪽의 보던 글은 그대로
        detailBrowser.openListInMain = { [weak self] url in
            guard let self, self.splitActive || self.singleUsesDetail else { return false }
            // 랭킹의 목록 버튼은 왼쪽의 페이지·검색 조건·스크롤을 그대로 두고 랭킹만 닫는다.
            if let rank = self.detailBrowser.webView.backForwardList.currentItem?.url,
               WebViewModel.isGalleryRank(rank), let gallery = Gallery.parse(rank),
               let destination = Gallery.parse(url), destination == gallery, url.query == "id=\(gallery.id)" {
                if self.singleUsesDetail { self.closeSingleDetail() }
                else { self.detailBrowser.load(URL(string: "about:blank")!) }
                if !self.mainBrowser.isGalleryListPage || WebViewModel.headGalleryKey(self.mainBrowser.url) != WebViewModel.headGalleryKey(rank) {
                    self.mainBrowser.load(url)
                }
                return true
            }
            if self.singleUsesDetail {
                self.closeSingleDetail()      // 접은 화면: 목록은 글 화면이 아니라 목록 화면에 (글 화면에 열면 뒤로가 예전 갤러리로 감)
            } else {
                self.suppressDetailClearUntil = Date().addingTimeInterval(3.0)
            }
            self.mainBrowser.load(url)
            return true
        }
        // 분할 오른쪽 칸의 뒤로: 옛 글이 다른 갤러리면 그리로 가지 않고 비움 (갔다면 왼쪽 목록까지 예전 갤러리로 바뀌었음)
        detailBrowser.skipOtherGalleryBack = { [weak self] back in
            guard let self, self.splitActive,
                  let now = self.detailBrowser.webView.url.flatMap(Gallery.parse),
                  let before = Gallery.parse(back), before != now,
                  !self.mainListIsMixed else { return false }
            self.detailBrowser.load(URL(string: "about:blank")!)
            return true
        }
        // 갤러리 목록에서 스와이프 → 하단 바 "갤러리" 버튼과 같은 효과
        mainBrowser.onGallerySwipe = { [weak self] in self?.sheet = .library }
        detailBrowser.onGallerySwipe = { [weak self] in self?.sheet = .library }
        // 분할을 접어 오른쪽 글 화면을 한 화면으로 보는 중에 글에서 뒤로 가면, 그 화면에서 본 이전 글이 아니라 목록(왼쪽 화면)으로
        detailBrowser.backToListHandler = { [weak self] in
            guard let self, self.singleUsesDetail else { return false }
            // 목록 화면이 이 글과 다른 갤러리에 있으면(읽다가 갤러리를 옮긴 경우 등) 이 글의 갤러리 목록으로
            if let post = self.detailBrowser.webView.url, let g = Gallery.parse(post), !self.mainListIsMixed,
               self.mainBrowser.webView.url.flatMap(Gallery.parse).map({ $0 != g }) ?? false {
                self.mainBrowser.load(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
            }
            self.closeSingleDetail()
            return true
        }
        // 분할 화면이면 글 목록에서 누른 글은 오른쪽에서 엶.
        // 접은 듀오도 글은 오른쪽(글) 화면에서 엶 → 펼칠 때 새로 불러오지 않고, 뒤로 가면 목록이 그대로 있음
        mainBrowser.postInterceptor = { [weak self] url in
            guard let self else { return false }
            if self.mainBrowser.manageLogOpen { self.mainBrowser.closeManageLog() }
            if self.splitActive {
                self.detailBrowser.load(url)
                return true
            }
            guard self.foldedDuo, self.canLeaveMainForPost else { return false }
            self.openInSingleDetail(url)
            return true
        }
        // 분할 화면에서 새 글을 쓰고 목록으로 돌아오면 쓴 글을 오른쪽에서 엶
        mainBrowser.openWrittenPost = { [weak self] url in
            guard let self, self.splitActive else { return false }
            self.detailBrowser.load(url)
            return true
        }
        // 분할 화면에서 오른쪽(글)에서 글쓰기를 열면 왼쪽 목록도 그 갤러리로 바꿈
        detailBrowser.$url
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                guard let self, self.splitActive, let url,
                      let gid = AutoImageStore.writeGalleryID(from: url), !gid.isEmpty,
                      url != self.lastWriteSyncURL else { return }
                self.lastWriteSyncURL = url
                let parts = url.pathComponents.filter { $0 != "/" }
                let kind: GalleryKind = parts.contains("writemini") || parts.first == "mini" ? .mini : (parts.contains("writepr") || parts.first == "person" ? .person : .board)
                let bare = DCGalleryID.bare(gid)
                if let cur = self.mainBrowser.url.flatMap(Gallery.parse), cur.id == bare, cur.kind == kind { return }
                self.mainBrowser.load(Gallery(galleryID: bare, name: bare, kind: kind).url)
            }
            .store(in: &syncBag)
        // 어떤 경로로든 왼쪽 화면에 글이 열려 버리면 바로 오른쪽으로 옮김
        mainBrowser.postLanded = { [weak self] url in
            guard let self, self.splitActive else { return }
            self.movePostToDetail(url)
        }
        // 분할 화면에서 왼쪽이 홈(m.dcinside.com/)으로 이동하거나 다른 갤러리로 이동하면 오른쪽에 열려 있던 이전 글을 비움
        mainBrowser.$url
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] main in
                guard let self, self.splitActive else { return }
                if let until = self.suppressDetailClearUntil, Date() < until { return }
                guard let du = self.detailBrowser.url, du.scheme != "about" else { return }
                if WebViewModel.isDCHomeURL(main) {
                    self.detailBrowser.load(URL(string: "about:blank")!)
                    return
                }
                if let mainG = main.flatMap(Gallery.parse)?.id,
                   let detailG = Gallery.parse(du)?.id,
                   mainG != detailG {
                    self.detailBrowser.load(URL(string: "about:blank")!)
                }
            }
            .store(in: &syncBag)
        // 분할 화면에서 오른쪽 글이 알림·내부 링크 등으로 다른 갤러리 글로 이동하면 왼쪽 목록도 해당 갤러리로 통일
        detailBrowser.$url
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] detail in
                guard let self, self.splitActive,
                      let du = detail, PostKey.from(du) != nil,
                      let dg = Gallery.parse(du) else { return }
                let curMain = self.mainBrowser.url.flatMap(Gallery.parse)
                if curMain?.id == dg.id || curMain?.id == "dcbest" { return }
                self.suppressDetailClearUntil = Date().addingTimeInterval(2.0)
                self.mainBrowser.load(Gallery(galleryID: dg.id, name: dg.id, kind: dg.kind).url)
            }
            .store(in: &syncBag)
        // PC 갤러리 관리 내역 팝업은 분할 화면에서도 전체 화면 폭으로 표시 (닫으면 원래 분할 폭 복귀)
        mainBrowser.$manageLogOpen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] open in self?.mainManageLogFull = open }
            .store(in: &syncBag)
        detailBrowser.$manageLogOpen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] open in self?.detailManageLogFull = open }
            .store(in: &syncBag)
        // 홈이 분할 왼쪽에 있고 오른쪽 글 화면이 비어 있으면 홈을 전체 폭으로 (오른쪽 빈 칸 숨김). 글을 열면 다시 분할
        Publishers.CombineLatest3(mainBrowser.$url, detailBrowser.$url, detailBrowser.$loadFailure)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] main, detail, detailFailure in
                guard let self else { return }
                // 오른쪽에서 글을 열다 실패했으면 빈 화면이 아님 (안내가 보여야 함)
                let emptyDetail = (detail == nil || detail?.scheme == "about") && detailFailure == nil
                let full = WebViewModel.isDCHomeURL(main) && emptyDetail
                let wasFull = self.homeFullWidth
                self.homeFullWidth = full
                self.mainBrowser.isSplitListPane = self.splitActive && !self.isGallogFullScreen && !full
                if wasFull != full && self.splitActive {
                    self.mainBrowser.armTransitionCover()
                }
            }
            .store(in: &syncBag)
        // 갤로그(/gallog/)는 분할 화면에서도 전체 화면으로 표시
        mainBrowser.$url
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                guard let self else { return }
                let wasGallog = self.isGallogFullScreen
                // 갤로그(/gallog/), 통합검색(/search/, search.dcinside.com), 갤러리 관리 내역, 로그인(sign/msign), 글쓰기/수정(/board/write, /board/modify)은 분할 화면에서도 전체 화면으로 표시
                let nowGallog = url?.path.contains("/gallog") == true
                    || url?.host == "gallog.dcinside.com"
                    || url?.path.hasPrefix("/search") == true
                    || url?.path.hasPrefix("/managehistory") == true
                    || url?.host?.hasPrefix("search.") == true
                    || url?.host == "sign.dcinside.com"
                    || url?.host == "msign.dcinside.com"
                    || url?.path.contains("/board/write") == true
                    || url?.path.contains("/board/modify") == true
                self.isGallogFullScreen = nowGallog
                self.mainBrowser.isSplitListPane = self.splitActive && !nowGallog && !self.homeFullWidth
                if wasGallog != nowGallog {
                    if self.splitActive { self.mainBrowser.armTransitionCover() }
                    DispatchQueue.main.async { [mainBrowser, detailBrowser] in
                        mainBrowser.applyFilters()
                        mainBrowser.nudgeLayout()
                        detailBrowser.applyFilters()
                        detailBrowser.nudgeLayout()
                    }
                }
                // 분할화면에서 갤로그를 보다가 회전(접기)한 뒤 뒤로 가기로 갤로그를 빠져나올 때,
                // detailBrowser에 이전에 보던 글이 열려 있었다면 singleUsesDetail로 복원
                if wasGallog && !nowGallog && !self.splitActive && !self.singleUsesDetail,
                   let du = self.detailBrowser.url, PostKey.from(du) != nil {
                    self.singleUsesDetail = true
                    self.detailBrowser.isDetailPane = false
                }
            }
            .store(in: &syncBag)
        detailBrowser.$url
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                guard let self, self.splitActive, let url,
                      url.path.contains("/gallog") || url.host == "gallog.dcinside.com" || url.path.hasPrefix("/managehistory") else { return }
                self.mainBrowser.load(url)
                if self.detailBrowser.canGoBack { self.detailBrowser.goBack() }
            }
            .store(in: &syncBag)
    }

    private var suppressDetailClearUntil: Date? = nil

    func open(_ url: URL) {
        sheet = nil
        // 알림에서 온 주소: 댓글 번호를 떼고 평소처럼 연 뒤 그 댓글로 이동·강조
        var url = url
        var focus: Int?
        if let f = url.fragment, f.hasPrefix(DCGalleryID.alarmCommentPrefix) {
            focus = Int(f.dropFirst(DCGalleryID.alarmCommentPrefix.count))
            url = URL(string: url.absoluteString.replacingOccurrences(of: "#" + f, with: "#focus_cmt")) ?? url
        }
        let key = PostKey.from(url)
        // 랭킹은 목록 URL을 쓰지만 분할 화면에서는 글처럼 오른쪽에 연다.
        let inDetail = splitActive && (key != nil || WebViewModel.isGalleryRank(WebViewModel.toPCURL(url)))
        var target = inDetail ? detailBrowser : primaryBrowser
        // 글을 쓰는 중이면: 임시저장하고 글쓰기 화면을 닫은 뒤에 이동 (그냥 옮기면 쓰던 글이 사라졌음)
        if [mainBrowser, detailBrowser].contains(where: \.isSubmittingWrite) {
            primaryBrowser.showToast("글을 등록하는 중이에요. 끝난 뒤에 다시 눌러 주세요", seconds: 3)
            return
        }
        var writeNote: String?
        for browser in [mainBrowser, detailBrowser] {
            if let note = browser.suspendWriteForNavigation(leavePage: browser !== target) { writeNote = note }
            if let session = browser.nativeWrite, !session.closing { return } // 사진 저장 실패 시 편집 화면 유지
        }
        // 접은 화면에서 글을 읽다가 갤러리·홈을 열면 목록 화면으로 돌아가서 (글 화면에 열면 뒤로가 예전 갤러리로 감)
        if singleUsesDetail, key == nil {
            closeSingleDetail()
            target = mainBrowser
        }
        if let writeNote { target.showToast(writeNote, seconds: 5) }
        // 분할 화면에서 홈이나 다른 갤러리에 있다가 알림·외부 링크 등으로 다른 갤러리 글을 열면 왼쪽도 해당 갤러리 목록으로 동기화
        // (단, dcbest 등 특수 목록이거나 이미 같은 갤러리인 경우 불필요한 새로고침 방지)
        if splitActive, key != nil, let g = Gallery.parse(url) {
            let curMain = mainBrowser.url.flatMap(Gallery.parse)
            let isSpecialMain = curMain?.id == "dcbest"
            if curMain == nil || (!isSpecialMain && curMain?.id != g.id) {
                suppressDetailClearUntil = Date().addingTimeInterval(2.0)
                mainBrowser.load(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
            }
        }
        // 접은 듀오: 알림·외부 링크·홈에서 연 글도 글 화면에서 (왼쪽은 그 글의 갤러리 목록 → 뒤로 가기·펼치기에 그대로 쓰임)
        if key != nil, foldedDuo, !singleUsesDetail, canLeaveMainForPost {
            if let g = Gallery.parse(url) {
                let curMain = mainBrowser.url.flatMap(Gallery.parse)
                if curMain == nil || (curMain?.id != "dcbest" && curMain?.id != g.id) {
                    mainBrowser.load(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
                }
            }
            let sameDetail = key != nil && detailBrowser.url.flatMap(PostKey.from) == key
            if sameDetail {
                saveListOffset()
                detailBrowser.isDetailPane = false
                singleUsesDetail = true
                if let focus, let key {
                    detailBrowser.focusOrReloadAlarmComment(focus, in: key)
                } else {
                    detailBrowser.reloadPost(commentsAnchor: url.fragment == "comment_box" || url.fragment == "focus_cmt")
                }
            } else {
                openInSingleDetail(url)
                if let focus, let key { detailBrowser.focusAlarmComment(focus, in: key, waitForLoad: true) }
            }
            return
        }
        // 그 화면에 이미 같은 글이 떠 있으면 주소만 바꿔 불러서는 아무 일도 안 일어남 (WebKit이 새로 받지 않음) → 댓글 갱신·강조 또는 재로딩
        if let key, let cur = target.url, PostKey.from(cur) == key {
            if let focus {
                target.focusOrReloadAlarmComment(focus, in: key)
            } else {
                target.reloadPost(commentsAnchor: url.fragment == "comment_box" || url.fragment == "focus_cmt")
            }
            return
        }
        if let focus, let key { target.focusAlarmComment(focus, in: key, waitForLoad: true) }
        target.load(url)
    }

    /// 목록 화면에 여러 갤러리의 글이 섞여 있는지 (홈·실시간 베스트·통합 검색·갤로그) — 거기서 연 글은 갤러리가 달라도 그대로 돌아감
    private var mainListIsMixed: Bool {
        guard let u = mainBrowser.webView.url else { return false }
        guard let g = Gallery.parse(u) else { return true }
        return g.id == "dcbest"
    }

    /// 분할 화면인데 왼쪽에 글이 떠 있으면 → 글은 오른쪽으로, 왼쪽은 그 글의 갤러리 목록으로 (뒤로 가기가 다른 갤러리거나 홈이면 그 글의 목록으로 이동)
    func movePostToDetail(_ url: URL) {
        let g = Gallery.parse(url)
        suppressDetailClearUntil = Date().addingTimeInterval(2.0)
        detailBrowser.load(url)
        let backURL = mainBrowser.webView.backForwardList.backItem?.url
        let backIsHome = backURL == nil || WebViewModel.isDCHomeURL(backURL)
        let backSameGallery = g == nil || backURL.flatMap(Gallery.parse)?.id == g?.id
        if mainBrowser.canGoBack, !backIsHome, backSameGallery {
            mainBrowser.goBack()
        } else if let g {
            mainBrowser.load(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
        }
    }

    /// 오른쪽(글) 화면이 글쓰기·수정 중인지
    private var detailIsWriting: Bool {
        detailBrowser.nativeWrite != nil || (detailBrowser.url.flatMap(AutoImageStore.writeGalleryID) != nil)
    }

    /// 접은 듀오(바깥 화면)를 한 화면으로 쓰는 중. 일반 아이폰은 힌지가 없어 항상 false
    private var foldedDuo: Bool { !splitActive && DisplayState.shared.outerDisplay }

    /// 왼쪽 화면을 그대로 두고 글을 따로 열어도 되는지: 글쓰기·삭제·로그인 화면에서 글로 넘어가는 것은 그 화면의 흐름이라 건드리지 않음
    private var canLeaveMainForPost: Bool {
        guard mainBrowser.nativeWrite == nil else { return false }
        guard let u = mainBrowser.webView.url else { return true }
        return AutoImageStore.writeGalleryID(from: u) == nil && !u.path.contains("/board/delete")
            && u.host != "sign.dcinside.com" && u.host != DC.loginHost
    }

    /// 목록 웹뷰는 화면에서 뺐다가 다시 붙이면 맨 위로 돌아감 (새로 불러오지는 않음) → 가리기 전 위치를 적어 두고 다시 보일 때 되돌림
    private var listOffset: (url: URL, point: CGPoint)?

    private func saveListOffset() {
        guard let u = mainBrowser.webView.url else { return }
        listOffset = (u, mainBrowser.webView.scrollView.contentOffset)
    }

    private func restoreListOffset() {
        guard let saved = listOffset else { return }
        Task { @MainActor in
            for ms in [60, 200, 500] {
                try? await Task.sleep(for: .milliseconds(ms))
                let sv = mainBrowser.webView.scrollView
                // 다른 페이지로 갔거나, 이미 손으로 움직였거나, 내용이 아직 짧으면 건드리지 않음
                guard mainBrowser.webView.url == saved.url, !sv.isDragging, !sv.isDecelerating,
                      sv.contentOffset.y <= -sv.adjustedContentInset.top + 1 else { continue }
                let maxY = max(-sv.adjustedContentInset.top, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
                sv.setContentOffset(CGPoint(x: saved.point.x, y: min(saved.point.y, maxY)), animated: false)
            }
        }
    }

    /// 접은 듀오에서 글 열기: 오른쪽(글) 화면을 한 화면 자리에 보여 줌
    private func openInSingleDetail(_ url: URL) {
        saveListOffset()
        detailBrowser.isDetailPane = false
        singleUsesDetail = true
        detailBrowser.load(url)
    }

    /// 한 화면으로 접힌 상태에서 오른쪽 글 화면을 닫고 목록 화면으로 돌아감 (글은 닫힌 것으로 보고 오른쪽은 빈 화면으로)
    private func closeSingleDetail() {
        defer { restoreListOffset() }
        singleUsesDetail = false
        detailBrowser.load(URL(string: "about:blank")!)
    }

    /// 접기가 시작됐을 때(분할 → 한 화면) 글이 있으면 글 화면을 바로 한 화면 자리에 보여 줌. 실제 접기는 scheduleSplit의 대기 뒤에 확정
    func previewFold() {
        guard splitActive, !foldPreview, !isGallogFullScreen, let u = detailBrowser.url,
              PostKey.from(u) != nil || WebViewModel.isGalleryRank(u) else { return }
        saveListOffset()
        foldPreview = true
        detailBrowser.isDetailPane = false
    }

    /// 접기 취소 (대기 중에 다시 분할로 돌아옴): 미리 보여 주던 것을 되돌림
    func cancelFoldPreview() {
        guard foldPreview else { return }
        foldPreview = false
        detailBrowser.isDetailPane = true
        restoreListOffset()
    }

    /// 분할 화면 켜기/끄기 (화면이 가로로 넓어지거나 좁아질 때)
    func setSplit(_ on: Bool) {
        if on { cancelFoldPreview() }
        guard on != splitActive else { return }
        splitActive = on
        mainBrowser.isSplitListPane = on && !isGallogFullScreen && !homeFullWidth
        if on {
            // 접었을 때 오른쪽 화면을 한 화면 자리에서 쓰고 있었으면 그대로 오른쪽으로 돌려보냄 (왼쪽 목록은 그대로 남아 있음)
            let wasSingleDetail = singleUsesDetail
            singleUsesDetail = false
            detailBrowser.isDetailPane = true
            if wasSingleDetail {
                restoreListOffset()
                // 접은 사이에 글이 아닌 곳으로 갔으면 오른쪽은 빈 화면으로, 글을 보고 있었다면 왼쪽이 홈일 때 그 글의 갤러리 목록으로 맞춤
                if detailIsWriting {
                    // 접은 채 글 화면에서 글쓰기·수정을 하던 중: 그 웹뷰를 그대로 둠 (비우면 쓰던 화면이 닫히고 목록으로 튕김)
                } else if let u = detailBrowser.url, PostKey.from(u) == nil, !WebViewModel.isGalleryRank(u), u.scheme != "about" {
                    // 글 화면에서 '글목록' 등으로 목록을 보고 있었으면 왼쪽이 그 목록을 이어받음
                    if Gallery.parse(u) != nil, AutoImageStore.writeGalleryID(from: u) == nil { mainBrowser.load(u) }
                    detailBrowser.load(URL(string: "about:blank")!)
                } else if let u = detailBrowser.url, PostKey.from(u) != nil,
                          mainBrowser.url == nil || WebViewModel.isDCHomeURL(mainBrowser.url),
                          let g = Gallery.parse(u) {
                    mainBrowser.load(Gallery(galleryID: g.id, name: g.id, kind: g.kind).url)
                }
            } else if let u = mainBrowser.url, PostKey.from(u) != nil || WebViewModel.isGalleryRank(u) {
                // 글이나 랭킹은 오른쪽으로 옮기고 왼쪽은 목록으로 돌아감
                movePostToDetail(u)
            }
        } else {
            foldPreview = false
            if detailIsWriting {
                // 글 화면에서 연 글쓰기·수정 중에 접음: 뒤의 웹뷰도 그대로 오른쪽 것
                singleUsesDetail = true
                detailBrowser.isDetailPane = false
            } else if !isGallogFullScreen, let u = detailBrowser.url, PostKey.from(u) != nil || WebViewModel.isGalleryRank(u) {
                // 접으면 오른쪽 글 화면을 그대로 한 화면 자리에 보여 줌 (새로 불러오지 않아 스크롤·입력 중이던 것이 유지됨)
                singleUsesDetail = true
                detailBrowser.isDetailPane = false
            }
        }
        // 분할이 바뀐 뒤 두 웹 화면을 새 자리 크기에 맞춰 다시 배치하고 duoCol/duoFlip/duoOff 설정도 즉시 동기화
        DispatchQueue.main.async { [mainBrowser, detailBrowser] in
            mainBrowser.applyFilters()
            detailBrowser.applyFilters()
            mainBrowser.nudgeLayout()
            detailBrowser.nudgeLayout()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [mainBrowser, detailBrowser] in
            mainBrowser.applyFilters()
            detailBrowser.applyFilters()
            mainBrowser.nudgeLayout()
            detailBrowser.nudgeLayout()
        }
    }

    /// 계정 전환: 지금 로그인을 지우고 → 로그인 화면을 열어 고른 계정으로 자동 로그인
    func switchAccount(_ account: LoginCredential) {
        sheet = nil
        primaryBrowser.loginHere(account)     // 로그인이 끝나면 보던 페이지로 돌아옴
    }

    /// 임시저장 글을 이어서 쓰기: 글쓰기 화면을 열고, 다 열리면 내용을 채움
    func openDraft(_ draft: Draft) {
        primaryBrowser.pendingDraft = draft
        var url = draft.writeURL ?? URL(string: "https://m.dcinside.com/write/\(draft.galleryID)")!
        // 예전에 잘못 저장된 미니 갤러리 글쓰기 주소(/mini/write/) 고치기
        if let fixed = URL(string: url.absoluteString.replacingOccurrences(of: "m.dcinside.com/mini/write/", with: "m.dcinside.com/writemini/")) { url = fixed }
        open(url)
    }
}

@main
struct DCApp: App {
    @StateObject private var favorites = FavoritesStore()
    @StateObject private var router = AppRouter()
    @StateObject private var fonts = FontStore.shared
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(favorites)
                .environmentObject(router)
                .environment(\.font, fonts.swiftUIFont)     // 고른 글꼴 (nil = 시스템). .font(...)를 직접 준 곳은 그대로
                .overlay { LockCover() }                    // 잠겨 있으면 첫 화면부터 가림 (가림막 창이 뜨기 전 깜빡임 방지)
                .task { await AppLock.shared.startup() }    // 잠금이 켜져 있으면 켜자마자 인증
                // 광고차단 원격 자료(디시 필터·NamuLink)는 백그라운드로 받아 캐시 (시작을 기다리지 않음, 6시간 간격)
                .task { AdFilterUpdater.refreshIfNeeded() }
                .task { AppTunnelManager.shared.startObserving() }
                // 백그라운드로 갈 때 알림 확인 예약 → iOS가 깨우면 디시 알림 확인
                .onChangeCompat(of: scenePhase) { _, phase in
                    if phase == .background { DCNotify.schedule() }
                    if phase == .active { AdFilterUpdater.refreshIfNeeded() }
                    AppLock.shared.scenePhaseChanged(phase)      // 앱 잠금 / 전환 화면 가리기
                }
        }
        .backgroundTask(.appRefresh(DCNotify.refreshTaskID)) {
            await DCNotify.backgroundRefresh()
        }
    }
}

/// 앱 탭바 없이 브라우저 하나만. 하단 바의 갤러리/검색, ⋮ 메뉴의 설정 등은 창으로 열림
/// 한손 모드: 화면 위쪽을 비워두고(PIP 영상 자리) 아래쪽에서만 앱이 동작
struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @AppStorage(DuoStatusBar.verticalKey, store: Profile.defaults) private var duoVerticalStatus = false
    @ObservedObject private var display = DisplayState.shared
    /// 가로 상태바의 듀오는 앱 영역 위(상태바 줄)에도 그리므로 잘라내는 틀을 위로 넓힘
    /// 접은 듀오의 가로 상태바에서는 글쓰기 화면이 상태바 줄에 버튼을 두므로 화면 틀 자체를 위 끝까지
    private var writeInStatusRow: Edge.Set { !compactMode && display.outerDisplay && DuoStatusBar.isHorizontal ? .top : [] }
    private var statusRowBleed: CGFloat { !duoVerticalStatus && !compactMode && (display.outerDisplay || router.splitActive) && DuoStatusBar.isHorizontal ? -200 : 0 }
    @EnvironmentObject private var favorites: FavoritesStore
    @AppStorage("compactMode", store: Profile.defaults) private var compactMode = false
    @AppStorage("splitView", store: Profile.defaults) private var splitSetting = true
    /// 세로로 긴 넓은 화면(아이패드·듀오 펼침)에서도 분할
    @AppStorage("splitViewPortrait", store: Profile.defaults) private var portraitSplitSetting = true
    @AppStorage("showPerfHUD", store: Profile.defaults) private var showPerfHUD = false
    /// 테마가 바뀌면 화면을 새로 그려 상단바·강조색에 바로 반영
    @AppStorage(DCTheme.storageKey, store: Profile.defaults) private var themeRaw = AppTheme.dc.rawValue
    @Environment(\.colorScheme) private var systemScheme
    /// GitHub에 새 버전이 있으면 알림창
    @State private var availableUpdate: AppRelease?
    /// 처음 켰을 때 기능 소개 (한 번 보면 다시 안 뜸)
    @AppStorage(Tutorial.seenKey, store: Profile.defaults) private var tutorialSeen = false
    @State private var showTutorial = false
    /// 새 컨트롤바 안내 (업데이트 뒤 한 번만)
    @State private var showSwipeNotice = false
    /// 튜토리얼을 '시작하기'로 끝내면 버전 정보/업데이트 화면을 연다 (끝난 뒤 onDismiss에서)
    @State private var aboutAfterTutorial = false
    @State private var showAboutAfterTutorial = false
    /// 처음 켠 튜토리얼이 끝나면 앱 아이콘 고르기 화면을 한 번 보여 줌
    @State private var iconPickAfterTutorial = false
    @State private var showIconPicker = false
    /// 튜토리얼(과 버전 정보 화면)이 모두 내려간 뒤, 첫 실행이었으면 앱 아이콘 고르기를 띄움
    private func afterTutorialIconPick() {
        guard iconPickAfterTutorial else { return }
        iconPickAfterTutorial = false
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            showIconPicker = true
        }
    }
    /// 다른 안내·화면(튜토리얼, 업데이트, 아이콘 고르기, 잠금)이 모두 내려간 뒤에 띄움
    private func showSwipeNoticeOnce() async {
        let key = "swipeBarNoticeShown"
        guard !Profile.defaults.bool(forKey: key), ControlBarItem.swipeBarOn,
              !Profile.defaults.bool(forKey: ControlBarItem.fanKey) else { return }
        // 튜토리얼 → 버전 정보 → 아이콘 고르기 사이에는 잠깐 아무것도 안 뜬 틈이 있어, 2초 내내 조용할 때만 띄움
        var quiet = 0
        while quiet < 4 {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            let busy = showTutorial || aboutAfterTutorial || showAboutAfterTutorial || iconPickAfterTutorial || showIconPicker
                || availableUpdate != nil || router.sheet != nil || AppLock.shared.locked
            quiet = busy ? 0 : quiet + 1
        }
        Profile.defaults.set(true, forKey: key)
        showSwipeNotice = true
    }
    /// 앱 사용 중 새 디시 알림 배너
    @ObservedObject private var alarms = AlarmStore.shared
    @State private var bannerTask: Task<Void, Never>?
    /// 듀오 오른쪽 빈 줄 (상단바가 그 줄까지 늘어나지 않게 위쪽을 바탕색으로 덮음)
    @ObservedObject private var sideColumn = SideColumnLayout.shared
    @AppStorage("compactTopRatio", store: Profile.defaults) private var topRatio = 0.34
    @State private var keyboardVisible = false
    @State private var dragStartRatio: Double?      // 핸들을 끌기 시작할 때의 높이
    @State private var exitHoldTask: Task<Void, Never>?   // 맨 위에서 버티는 시간 재기
    @State private var exitArmed = false            // 맨 위에 닿아 해제 대기 중 (핸들 색 바뀜)

    private static let minTopRatio = 0.12
    private static let maxTopRatio = 0.6
    private static let exitHoldDelay: Duration = .milliseconds(300)

    /// 앱 창의 실제 높이 (UIScreen.main은 화면이 두 개인 기기(듀오)에서 엉뚱한 화면을 줄 수 있어서 창 크기를 직접 잼)
    @State private var windowHeight: CGFloat = 800
    @State private var windowWidth: CGFloat = 0


    /// 분할 경계: 저장한 비율과, 조절 중인 값('완료' 전에는 저장하지 않음)
    @AppStorage(SplitRatio.key, store: Profile.defaults) private var splitRatio = SplitRatio.standard
    @State private var splitDraft: Double?
    @State private var bookFold = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var centerOnFold: Bool {
        bookFold && !display.outerDisplay && isSplit && !router.splitAdjusting &&
            !router.isGallogFullScreen && !homeFull && !router.mainManageLogFull && !router.detailManageLogFull
    }
    private func shownSplitRatio(_ total: CGFloat) -> Double {
        SplitRatio.clamped(centerOnFold ? 0.5 : (splitDraft ?? splitRatio), total: total)
    }
    /// 조절 중에는 홈 전체 폭을 풀어 두 칸이 보이게
    private var homeFull: Bool { router.homeFullWidth && !router.splitAdjusting }
    private var mainManageFull: Bool { router.mainManageLogFull && !router.splitAdjusting }
    private var detailManageFull: Bool { !homeFull && !mainManageFull && router.detailManageLogFull && !router.splitAdjusting }

    /// 충분히 넓으면 글 목록 | 글 나란히. 가로와 세로는 설정이 따로
    private var isSplit: Bool {
        guard !compactMode else { return false }
        if windowWidth > windowHeight { return splitSetting && windowWidth >= 900 }
        // 세로: 가로·세로 모두 넓은 화면만 (접은 듀오·일반 아이폰은 나누지 않음)
        return portraitSplitSetting && windowWidth >= 600 && ControlBarItem.isLargeScreenDevice
    }

    /// 분할을 켜는 건 바로, 끄는 건 잠깐 기다렸다가 (다른 앱에 갔다 오는 사이 창 크기가 잠깐 바뀌어도 분할이 풀렸다 켜지며 글이 왼쪽에 뜨지 않게)
    @State private var splitTask: Task<Void, Never>?
    private func scheduleSplit() {
        splitTask?.cancel()
        if isSplit {
            router.setSplit(true)
        } else {
            // 접기 시작: 글이 있으면 글 화면을 바로 보여 줌 (목록이 잠깐 떴다가 글로 바뀌는 깜빡임 없음)
            router.previewFold()
            splitTask = Task {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                if !isSplit { router.setSplit(false) } else { router.cancelFoldPreview() }
            }
        }
    }

    /// 앱 창의 아래 안전 영역 높이 (홈 바 자리)
    private static var windowBottomSafe: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { $0.windowLevel == .normal && !$0.isHidden }
            .map(\.safeAreaInsets.bottom).max() ?? 0
    }

    private func closeBanner() {
        bannerTask?.cancel()
        AlarmStore.shared.incoming = nil
    }

    /// 한손 모드에서 비워둘 위쪽 높이 (상태바 포함)
    private var topGap: CGFloat {
        compactMode ? windowHeight * topRatio : 0
    }

    var body: some View {
        // 화면 구조는 항상 같게 유지하고(웹뷰가 빠지지 않도록), 한손 모드일 때 위쪽 여백만 줌
        ZStack {
            Color.black.ignoresSafeArea()
                .opacity(compactMode ? 1 : 0)   // 한손 모드일 때만 위쪽 빈 공간을 검게
            GeometryReader { geo in
                // 실제로 배정받은 폭·높이 기준으로 배치 (화면 밖으로 삐져나가 컨트롤바가 잘리지 않게)
                let total = geo.size.width
                let list = (total * shownSplitRatio(total)).rounded()
                ZStack(alignment: .topLeading) {
                    if isSplit && !router.isGallogFullScreen {
                        let mainExpanded = homeFull || mainManageFull
                        // 아래층: 오른쪽(글) 화면
                        HStack(spacing: 0) {
                            Color.clear.frame(width: detailManageFull ? 0 : list).allowsHitTesting(false)
                            if !detailManageFull { Divider().ignoresSafeArea() }
                            NavigationStack {
                                BrowserView(model: router.detailBrowser, fallbackTitle: "글", showsMenuButton: false)
                            }
                            .duoStatusRowHost()
                            .keepsTopStatusBar()
                            .id(themeRaw)
                        }
                        .frame(width: total, height: geo.size.height, alignment: .leading)
                        // 홈·관리내역을 전체 폭으로 쓸 때는 오른쪽 글 화면을 숨김 — 화면 구조는 그대로 둬서 웹뷰가 빠지지 않게
                        .opacity(mainExpanded ? 0 : 1)
                        .allowsHitTesting(!mainExpanded)
                        // 위층: 왼쪽(목록) 화면을 창 전체 폭으로 (내비게이션 바 없이 SwiftUI로만) — 목록 폭 밖은 비어 있어 글 화면이 눌리고,
                        // 컨트롤바는 창 오른쪽 끝에서 글 위에 떠 있음
                        BrowserView(model: router.mainBrowser, fallbackTitle: "홈", showsMenuButton: true, splitListWidth: mainExpanded ? nil : list, detailPane: router.detailBrowser, fullWidthSplitBar: mainExpanded)
                            .duoStatusRowHost()
                            .safeAreaPaddingBottomCompat(Self.windowBottomSafe)   // 내비게이션 스택이 없어진 만큼 아래 안전 영역(홈 바)을 되돌려 컨트롤바 높이를 한 화면일 때와 같게
                            .id(themeRaw)
                            .frame(width: total, height: geo.size.height, alignment: .topLeading)
                            .opacity(detailManageFull ? 0 : 1)
                            .allowsHitTesting(!detailManageFull)
                    } else {
                        NavigationStack {
                            BrowserView(model: router.primaryBrowser, fallbackTitle: "홈", showsMenuButton: true)
                        }
                        .duoStatusRowHost()
                        .keepsTopStatusBar()   // 듀오: 시계가 옆 세로 줄로 가며 뒤로가기가 컨트롤바 위로 겹치지 않게 NavigationStack 바깥에서도 가로 고정
                        .id("\(themeRaw)-\(router.singleUsesDetail || router.foldPreview)")
                    }
                }
                .frame(width: total, height: geo.size.height, alignment: .topLeading)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: centerOnFold)
                // 키보드가 올라오면 이 영역이 키보드 윗변까지로 줄어드는데, 아래를 잘라 버리면 댓글 입력창의 어두운 막·배경이 키보드 아래까지 못 내려가 흰 바탕이 보임
                // → 위·좌·우만 자르고 아래는 길게 열어 둠
                .mask(Rectangle().padding(.bottom, -1200).padding(.top, statusRowBleed))
            }
            // clipShape 대신 mask: 가로 상태바의 듀오는 상태바 줄에 올린 제목이 위쪽에서 잘리지 않아야 함
            .mask(UnevenRoundedRectangle(topLeadingRadius: compactMode ? 22 : 0,
                                         topTrailingRadius: compactMode ? 22 : 0,
                                         style: .continuous)
                    .padding(.top, statusRowBleed))
            .padding(.top, topGap)
            // 앱 화면이 상태바·홈 바 영역까지 덮도록 (남색 상단바가 위 끝까지, 아래 검은 띠 없음)
            // 키보드 처리는 그대로 두기 위해 .container만 무시
            .ignoresSafeArea(.container, edges: .all)
            // 키보드가 올라오거나 내려갈 때(특히 듀오 동영상 분할) 앱 화면 전체 높이가 줄었다가 늦게 돌아와 아래가 흰 바탕으로 비는 문제
            // → 앱 화면은 키보드로 줄이지 않음 (웹뷰는 WebKit이, 댓글 입력창·글쓰기 버튼은 각자 키보드 높이를 따로 계산)
            .ignoresSafeArea(.keyboard, edges: .bottom)

            // 분할 화면 영역 조절 (설정에서 들어옴)
            if router.splitAdjusting && isSplit && router.splitActive && !router.isGallogFullScreen {
                GeometryReader { geo in
                    SplitAdjustOverlay(total: geo.size.width, ratio: shownSplitRatio(geo.size.width), change: { splitDraft = $0 }) {
                        if let splitDraft { splitRatio = splitDraft }      // 안 움직였으면 저장값 그대로 (다른 방향에서 정한 값 보존)
                        splitDraft = nil
                        router.splitAdjusting = false
                        router.mainBrowser.nudgeLayout()
                        router.detailBrowser.nudgeLayout()
                    }
                }
                .padding(.top, topGap)
                .ignoresSafeArea()
            }

            // 앱 글쓰기 화면: 디시 글쓰기 페이지 위에 덮음 (등록은 뒤의 디시 양식으로)
            NativeWriteHost(model: router.mainBrowser)
                .padding(.top, topGap)
                .ignoresSafeArea(.container, edges: writeInStatusRow)
            NativeWriteHost(model: router.detailBrowser)      // 분할 화면의 글에서 연 글쓰기·수정
                .padding(.top, topGap)
                .ignoresSafeArea(.container, edges: writeInStatusRow)

            // 계정으로 로그인하는 동안 디시 로그인 화면을 가리는 '로그인 중…' (LoginCover.swift)
            LoginCoverHost(model: router.mainBrowser)
                .padding(.top, topGap)
            LoginCoverHost(model: router.detailBrowser)      // 접은 화면에서 글을 보다가 계정을 바꾼 경우
                .padding(.top, topGap)

            // 듀오: 상단바가 오른쪽 빈 줄(안전 영역)까지 늘어난 부분을 바탕색으로 덮어 사파리처럼
            if sideColumn.width > 0 && !compactMode {
                Color(uiColor: .dcPage)
                    .frame(width: sideColumn.width, height: sideColumn.topBarBottom + 2)   // +2: 상단바 아래 회색 구분선까지 덮기
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // 한손 모드: 앱 화면 바로 위에 있는 핸들을 위아래로 끌어 높이 조절
            if compactMode {
                VStack(spacing: 0) {
                    Color.clear.frame(height: max(0, topGap - 30)).allowsHitTesting(false)
                    resizeHandle
                    Spacer(minLength: 0).allowsHitTesting(false)   // 핸들 말고는 터치를 막지 않음
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea()
            }
        }
        .background {
            GeometryReader { g in
                Color.clear
                    .onAppear { windowHeight = g.size.height; windowWidth = g.size.width; scheduleSplit() }
                    .onChangeCompat(of: g.size.height) { _, h in windowHeight = h; scheduleSplit() }
                    .onChangeCompat(of: g.size.width) { _, w in windowWidth = w; scheduleSplit() }
            }
            .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .overlay(alignment: .top) {
            if showPerfHUD && PerfHUDSettings.toggleVisible {
                PerfHUDView(webView: router.primaryBrowser.webView).padding(.top, 4)   // 상단바 위 상태바 줄 바로 아래
            }
        }
        .keepsTopStatusBar()
        .modifier(DuoStatusBarBackdrop(enabled: !compactMode))
        .animation(.spring(duration: 0.35), value: compactMode)
        .background { HingeProbe(bookFold: $bookFold).allowsHitTesting(false) }
        .onChangeCompat(of: router.sheet) { _, new in
            // 웹 화면의 키보드가 열려 있는 채로 시트가 올라오면 키보드 내려가는 동작과 시트 전환이 겹쳐 느려지므로, 시트를 띄울 때 먼저 키보드를 내림
            if new != nil { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .onChangeCompat(of: splitSetting) { _, _ in scheduleSplit() }
        .onChangeCompat(of: portraitSplitSetting) { _, _ in scheduleSplit() }
        // (높이 조절은 손가락을 바로 따라오도록 애니메이션 없이)
        .onAppear {
            StatusBarStyler.applySoon()   // 상태바(시계·배터리) 글씨: 유색 상단바면 흰색
            DarkMode.apply()              // ⋮ 메뉴에서 정한 다크모드
            compactMode = false     // 앱을 새로 켜면 항상 일반 모드로 시작 (안전장치)
            if let url = DCNotify.pendingURL { DCNotify.pendingURL = nil; router.open(url) }   // 알림을 눌러서 켠 경우
        }
        .overlay(alignment: .top) {
            if let inc = alarms.incoming {
                AlarmBanner(item: inc.item, more: inc.more, onTap: {
                    AlarmStore.shared.markRead(inc.item)
                    if inc.item.type != "G" { AlarmStore.shared.markRead(galleryID: inc.item.galleryID, postNo: inc.item.postNo) }   // 갤로그 알림은 글이 아니라서 글 읽음과 섞지 않음
                    router.open(inc.item.url)
                    closeBanner()
                }, onClose: closeBanner)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(inc.item.id)
            }
        }
        .animation(.spring(duration: 0.35), value: alarms.incoming?.item.id)
        .onChangeCompat(of: themeRaw) { _, _ in StatusBarStyler.applySoon() }          // 테마를 바꾸면 상태바 글씨 색도
        .onChangeCompat(of: systemScheme) { _, v in
            DarkMode.systemChanged(dark: v == .dark)
            StatusBarStyler.applySoon()
        }      // 다크 모드 전환 (테마 색이 바뀔 수 있음)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            StatusBarStyler.apply()
        }
        .onChangeCompat(of: alarms.incoming?.item.id) { _, newID in
            // 4초 뒤 자동으로 닫힘
            bannerTask?.cancel()
            guard newID != nil else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            bannerTask = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { closeBanner() }
            }
        }
        .task {
            if !tutorialSeen {
                iconPickAfterTutorial = true
                showTutorial = true
            }
            // 앱을 열 때 GitHub Releases 확인 (주기는 버전 정보 → 업데이트에서) — 튜토리얼을 보는 중이면 끝난 뒤에
            let r = await UpdateChecker.checkIfDue()
            while showTutorial { try? await Task.sleep(for: .milliseconds(400)) }
            if let r { availableUpdate = r }
            await showSwipeNoticeOnce()
        }
        .alert("새 컨트롤바", isPresented: $showSwipeNotice) {
            Button("실험적 기능에서 보기") {
                router.settingsAnchor = "experimental"
                router.sheet = .settings
            }
            Button("확인", role: .cancel) {}
        } message: {
            Text("모서리 버튼을 누른 채 위로 밀면 세로 바, 옆으로 밀면 가로 바가 나와요. 손을 떼면 실행돼요.\n버튼을 눌러 열어도 한 번 실행하면 다시 접혀요.")
        }
        .fullScreenCover(isPresented: $showTutorial, onDismiss: {
            if aboutAfterTutorial {
                // '시작하기'로 끝냈으면 버전 정보/업데이트 화면을 먼저 (그 화면을 닫은 뒤 아이콘 고르기)
                aboutAfterTutorial = false
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    showAboutAfterTutorial = true
                }
                return
            }
            afterTutorialIconPick()
        }) {
            TutorialView { openAbout in
                showTutorial = false
                aboutAfterTutorial = openAbout
            }
        }
        .sheet(isPresented: $showAboutAfterTutorial, onDismiss: { afterTutorialIconPick() }) {
            TutorialAboutSheet()
        }
        // 사진 보기·댓글 내용 보기: 분할/접기 전환과 상관없이 떠 있도록 화면 맨 바깥에서 붙임 (두 웹 화면 모두)
        .background {
            BrowserCovers(model: router.mainBrowser, other: router.detailBrowser)
            BrowserCovers(model: router.detailBrowser, other: router.mainBrowser)
        }
        .sheet(isPresented: $showIconPicker) {
            NavigationStack { AppIconSettingsView() }
                .sheetUnderBlueBar()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // 백그라운드에서 다시 열었을 때도 확인
            guard availableUpdate == nil else { return }
            Task { if let r = await UpdateChecker.checkIfDue() { availableUpdate = r } }
        }
        .overlay {
            if let r = availableUpdate {
                UpdateCard(release: r) { availableUpdate = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DCNotify.openURL)) { note in
            if let url = note.object as? URL { DCNotify.pendingURL = nil; router.open(url) }
        }
        .onOpenURL { url in
            // dcappios://open?url=<디시 주소>  또는  dcappios://board/ipad/123 (= m.dcinside.com/board/ipad/123)
            if let target = Self.dcURL(fromScheme: url) { router.open(target) }
        }
        .sheet(item: $router.sheet) { sheet in
            Group {
                switch sheet {
                case .library: FavoritesView()
                case .posts: SavedPostsSheet()
                case .search: SearchView()
                case .settings: SettingsView()
                case .quickWrite:
                    if let t = router.quickWriteTarget { QuickWriteSheet(target: t) }
                }
            }
            .environmentObject(router)
            .environmentObject(favorites)
            // 화면보다 낮은 시트는 iOS 26부터 유리처럼 비침 → 메뉴·검색 시트처럼 불투명한 바탕으로 (설정·저장한 글·퀵 글쓰기 포함, 하위 화면까지)
            .presentationBackgroundCompat(Color(uiColor: .systemGroupedBackground))
            .sheetUnderBlueBar()   // 파란 영역을 덮지 않고 그 아래까지만
        }
    }

    /// 한손 모드 핸들 (아이폰 홈 바처럼 얇고 긴 막대). 위아래로 끌면 비워둘 높이가 바뀜
    private var resizeHandle: some View {
        Capsule()
            .fill(exitArmed ? DCTheme.accent : Color.white.opacity(0.75))
            .frame(width: exitArmed ? 170 : 120, height: exitArmed ? 7 : 5)
            .animation(.spring(duration: 0.25), value: exitArmed)
            .frame(maxWidth: .infinity)          // 가로 전체를 잡는 영역으로
            .frame(height: 30)                   // 손가락으로 잡기 쉽게 위아래 여유
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        guard compactMode else { return }
                        let screen = max(windowHeight, 1)
                        if dragStartRatio == nil { dragStartRatio = topRatio }
                        let next = (dragStartRatio ?? topRatio) + Double(v.translation.height / screen)
                        topRatio = min(Self.maxTopRatio, max(Self.minTopRatio, next))
                        // 맨 위까지 끌어올린 채로 잠깐 버티면 한손 모드 해제
                        if next <= Self.minTopRatio {
                            if exitHoldTask == nil { armExit() }
                        } else {
                            disarmExit()
                        }
                    }
                    .onEnded { _ in
                        disarmExit()
                        dragStartRatio = nil
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
            )
    }

    /// 핸들이 맨 위에 닿음 → 잠시 뒤 해제 (그 사이 내리거나 손을 떼면 취소)
    private func armExit() {
        exitArmed = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        exitHoldTask = Task { @MainActor in
            try? await Task.sleep(for: Self.exitHoldDelay)
            guard !Task.isCancelled, compactMode else { return }
            // 다음에 켤 때 맨 위 높이로 켜지지 않도록 끌기 전 높이로 되돌림
            if let start = dragStartRatio, start > Self.minTopRatio + 0.02 { topRatio = start }
            dragStartRatio = nil
            exitArmed = false
            exitHoldTask = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            compactMode = false
        }
    }

    private func disarmExit() {
        exitHoldTask?.cancel()
        exitHoldTask = nil
        if exitArmed { exitArmed = false }
    }

}




/// 분할 화면의 오른쪽에 아직 연 글이 없을 때 안내
struct DetailPlaceholder: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject var model: WebViewModel

    var body: some View {
        if model.loadFailure == nil, model.url == nil || model.url?.scheme == "about" {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.split.2x1").font(.system(size: 40)).foregroundStyle(.tertiary)
                Text("왼쪽 목록에서 글을 누르면 여기서 열려요")
                    .font(fonts.styleFont(.subheadline)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 위쪽(상단바 띠)으로는 펼치지 않음 → 띠를 덮지 않게
            .background(Color(uiColor: .dcPage), ignoresSafeAreaEdges: .bottom)   // 다크모드에서 페이지(#272729)와 같은 색 (순검정이 튀지 않게)
        }
    }
}

extension RootView {
    /// dcappios:// 주소를 디시 주소로 바꿈. 디시 주소가 아니면 nil (다른 사이트는 열지 않음)
    /// - dcappios://open?url=https%3A%2F%2Fm.dcinside.com%2Fboard%2Fipad%2F123
    /// - dcappios://board/ipad/123  →  https://m.dcinside.com/board/ipad/123
    nonisolated static func dcURL(fromScheme url: URL) -> URL? {
        guard url.scheme?.lowercased() == "dcappios",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func isDC(_ u: URL) -> Bool {
            guard ["http", "https"].contains(u.scheme?.lowercased() ?? ""), let h = u.host?.lowercased() else { return false }
            return h == "dcinside.com" || h.hasSuffix(".dcinside.com")
        }
        if comps.host?.lowercased() == "open" {
            guard let raw = comps.queryItems?.first(where: { $0.name == "url" })?.value, let u = URL(string: raw), isDC(u) else { return nil }
            return u
        }
        var out = URLComponents()
        out.scheme = "https"
        out.host = "m.dcinside.com"
        out.path = "/" + [comps.host, comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
        out.percentEncodedQuery = comps.percentEncodedQuery
        return out.url
    }
}
