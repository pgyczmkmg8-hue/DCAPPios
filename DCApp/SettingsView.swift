import SwiftUI
import WebKit

// MARK: - 설정 탭

struct SettingsView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @AppStorage(DCTheme.storageKey, store: Profile.defaults) private var themeRaw = AppTheme.dc.rawValue
    @AppStorage(DCTheme.customHexKey, store: Profile.defaults) private var customHex = DCTheme.defaultCustomHex
    @AppStorage(DarkMode.followKey, store: Profile.defaults) private var darkFollowSystem = false
    @AppStorage(AppLock.lockKey, store: Profile.defaults) private var appLock = false
    @AppStorage(AppLock.blurKey, store: Profile.defaults) private var privacyBlur = false
    @AppStorage(AppLock.graceKey, store: Profile.defaults) private var lockGrace = 0
    @State private var lockMessage: String?
    @EnvironmentObject private var router: AppRouter
    @State private var path: [SettingsPage] = []
    @State private var showTutorial = false
    @EnvironmentObject private var favorites: FavoritesStore
    /// 튜토리얼을 '시작하기'로 끝내면 버전 정보/업데이트 화면을 연다
    @State private var aboutAfterTutorial = false
    @State private var showAboutAfterTutorial = false
    @State private var currentID: String? = CredentialStore.currentAccountID

    @AppStorage(PCWrite.key, store: Profile.defaults) private var pcWrite = PCWrite.defaultEnabled
    @AppStorage(PCWrite.autoTapKey, store: Profile.defaults) private var pcWriteAutoTap = false
    @AppStorage(DuoStatusBar.verticalKey, store: Profile.defaults) private var duoVerticalStatus = false
    /// 아이폰 듀오에서만 (판별은 DuoStatusBar.isAvailable)
    private var showsDuoStatusToggle: Bool { DuoStatusBar.isAvailable }

    @AppStorage(ControlBarItem.fanKey, store: Profile.defaults) private var fanBar = false
    @AppStorage(ControlBarItem.swipeKey, store: Profile.defaults) private var swipeBar = true
    private var experimentalOn: Int {
        [pcWrite && pcWriteAutoTap, showsDuoStatusToggle && duoVerticalStatus, fanBar, swipeBar, filters.settings.similarImages].filter { $0 }.count
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                // 실험적 기능 (맨 위): 실험 중인 기능은 모두 이 화면에 모음
                Section {
                    NavigationLink { ExperimentalSettingsView() } label: {
                        LabeledContent {
                            Text(experimentalOn > 0 ? "\(experimentalOn)개 켜짐" : "모두 꺼짐")
                        } label: {
                            Label("실험적 기능", systemImage: "flask")
                        }
                    }
                } footer: {
                    Text(showsDuoStatusToggle ? "새 컨트롤바 · 등록 버튼 자동 누르기 · 듀오 상태바 세로 · 부채꼴 컨트롤바 · 유사 이미지 차단" : "새 컨트롤바 · 등록 버튼 자동 누르기 · 부채꼴 컨트롤바 · 유사 이미지 차단")
                }

                // 계정 / 테마
                Section {
                    NavigationLink(value: SettingsPage.account) {
                        LabeledContent {
                            Text(currentID ?? "로그인 안 함")
                        } label: {
                            Label("계정", systemImage: "person.crop.circle")
                        }
                    }
                    NavigationLink {
                        ThemeSettingsView()
                    } label: {
                        let currentTheme = AppTheme(rawValue: themeRaw) ?? .dc
                        LabeledContent {
                            Text(currentTheme == .custom ? "#\(DCTheme.normalizedHex(customHex) ?? DCTheme.defaultCustomHex)" : currentTheme.name)
                        } label: {
                            Label("테마", systemImage: "paintpalette")
                        }
                    }
                    Toggle(isOn: $darkFollowSystem) {
                        Label("다크모드를 시스템에 맞추기", systemImage: "circle.lefthalf.filled")
                    }
                    .onChangeCompat(of: darkFollowSystem) { _, _ in DarkMode.followChanged() }
                    NavigationLink { ControlBarOrderView() } label: {
                        Label("컨트롤바 버튼", systemImage: "arrow.up.arrow.down")
                    }
                    NavigationLink { AppIconSettingsView() } label: {
                        Label("앱 아이콘", systemImage: "app.badge")
                    }
                }

                // 도구 / 차단 / 세부 설정
                Section {
                    NavigationLink { ToolsSettingsView() } label: {
                        Label("도구", systemImage: "wrench.and.screwdriver")
                    }
                    NavigationLink(value: SettingsPage.block) {
                        LabeledContent {
                            Text(filters.settings.enabled ? "켜짐" : "꺼짐")
                        } label: {
                            Label("차단 / 메모", systemImage: "hand.raised")
                        }
                    }
                    NavigationLink { DetailSettingsView() } label: {
                        Label("세부 설정", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink { NotificationSettingsView() } label: {
                        Label("알림", systemImage: "bell")
                    }
                } footer: {
                    Text("도구: 글쓰기 화면·댓글창·자짤 / 세부 설정: 화면 쓸기·사이트 메뉴·화면 정리")
                }

                // 보안: 앱 잠금 / 전환 화면 가리기
                Section {
                    Toggle("\(AppLock.biometryName)로 앱 잠금", isOn: $appLock)
                        .onChangeCompat(of: appLock) { _, on in
                            guard on else { lockMessage = nil; return }
                            Task {
                                // 켤 때 한 번 인증해서 되는지 확인
                                if await AppLock.verifyForEnabling() {
                                    lockMessage = nil
                                } else {
                                    appLock = false
                                    lockMessage = "인증하지 못해서 켜지 않았어요. 기기 암호가 설정돼 있어야 해요."
                                }
                            }
                        }
                    if appLock {
                        Picker("다시 잠그기까지", selection: $lockGrace) {
                            Text("바로").tag(0)
                            Text("1분").tag(1)
                            Text("3분").tag(3)
                            Text("5분").tag(5)
                            Text("10분").tag(10)
                            Text("30분").tag(30)
                        }
                    }
                    Toggle("앱 전환 화면에서 가리기", isOn: $privacyBlur)
                    NavigationLink { CoverSettingsView() } label: {
                        Label("가림막 꾸미기", systemImage: "paintbrush")
                    }
                    if let lockMessage {
                        Text(lockMessage).font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("보안")
                } footer: {
                    Text("앱 잠금을 켜면 앱을 켜거나 다른 앱에서 돌아올 때 \(AppLock.biometryName)(안 되면 기기 암호)로 잠금을 풀어야 해요. 생체인식을 취소하면 기기 암호로 풀 수 있어요. '다시 잠그기까지'를 정하면 다른 앱에 갔다가 그 시간 안에 돌아올 땐 다시 묻지 않아요(앱을 완전히 종료하면 항상 물어요). '가리기'를 켜면 앱 전환 화면(멀티태스킹)에서 내용이 흐리게 보여요.")
                }

                // 디시콘
                Section("디시콘") {
                    NavigationLink {
                        StandaloneBrowserView(startURL: DC.dccon, fallbackTitle: "디시콘 샵")
                    } label: {
                        Label("디시콘 샵", systemImage: "face.smiling")
                    }
                }

                // 백업
                Section("백업") {
                    NavigationLink { BackupView() } label: {
                        Label("설정 · 즐겨찾기 · 글 보관함 백업 / 복원", systemImage: "externaldrive")
                    }
                }

                // 앱 전용 VPN / 프록시 (AppTunnel): 켜기·상세 설정·429 자동 켜기 (버전 정보 바로 위)
                AppTunnelSettingsSection()

                // 튜토리얼 다시 보기 + 버전 정보 (맨 아래)
                Section {
                    Button { showTutorial = true } label: {
                        Label {
                            Text("튜토리얼 다시 보기").foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: "questionmark.circle")
                        }
                    }
                    NavigationLink { AboutView() } label: {
                        LabeledContent {
                            Text(AboutView.versionString)
                        } label: {
                            Label("버전 정보/업데이트 확인", systemImage: "info.circle")
                        }
                    }
                }
            }
            .navigationTitle("설정")
            .fullScreenCover(isPresented: $showTutorial, onDismiss: {
                if aboutAfterTutorial {
                    aboutAfterTutorial = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        showAboutAfterTutorial = true
                    }
                }
            }) {
                TutorialView { openAbout in
                    showTutorial = false
                    aboutAfterTutorial = openAbout
                }
            }
            .sheet(isPresented: $showAboutAfterTutorial) {
                TutorialAboutSheet()
            }
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .account: AccountSettingsView()
                case .block: BlockSettingsView()
                case .experimental: ExperimentalSettingsView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { router.sheet = nil }
                }
            }
            .onAppear {
                // ⋮ → '차단 설정 가기'로 열었으면 차단 화면으로 바로
                if router.settingsAnchor == "block" { path = [.block] }
                if router.settingsAnchor == "experimental" { path = [.experimental] }      // 새 컨트롤바 안내 → 실험적 기능
                router.settingsAnchor = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: DC.credentialsChanged)) { _ in
                currentID = CredentialStore.currentAccountID
            }
        }
    }
}

enum SettingsPage: Hashable { case account, block, experimental }

// MARK: - 계정

struct AccountSettingsView: View {
    @ObservedObject var fonts = FontStore.shared
    @EnvironmentObject private var router: AppRouter
    @AppStorage("autoLogin", store: Profile.defaults) private var autoLogin = false
    @State private var accounts: [LoginCredential] = CredentialStore.all()
    @State private var currentID: String? = CredentialStore.currentAccountID
    @State private var showAddAccount = false
    @State private var switchTarget: LoginCredential?
    @State private var styleTarget: LoginCredential?
    @ObservedObject private var accountStyles = AccountStyleStore.shared
    @State private var confirmLogout = false
    @State private var message: String?

    var body: some View {
        Form {
            // 계정 (여러 개 저장 → 눌러서 전환)
            Section {
                ForEach(accounts) { acc in
                    Button {
                        if acc.id != currentID { switchTarget = acc }
                    } label: {
                        HStack {
                            AccountIcon(id: acc.id, symbol: acc.id == currentID ? "person.crop.circle.fill" : "person.crop.circle", size: 20,
                                        fallbackColor: acc.id == currentID ? DCTheme.accent : .secondary)
                                .frame(width: 26)
                            Text(acc.id).foregroundStyle(.primary)
                            Spacer()
                            if acc.id == currentID {
                                Text("로그인 중").font(fonts.styleFont(.caption)).foregroundStyle(DCTheme.accent)
                            }
                            Button { styleTarget = acc } label: {
                                Image(systemName: "paintpalette").padding(.leading, 8).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(acc.id) 꾸미기")
                        }
                    }
                }
                .onDelete { offsets in
                    for i in offsets { CredentialStore.remove(id: accounts[i].id) }
                }
                .onMove { CredentialStore.move(from: $0, to: $1) }

                Button { showAddAccount = true } label: {
                    Label("계정 추가", systemImage: "plus.circle")
                }
                if !accounts.isEmpty {
                    Toggle("로그인 화면에서 자동 로그인", isOn: $autoLogin)
                }
                NavigationLink { AnonInfoView() } label: {
                    Label("유동 닉네임·비밀번호", systemImage: "person.fill.questionmark")
                }
                NavigationLink {
                    StandaloneBrowserView(startURL: DC.login, fallbackTitle: "로그인")
                } label: {
                    Label("로그인 페이지 직접 열기", systemImage: "person.badge.key")
                }
                Button("로그아웃", role: .destructive) { confirmLogout = true }
            } header: {
                Text("계정")
            } footer: {
                Text(accounts.isEmpty
                     ? "계정을 추가하거나, 로그인에 성공하면 저장할지 물어봐요. 비밀번호는 기기 키체인에 암호화돼요."
                     : "계정을 누르면 지금 로그인을 끝내고 그 계정으로 바로 로그인해요. 밀어서 삭제할 수 있어요. 맨 위 계정(가장 최근에 저장한 계정)이 로그인 화면에 자동으로 입력돼요.")
            }

            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("계정")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("로그아웃할까요?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("로그아웃", role: .destructive) { Task { await logout() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: DC.credentialsChanged)) { _ in
            accounts = CredentialStore.all()
            currentID = CredentialStore.currentAccountID
            if accounts.isEmpty { autoLogin = false }
        }
        .confirmationDialog(switchTarget.map { "\($0.id) 계정으로 전환할까요?" } ?? "",
                            isPresented: Binding(get: { switchTarget != nil }, set: { if !$0 { switchTarget = nil } }),
                            titleVisibility: .visible,
                            presenting: switchTarget) { acc in
            Button("전환") { router.switchAccount(acc) }
            Button("취소", role: .cancel) {}
        }
        .sheet(isPresented: $showAddAccount) { AddAccountView() }
        .sheet(item: $styleTarget) { AccountStyleEditor(accountID: $0.id) }
    }

    private func logout() async {
        await DCSession.clear(notify: true)
        message = autoLogin
            ? "로그아웃했어요. (자동 로그인이 켜져 있어서 로그인 페이지를 열면 다시 로그인돼요)"
            : "로그아웃했어요."
    }
}

// MARK: - 차단

/// 자동메모 '선택한 갤러리만'에서 고르는 갤러리 목록 (방문한 갤러리 기준)
struct AutoMemoGalleryList: View {
    @ObservedObject private var visited = VisitedStore.shared
    @State private var selected = Set(AutoMemo.selectedIDs)

    private var galleries: [Gallery] {
        var seen = Set<String>()
        return visited.items.map(\.gallery).filter { seen.insert($0.galleryID).inserted }
    }

    var body: some View {
        List {
            Section {
                ForEach(galleries) { g in
                    Toggle(g.name, isOn: Binding(
                        get: { selected.contains(g.galleryID) },
                        set: { on in
                            if on { selected.insert(g.galleryID) } else { selected.remove(g.galleryID) }
                            Profile.defaults.set(Array(selected).sorted(), forKey: AutoMemo.selectedKey)
                            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                        }))
                }
            } footer: {
                Text("방문한 적 있는 갤러리만 나와요. 여기서 고른 갤러리의 글 목록에서만 자동메모를 달아요.")
            }
        }
        .navigationTitle("갤러리 고르기")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BlockSettingsView: View {
    @ObservedObject private var filters = FilterStore.shared
    @AppStorage(AutoMemo.enabledKey, store: Profile.defaults) private var autoMemo = false
    @AppStorage(IdCode.key, store: Profile.defaults) private var showIdCode = false
    @State private var autoMemoMode = AutoMemo.mode
    @ObservedObject private var memoStore = MemoStore.shared
    @State private var confirmDeleteIDMemos = false

    var body: some View {
        Form {
            // 차단
            Section {
                Toggle("차단 기능 사용", isOn: $filters.settings.enabled)
                Picker("차단된 글·댓글·디시콘", selection: $filters.settings.display) {
                    ForEach(BlockDisplay.allCases) { Text($0.label).tag($0) }
                }
                NavigationLink { BlockedUsersView() } label: {
                    LabeledContent("차단한 유저", value: "\(filters.settings.users.count)")
                }
                NavigationLink { BlockedDcconsView() } label: {
                    LabeledContent("차단한 디시콘", value: "패키지 \(filters.settings.dcconPackages.count) · 개별 \(filters.settings.dccons.count)")
                }
                NavigationLink { BlockedImagesView() } label: {
                    LabeledContent("차단한 이미지", value: "\(filters.settings.images.count)")
                }
                NavigationLink { KeywordsView() } label: {
                    LabeledContent("차단 키워드", value: "\(filters.settings.keywords.count)")
                }
                NavigationLink { AdvancedBlockView() } label: {
                    LabeledContent("고급 차단 (유저+키워드)", value: "\(filters.settings.advancedRules.count)")
                }
                NavigationLink { MemoListView() } label: {
                    LabeledContent("유저 메모", value: "\(MemoStore.shared.memos.count)")
                }
            } header: {
                Text("차단")
            } footer: {
                Text("글 목록이나 댓글을 길게 누르면 작성자·디시콘을 바로 차단할 수 있어요. '차단됨 표시'는 그 자리에 회색 안내 칸을 남기고(탭하면 내용 보기), '완전히 숨김'은 흔적 없이 가려요.")
            }

            Section {
                Toggle("특수문자 끼워넣기 무시", isOn: $filters.settings.ignoreSymbols)
                Toggle("공백 끼워넣기 무시", isOn: $filters.settings.ignoreSpaces)
            } header: {
                Text("단어·닉네임 비교")
            } footer: {
                Text("특수문자 끼워넣기 무시를 켜면 '야미큐레' 차단이 '야$미@@큐레'처럼 특수문자를 끼운 글도 가려요.\n공백 끼워넣기 무시를 켜면 '야미큐레' 차단이 '야 미 큐 레'도 가려요. 짧은 단어는 띄어 쓴 다른 말에도 걸릴 수 있어요 (예: '시발' → '이 시 발표').")
            }

            // 고닉 식별코드 보기 (자동메모와 같이 쓸 수 없음)
            Section {
                Toggle("고닉 식별코드 보기", isOn: Binding(get: { showIdCode && !autoMemo }, set: { showIdCode = $0 }))
                    .disabled(autoMemo)
            } footer: {
                Text(autoMemo
                     ? "자동메모가 켜져 있어서 쓸 수 없어요. 자동메모를 끄면 쓸 수 있어요."
                     : "메모가 없는 고닉(로그인 계정)의 메모 자리에 식별코드(아이디)를 보여 줘요. 메모로 저장하지는 않고 보여 주기만 해요. 직접 단 메모가 있으면 그 메모가 보여요. 자동메모와는 같이 쓸 수 없어요.")
            }

            // 식별코드 메모 일괄 삭제 (자동메모가 달아 둔 '내용 = 식별코드' 메모)
            Section {
                Button(role: .destructive) { confirmDeleteIDMemos = true } label: {
                    Text("식별코드와 같은 메모 일괄 삭제 (\(memoStore.idSameAsTextMemos.count)개)")
                }
                .disabled(memoStore.idSameAsTextMemos.isEmpty)
            } footer: {
                Text("고닉(아이디) 메모 중 내용이 식별코드와 똑같은 것만 지워요. 자동메모가 달아 둔 메모예요. 직접 다른 내용으로 쓴 메모와 닉네임·IP 메모는 그대로 둬요.")
            }
            .confirmationDialog("식별코드와 같은 메모 \(memoStore.idSameAsTextMemos.count)개를 지울까요?", isPresented: $confirmDeleteIDMemos, titleVisibility: .visible) {
                Button("삭제", role: .destructive) { memoStore.removeIDSameAsText() }
                Button("취소", role: .cancel) {}
            } message: {
                Text("되돌릴 수 없어요. 자동메모가 켜져 있으면 목록을 불러올 때 다시 달릴 수 있어요.")
            }

            // 자동메모
            Section {
                Toggle("자동메모", isOn: $autoMemo)
                if autoMemo {
                    Picker("메모 범위", selection: $autoMemoMode) {
                        ForEach(AutoMemo.Mode.allCases) { m in Text(m.label).tag(m) }
                    }
                    if autoMemoMode == .selected {
                        NavigationLink("갤러리 고르기") { AutoMemoGalleryList() }
                    }
                }
            } footer: {
                Text("글 목록을 불러올 때 메모가 없는 로그인 계정(유동 제외)에 닉네임이 아닌 아이디를 자동으로 메모해요. '갤러리마다'는 본 갤러리에서만 보이는 메모로 달아요. '선택한 갤러리만'은 고른 갤러리에서만 달아요.")
            }
        }
        .onChangeCompat(of: autoMemo) { _, on in
            if on { showIdCode = false }      // 자동메모를 켜면 식별코드 보기는 저절로 꺼짐 (같이 쓸 수 없음)
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        }
        .onChangeCompat(of: showIdCode) { _, _ in NotificationCenter.default.post(name: DC.filtersChanged, object: nil) }
        .onChangeCompat(of: autoMemoMode) { _, v in
            Profile.defaults.set(v.rawValue, forKey: AutoMemo.modeKey)
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        }
        .navigationTitle("차단 / 메모")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 세부 설정 (앱 + 화면 정리)

struct DetailSettingsView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @AppStorage("fullSwipeBack", store: Profile.defaults) private var fullSwipeBack = true
    @AppStorage("swipeSensitivity", store: Profile.defaults) private var swipeSensitivity = 3.0
    @AppStorage("gallerySwipeOpensList", store: Profile.defaults) private var gallerySwipeOpensList = true
    @AppStorage("hideSiteHeader", store: Profile.defaults) private var hideSiteHeader = true
    @AppStorage("homeRankOnly", store: Profile.defaults) private var homeRankOnly = true
    @AppStorage("hideDory", store: Profile.defaults) private var hideDory = true
    @AppStorage("hideImgCommentButton", store: Profile.defaults) private var hideImgCommentButton = false
    @AppStorage("hideOriginalAttachments", store: Profile.defaults) private var hideOriginalAttachments = false
    @AppStorage("showImgNumber", store: Profile.defaults) private var showImgNumber = true
    @AppStorage("deferPostImages", store: Profile.defaults) private var deferPostImages = false
    @AppStorage(BackgroundAudio.key, store: Profile.defaults) private var mixAudio = false
    @AppStorage(ControlBarItem.autoHideKey, store: Profile.defaults) private var autoHideBar = true
    @AppStorage("barGlassTint", store: Profile.defaults) private var barGlassTint = 0.0

    private var sensitivityLabel: String {
        switch Int(swipeSensitivity) {
        case 1: "매우 둔감"
        case 2: "둔감"
        case 3: "보통"
        case 4: "민감"
        default: "매우 민감"
        }
    }

    var body: some View {
        Form {
            // 앱 아이콘 / 제스처
            Section("앱") {
                Toggle("화면을 오른쪽으로 쓸어 뒤로가기", isOn: $fullSwipeBack)
                    .onChangeCompat(of: fullSwipeBack) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                if fullSwipeBack {
                    Toggle("갤러리 목록에서 쓸면 '갤러리' 창 열기", isOn: $gallerySwipeOpensList)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("스와이프 민감도")
                            Spacer()
                            Text(sensitivityLabel).foregroundStyle(.secondary)
                        }
                        .font(fonts.styleFont(.subheadline))
                        HStack {
                            Text("둔감").font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                            Slider(value: $swipeSensitivity, in: 1...5, step: 1)
                            Text("민감").font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("사이트 상단 메뉴 숨기기", isOn: $hideSiteHeader)
                    .onChangeCompat(of: hideSiteHeader) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("홈 화면 대신 실북갤 순위 보기", isOn: $homeRankOnly)
                    .onChangeCompat(of: homeRankOnly) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("댓글돌이 댓글 숨기기", isOn: $hideDory)
                    .onChangeCompat(of: hideDory) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("본문 사진의 댓글 버튼 숨기기", isOn: $hideImgCommentButton)
                    .onChangeCompat(of: hideImgCommentButton) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("원본 첨부파일 숨기기", isOn: $hideOriginalAttachments)
                    .onChangeCompat(of: hideOriginalAttachments) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("본문 사진의 순서 번호 보기", isOn: $showImgNumber)
                    .onChangeCompat(of: showImgNumber) { _, on in
                        if on { Profile.defaults.set(Date().timeIntervalSince1970, forKey: "showImgNumberOnAt") }
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
            }

            // 본문 이미지 숨기기 (셀룰러 데이터 절약): 사진을 자동으로 받지 않고, 자리의 버튼을 누를 때 받음 (차단과 다름)
            Section {
                Toggle("본문 이미지 숨기기 (눌러서 불러오기)", isOn: $deferPostImages)
                    .onChangeCompat(of: deferPostImages) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
            } footer: {
                Text("셀룰러 데이터를 아끼려고 글 속 사진을 자동으로 받지 않아요. 사진 자리의 '이미지 불러오기'를 누르면 그때 받아요. 차단과는 달라요. 글을 새로 열면 적용돼요.")
            }

            // 배경 음악 유지하며 영상 재생: 영상을 틀어도 듣고 있던 음악이 멈추지 않음
            Section {
                Toggle("배경 음악 유지하며 영상 재생", isOn: $mixAudio)
                    .onChangeCompat(of: mixAudio) { _, on in BackgroundAudio.apply(on) }
            } footer: {
                Text("켜면 영상을 틀어도 듣고 있던 음악이 끊기지 않고 영상 소리와 함께 나요. 다만 무음 스위치를 켜 둬도 영상 소리가 나요. 끄면 iOS 기본 방식으로 돌아가요.")
            }

            // 컨트롤바 유리 진하기 (0 = 가장 투명)
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("컨트롤바 유리 진하기")
                        Spacer()
                        Text("\(Int(barGlassTint * 100))%").foregroundStyle(.secondary)
                    }
                    Slider(value: $barGlassTint, in: 0...1, step: 0.05)
                }
                Button("기본(가장 투명)으로", role: .destructive) { barGlassTint = 0 }
                    .disabled(barGlassTint == 0)
            } footer: {
                Text("0%가 가장 투명합니다. 올리면 유리 위에 밝은 막이 더해져 버튼이 또렷해져요.")
            }

            // 스크롤할 때 컨트롤바·새로고침 숨기기 (컨트롤바 버튼 화면과 같은 설정)
            Section {
                Toggle("스크롤할 때 컨트롤바·새로고침 숨기기", isOn: $autoHideBar)
                if autoHideBar { BarAutoHideStylePicker() }
            } footer: {
                Text(BarAutoHideStylePicker.footer)
            }

            // 글꼴 (시스템 기본 / 프리셋 받기 / 파일에서 가져오기)
            Section {
                FontSettingsRow()
            } footer: {
                Text("앱 전체와 디시 웹페이지의 글자 모양을 바꿔요. 기본은 시스템 글꼴이에요.")
            }

            // 글자 크기 (0 = 기본값, 되돌리기 누르면 전부 기본값)
            Section {
                FontSizeRow(title: "제목", key: "textSizeTitle", base: 17)
                FontSizeRow(title: "본문", key: "textSizeBody", base: 16)
                FontSizeRow(title: "댓글", key: "textSizeComment", base: 15)
                FontSizeRow(title: "목록", key: "textSizeList", base: 16)
                Button("기본으로 되돌리기", role: .destructive) {
                    for key in ["textSizeTitle", "textSizeBody", "textSizeComment", "textSizeList"] {
                        Profile.defaults.set(0, forKey: key)
                    }
                    NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                }
            } header: {
                Text("글자 크기")
            } footer: {
                Text("글 화면의 제목·본문·댓글과 글 목록 제목의 글자 크기입니다. 기본값은 제목 17, 본문 16, 댓글 15, 목록 16pt입니다.")
            }

            // 화면 정리
            Section {
                Toggle("실시간 베스트 알림 숨기기", isOn: $filters.settings.hideBestNotice)
                NavigationLink { HiddenElementsView() } label: {
                    LabeledContent("직접 숨긴 요소", value: "\(filters.settings.hiddenElements.count)")
                }
            } header: {
                Text("화면 정리")
            } footer: {
                Text("그래도 보이는 알림이나 배너는 컨트롤바 설정(⋮) → '요소 숨기기'를 누르고 직접 탭해서 숨길 수 있어요.")
            }

            PhotoSaveSettingsSection()
        }
        .navigationTitle("세부 설정")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 계정 추가

struct AddAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var id = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("아이디", text: $id)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("비밀번호", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text("기기 키체인에 암호화해서 저장해요. 다른 기기나 백업으로는 넘어가지 않아요.")
                }
            }
            .navigationTitle("계정 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        CredentialStore.save(LoginCredential(id: id.trimmingCharacters(in: .whitespaces),
                                                             password: password))
                        dismiss()
                    }
                    .disabled(id.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 차단한 유저

struct BlockedUsersView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @State private var kind: BlockedUser.Kind = .id
    @State private var value = ""

    var body: some View {
        List {
            Section {
                Picker("종류", selection: $kind) {
                    ForEach(BlockedUser.Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    TextField(placeholder, text: $value)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("추가") {
                        filters.addUser(kind: kind, value: value)
                        value = ""
                    }
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("직접 추가")
            } footer: {
                Text("비로그인(유동) 유저는 IP 앞 두 자리(예: 118.235)로 구분돼요. 닉네임 차단은 같은 닉네임을 쓰는 모든 사람이 가려져요.")
            }

            Section("차단 목록") {
                if filters.settings.users.isEmpty {
                    Text("차단한 유저가 없어요").foregroundStyle(.secondary)
                }
                ForEach(filters.settings.users.indices, id: \.self) { i in
                    let u = filters.settings.users[i]
                    NavigationLink {
                        BlockScopeDetail(title: u.memo.isEmpty ? u.value : u.memo,
                                         detail: "\(u.kind.label) · \(u.value)",
                                         gallery: Binding(
                                            get: { i < filters.settings.users.count ? filters.settings.users[i].gallery ?? "" : "" },
                                            set: { if i < filters.settings.users.count { filters.settings.users[i].gallery = $0.isEmpty ? nil : $0 } }),
                                         onRemove: { if i < filters.settings.users.count { filters.settings.users.remove(at: i) } })
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.memo.isEmpty ? u.value : u.memo)
                            Text("\(u.kind.label) · \(u.value) · \(GalleryScopeLabel.text(u.gallery))")
                                .font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { filters.settings.users.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("차단한 유저")
        .toolbar { EditButton() }
    }

    private var placeholder: String {
        switch kind {
        case .id: "아이디 (갤로그 주소 끝부분)"
        case .ip: "예: 118.235"
        case .nick: "닉네임"
        }
    }
}

// MARK: - 차단한 디시콘

struct BlockedDcconsView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared

    var body: some View {
        List {
            if filters.settings.dccons.isEmpty && filters.settings.dcconPackages.isEmpty {
                Text("댓글의 디시콘을 길게 눌러서 차단할 수 있어요. 패키지 전체를 한 번에 차단할 수도 있어요.")
                    .foregroundStyle(.secondary)
            }
            // 패키지 묶음 차단 (길게 누르기 → '이 디시콘 패키지 전체 차단')
            if !filters.settings.dcconPackages.isEmpty {
                Section("차단한 패키지") {
                    ForEach(filters.settings.dcconPackages) { p in
                        HStack(spacing: 12) {
                            Image(systemName: "square.stack.3d.up")
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name.isEmpty ? "패키지 \(p.pkg)" : p.name)
                                    .font(fonts.styleFont(.body))
                                Text("디시콘 \(p.keys.count)개")
                                    .font(fonts.styleFont(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { filters.settings.dcconPackages.remove(atOffsets: $0) }
                }
            }
            Section("개별 디시콘") {
                ForEach(filters.settings.dccons) { d in
                    HStack(spacing: 12) {
                        AsyncImage(url: URL(string: d.imageURL)) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Image(systemName: "face.smiling").foregroundStyle(.secondary)
                        }
                        .frame(width: 48, height: 48)
                        Text(String(d.key.prefix(16)) + "…")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { filters.settings.dccons.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("차단한 디시콘")
        .toolbar { EditButton() }
    }
}

/// 글 속 사진 차단 목록: 가리는 방식, 목록(썸네일), 빼기
struct BlockedImagesView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared

    var body: some View {
        List {
            Section {
                Picker("차단된 이미지 표시", selection: $filters.settings.imageBlockStyle) {
                    ForEach(ImageBlockStyle.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("글 속에서 차단한 사진만 여기서 고른 방식으로 가려져요. 가려진 사진을 짧게 누르면 잠깐 보이고, 길게 누르면 차단을 풀 수 있어요. 같은 사진을 다른 이름으로 다시 올려도 찾아서 가려요.\n비슷하게 생긴 사진까지 가리는 '유사 이미지 차단'은 설정 → 실험적 기능에 있어요.")
            }

            Section {
                Toggle("움짤 빠른 검사 (5프레임)", isOn: $filters.settings.sampleAnimatedImages)
            } footer: {
                Text("켜면 첫 장, ¼, ½, ¾ 지점과 마지막 장을 검사해요. 끄면 기존처럼 첫 장만 검사해요. 여러 장을 검사하면 데이터와 배터리를 더 쓸 수 있어요.")
            }

            Section {
                if filters.settings.images.isEmpty {
                    Text("차단한 이미지가 없어요. 글 속 사진을 길게 누르거나 사진 보기에서 차단할 수 있어요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(filters.settings.images) { img in
                    HStack(spacing: 12) {
                        BlockedImageThumb(urlString: img.src)
                        Text(img.hash == nil ? "같은 사진 찾기 준비 중" : "다시 올린 사진도 찾아요")
                            .font(fonts.styleFont(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    let keys = offsets.map { filters.settings.images[$0].key }
                    keys.forEach { filters.removeImage(key: $0) }
                }
            }
        }
        .navigationTitle("차단한 이미지")
        .toolbar { EditButton() }
        .task(id: filters.settings.similarImages) {
            if filters.settings.similarImages { await filters.prepareSignatures() }
        }
    }
}

/// 차단한 사진의 작은 미리보기 (디시 사진 서버는 Referer가 필요해서 직접 받음)
private struct BlockedImageThumb: View {
    let urlString: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.15)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: urlString) {
            guard image == nil, let data = await ImageBlockHash.download(urlString) else { return }
            image = UIImage(data: data)
        }
    }
}

// MARK: - 차단 키워드

struct KeywordsView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @State private var input = ""
    @State private var galleryID = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("차단할 단어 (쉼표로 여러 개)", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("추가", action: add)
                        .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                GalleryScopeRow(galleryID: $galleryID)
            } footer: {
                Text("제목·본문·댓글·닉네임에 이 단어가 들어가면 가려져요. 대소문자는 구분하지 않아요. 쉼표로 여러 단어를 넣으면 모두 들어간 글·댓글만 가려요 (예: 안녕하세요, 야미큐레). 적용 범위에서 갤러리를 고르면 그 갤러리에서만 가려요.\n특수문자·공백 끼워넣기 무시는 차단 설정의 '단어·닉네임 비교'에서 켤 수 있어요.")
            }
            Section("키워드 목록") {
                if filters.settings.keywords.isEmpty {
                    Text("차단 키워드가 없어요").foregroundStyle(.secondary)
                }
                ForEach(filters.settings.keywords.indices, id: \.self) { i in
                    let k = filters.settings.keywords[i]
                    NavigationLink {
                        BlockScopeDetail(title: k.displayText, detail: "차단 키워드",
                                         gallery: Binding(
                                            get: { i < filters.settings.keywords.count ? filters.settings.keywords[i].gallery ?? "" : "" },
                                            set: { if i < filters.settings.keywords.count { filters.settings.keywords[i].gallery = $0.isEmpty ? nil : $0 } }),
                                         onRemove: { if i < filters.settings.keywords.count { filters.settings.keywords.remove(at: i) } })
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.displayText)
                            Text((BlockMatch.terms(k.word).count >= 2 ? "모두 포함 · " : "") + GalleryScopeLabel.text(k.gallery))
                                .font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                    .onDelete { filters.settings.keywords.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("차단 키워드")
        .toolbar { EditButton() }
    }

    private func add() {
        filters.addKeyword(input, gallery: galleryID.trimmingCharacters(in: .whitespaces))
        input = ""
    }
}

// MARK: - 차단 항목 상세 (적용 범위 바꾸기)

/// 차단 목록의 항목을 눌렀을 때: 모든 갤러리 / 고른 갤러리로 바꾸기, 차단 해제
struct BlockScopeDetail: View {
    @ObservedObject var fonts = FontStore.shared
    let title: String
    let detail: String
    @Binding var gallery: String
    let onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Text(title)
                Text(detail).font(fonts.styleFont(.footnote)).foregroundStyle(.secondary)
            }
            Section {
                GalleryScopeRow(galleryID: $gallery)
            } footer: {
                Text("'모든 갤러리'면 어디서든 차단하고, 갤러리를 고르면 그 갤러리들에서만 차단해요. 여러 개를 고를 수 있어요.")
            }
            Section {
                Button("차단 해제", role: .destructive) { onRemove(); dismiss() }
            }
        }
        .navigationTitle("차단 항목")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 갤러리 범위 고르기 (차단 키워드·고급 차단)

enum GalleryScopeLabel {
    /// "모든 갤러리" / "○○ 갤러리만" / "○○ 외 2개 갤러리만"
    @MainActor static func text(_ scope: String?) -> String {
        let ids = GalleryScope.ids(scope)
        if ids.isEmpty { return "모든 갤러리" }
        let first = GalleryNames.name(ids[0])
        return ids.count == 1 ? "\(first) 갤러리만" : "\(first) 외 \(ids.count - 1)개 갤러리만"
    }
}

/// "적용 범위: 모든 갤러리 / 고른 갤러리(여러 개 가능)" 한 줄 — 누르면 즐겨찾기·방문한 갤러리에서 찾아 고름
struct GalleryScopeRow: View {
    @Binding var galleryID: String
    @EnvironmentObject private var favorites: FavoritesStore
    @ObservedObject private var visited = VisitedStore.shared
    @State private var showing = false

    private var all: [Gallery] {
        var seen = Set<String>()
        return (favorites.items + visited.items.map(\.gallery)).filter { seen.insert($0.galleryID).inserted }
    }

    var body: some View {
        Button { showing = true } label: {
            HStack {
                Text("적용 범위").foregroundStyle(.primary)
                Spacer()
                Text(GalleryScopeLabel.text(galleryID).replacingOccurrences(of: " 갤러리만", with: "")).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showing) {
            GalleryScopeSheet(galleryID: $galleryID, galleries: all)
        }
    }
}

private struct GalleryScopeSheet: View {
    @ObservedObject var fonts = FontStore.shared
    @Binding var galleryID: String
    let galleries: [Gallery]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var selected: [String] { GalleryScope.ids(galleryID) }
    private var q: String { query.trimmingCharacters(in: .whitespaces) }
    private var matches: [Gallery] {
        guard !q.isEmpty else { return galleries }
        let k = q.lowercased()
        return galleries.filter { $0.name.lowercased().contains(k) || $0.galleryID.lowercased().contains(k) }
    }
    /// 목록에 없는 (직접 입력한) 선택 갤러리
    private var extras: [String] { selected.filter { id in !galleries.contains { $0.galleryID == id } } }

    private func toggle(_ id: String) {
        var cur = selected
        if let i = cur.firstIndex(of: id) { cur.remove(at: i) } else { cur.append(id) }
        galleryID = GalleryScope.join(cur) ?? ""
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    galleryID = ""
                } label: {
                    HStack {
                        Text("모든 갤러리").foregroundStyle(.primary)
                        Spacer()
                        if selected.isEmpty { Image(systemName: "checkmark") }
                    }
                }
                if !extras.isEmpty {
                    Section("직접 입력한 갤러리") {
                        ForEach(extras, id: \.self) { id in
                            Button { toggle(id) } label: {
                                HStack {
                                    Text(id).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Section {
                    if matches.isEmpty { Text("찾는 갤러리가 없어요").foregroundStyle(.secondary) }
                    ForEach(matches) { g in
                        Button { toggle(g.galleryID) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(g.name).foregroundStyle(.primary)
                                    Text("\(g.kind.label) · \(g.galleryID)").font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selected.contains(g.galleryID) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } header: {
                    Text("즐겨찾기 · 방문한 갤러리")
                } footer: {
                    Text("여러 갤러리를 고를 수 있어요. 아무것도 고르지 않으면 모든 갤러리예요.")
                }
                if !q.isEmpty, q.range(of: "^[A-Za-z0-9_$]+$", options: .regularExpression) != nil,
                   !galleries.contains(where: { $0.galleryID == q }), !selected.contains(q) {
                    Section("직접 입력") {
                        Button("'\(q)' 갤러리 ID 추가") { toggle(q); query = "" }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "갤러리 이름이나 ID로 찾기")
            .navigationTitle("적용 범위")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
    }
}

// MARK: - 고급 차단 (특정 유저가 특정 단어를 말할 때만)

struct AdvancedBlockView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @State private var kind: BlockedUser.Kind = .ip
    @State private var value = ""
    @State private var words = ""
    @State private var galleryID = ""

    private var wordList: [String] {
        words.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        List {
            Section {
                Picker("대상", selection: $kind) {
                    ForEach(BlockedUser.Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField(kind == .ip ? "IP 앞 두 자리 (예: 117.111)" : kind == .id ? "아이디(식별코드)" : "닉네임", text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("단어 (쉼표로 묶으면 모두 들어간 것만)", text: $words)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                GalleryScopeRow(galleryID: $galleryID)
                Button("추가") {
                    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !v.isEmpty, !wordList.isEmpty else { return }
                    let g = galleryID.trimmingCharacters(in: .whitespaces)
                    filters.settings.advancedRules.append(AdvancedBlockRule(kind: kind, value: v, keywords: wordList, gallery: g.isEmpty ? nil : g))
                    value = ""; words = ""; galleryID = ""
                }
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty || wordList.isEmpty)
            } header: {
                Text("새 규칙")
            } footer: {
                Text("통신사 IP처럼 여러 사람이 같이 쓰는 대상 중 특정인만 가리고 싶을 때 써요. 그 대상이 쓴 글·댓글에 입력한 단어가 모두 들어 있을 때만 가려져요 (쉼표로 나눈 단어 전부). 단어는 대소문자를 구분하지 않아요.\n특수문자·공백 끼워넣기 무시는 차단 설정의 '단어·닉네임 비교'에서 켤 수 있어요.")
            }
            Section("규칙 목록") {
                if filters.settings.advancedRules.isEmpty {
                    Text("고급 차단 규칙이 없어요").foregroundStyle(.secondary)
                }
                ForEach(filters.settings.advancedRules.indices, id: \.self) { i in
                    let r = filters.settings.advancedRules[i]
                    NavigationLink {
                        BlockScopeDetail(title: "\(r.kind.label) \(r.value)",
                                         detail: r.wordsLabel,
                                         gallery: Binding(
                                            get: { i < filters.settings.advancedRules.count ? filters.settings.advancedRules[i].gallery ?? "" : "" },
                                            set: { if i < filters.settings.advancedRules.count { filters.settings.advancedRules[i].gallery = $0.isEmpty ? nil : $0 } }),
                                         onRemove: { if i < filters.settings.advancedRules.count { filters.settings.advancedRules.remove(at: i) } })
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(r.kind.label) \(r.value)")
                            Text(r.wordsLabel + " · " + GalleryScopeLabel.text(r.gallery))
                                .font(fonts.styleFont(.footnote)).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { filters.settings.advancedRules.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("고급 차단")
        .toolbar { EditButton() }
    }
}

// MARK: - 직접 숨긴 요소

struct HiddenElementsView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var filters = FilterStore.shared
    @State private var selector = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("CSS 선택자 (고급)", text: $selector)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button("추가") {
                        filters.addHidden(selector: selector, memo: "직접 입력")
                        selector = ""
                    }
                    .disabled(selector.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("보통은 브라우저 화면의 ⋯ → '요소 숨기기'로 탭해서 추가하는 게 편해요. 잘못 숨겼으면 여기서 지우면 다시 보여요.")
            }
            Section("숨긴 요소") {
                if filters.settings.hiddenElements.isEmpty {
                    Text("직접 숨긴 요소가 없어요").foregroundStyle(.secondary)
                }
                ForEach(filters.settings.hiddenElements) { h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.memo.isEmpty ? "(내용 없음)" : h.memo).lineLimit(1)
                        Text(h.selector).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = h.selector
                        } label: {
                            Label("복사", systemImage: "doc.on.doc")
                        }
                    }
                }
                .onDelete { filters.settings.hiddenElements.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("직접 숨긴 요소")
        .toolbar { EditButton() }
    }
}


/// 유동(비로그인)으로 쓸 때 자동으로 채울 닉네임·비밀번호 (모든 갤러리 공통 + 갤러리별)
struct AnonInfoView: View {
    @ObservedObject var fonts = FontStore.shared
    @State private var nick = AnonStore.nick
    @State private var password = AnonStore.password
    @State private var galleries = AnonStore.galleryIDs
    @State private var newID = ""
    @ObservedObject private var visited = VisitedStore.shared

    private func name(_ id: String) -> String {
        visited.items.first { $0.gallery.galleryID == id }?.gallery.name ?? id
    }

    var body: some View {
        Form {
            Section {
                TextField("닉네임 (비우면 갤러리 기본 닉네임)", text: $nick)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("비밀번호", text: $password)
            } header: {
                Text("모든 갤러리")
            } footer: {
                Text("갤러리별 설정, 마지막 사용 닉네임, 갤러리 기본 닉네임이 없을 때 공통 닉네임을 써요. 비밀번호는 이 기기 키체인에 암호화해서 보관해요.")
            }
            Section {
                ForEach(galleries, id: \.self) { g in
                    NavigationLink {
                        AnonGalleryEditView(galleryID: g, title: name(g))
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(g))
                            Text(AnonStore.galleryNick(g).isEmpty ? "닉네임 자동 선택" : "닉네임: \(AnonStore.galleryNick(g))")
                                .font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in
                    for i in idx { AnonStore.removeGallery(galleries[i]) }
                    galleries = AnonStore.galleryIDs
                    NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                }
                HStack {
                    TextField("갤러리 ID 추가 (예: stock_new)", text: $newID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("추가") {
                        let id = DCGalleryID.bare(newID.trimmingCharacters(in: .whitespaces))
                        guard !id.isEmpty else { return }
                        if !AnonStore.hasGallery(id) { AnonStore.setGallery(id, nick: "", password: "") }
                        galleries = AnonStore.galleryIDs
                        newID = ""
                    }
                    .disabled(newID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("갤러리별")
            } footer: {
                Text("여기서 지정한 닉네임을 먼저 써요. 지정하지 않으면 글이나 댓글을 등록할 때 쓴 닉네임을 갤러리별로 기억해요. 닉네임을 비워서 등록하면 갤러리 기본 닉네임으로 돌아가요.")
            }
        }
        .navigationTitle("유동 닉네임·비밀번호")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { galleries = AnonStore.galleryIDs }
        .onDisappear {
            AnonStore.nick = nick.trimmingCharacters(in: .whitespaces)
            AnonStore.password = password
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)   // 페이지 스크립트에 새 값 반영
        }
    }
}

/// 갤러리 하나의 유동 닉네임·비밀번호
struct AnonGalleryEditView: View {
    let galleryID: String
    let title: String
    @State private var nick = ""
    @State private var password = ""

    var body: some View {
        Form {
            Section {
                TextField("닉네임 (비우면 자동 선택)", text: $nick)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("비밀번호 (비우면 공통 설정)", text: $password)
            } footer: {
                Text("\(title) (\(galleryID)) 갤러리에서만 쓰는 값이에요. 닉네임을 비우면 마지막으로 쓴 닉네임이나 갤러리 기본 닉네임을 써요.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            nick = AnonStore.galleryNick(galleryID)
            password = AnonStore.galleryPassword(galleryID)
        }
        .onDisappear {
            AnonStore.setGallery(galleryID, nick: nick.trimmingCharacters(in: .whitespaces), password: password)
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        }
    }
}


/// 설정 → 컨트롤바 버튼 순서 (끌어서 바꾸기)
struct ControlBarOrderView: View {
    @ObservedObject var fonts = FontStore.shared
    @AppStorage(ControlBarItem.storageKey, store: Profile.defaults) private var raw = ""
    @AppStorage(ControlBarItem.menuInTopBarKey, store: Profile.defaults) private var menuInTopBar = true
    @AppStorage("compactTopBar", store: Profile.defaults) private var compactTopBar = true
    @AppStorage(ControlBarItem.verticalLandscapeKey, store: Profile.defaults) private var verticalInLandscape = true
    @AppStorage(ControlBarItem.autoHideKey, store: Profile.defaults) private var autoHideBar = true
    @AppStorage("sideBarOffsetY", store: Profile.defaults) private var sideBarOffsetY = 0.0
    @AppStorage(ControlBarItem.mirroredKey, store: Profile.defaults) private var mirrored = false
    @AppStorage(ControlBarItem.verticalPortraitKey, store: Profile.defaults) private var verticalInPortrait = ControlBarItem.defaultVerticalInPortrait

    private var items: [ControlBarItem] { ControlBarItem.order(from: raw) }

    var body: some View {
        List {
            Section {
                ForEach(items.filter { $0 != .menu }) { item in
                    Label(item.label, systemImage: item.icon)
                }
                .onMove { from, to in
                    var list = items.filter { $0 != .menu }
                    list.move(fromOffsets: from, toOffset: to)
                    raw = ControlBarItem.raw(from: list + [.menu])
                }
                if !menuInTopBar {
                    LabeledContent {
                        Text("맨 끝 고정").font(fonts.styleFont(.caption))
                    } label: {
                        Label(ControlBarItem.menu.label, systemImage: ControlBarItem.menu.icon)
                    }
                    .foregroundStyle(.secondary)
                    .moveDisabled(true)
                }
            } footer: {
                Text("오른쪽 손잡이(≡)를 끌어서 순서를 바꿔요. 위쪽이 가로 배치에서는 왼쪽, 세로 배치에서는 위쪽이에요. 설정 ⋮은 평소에 숨겨 두고, 막대를 밀면(가로: 오른쪽→왼쪽, 세로: 아래→위) 설정 · 차단(탭해서) · 메모하기 · 전체 검색 · 링크 공유 칸이 나와요. 반대로 밀면 원래대로 돌아와요. 글을 볼 때 나오는 댓글 새로고침 버튼은 따로 떠요.")
            }
            // 모든 기기에 적용 (가로로 쓸 때 / 세로로 쓸 때 따로)
            Section {
                Picker("가로로 쓸 때", selection: $verticalInLandscape) {
                    Text("가로").tag(false)
                    Text("세로").tag(true)
                }
                Picker("세로로 쓸 때", selection: $verticalInPortrait) {
                    Text("가로").tag(false)
                    Text("세로").tag(true)
                }
            } header: {
                Text("배치")
            } footer: {
                Text("가로: 화면 아래쪽에 가로로. 세로: 화면 오른쪽 가운데에 세로로.\n휴대폰을 가로로 쓸 때 세로 막대는 아이콘만 보여요.")
            }
            Section {
                Toggle("상단바 줄이기", isOn: $compactTopBar)
            } footer: {
                Text("일반 아이폰에서 상단바를 화면 위에 고정해요. 세로는 낮게, 가로는 상단 줄에 시계·배터리와 제목을 같이 둬요. 스크롤해도 위로 밀려 올라가지 않아요. 끄면 시스템 상단바를 써요.")
            }
            Section {
                Toggle("좌우반전", isOn: $mirrored)
            } footer: {
                Text("켜면 세로 막대·접은 버튼·새로고침 버튼이 왼쪽에 오고, 가로 막대는 왼쪽→오른쪽으로 밀면 둘째 칸, 오른쪽→왼쪽으로 밀면 접혀요.")
            }
            Section {
                Button("세로 막대 위치 가운데로") { sideBarOffsetY = 0 }
                    .disabled(sideBarOffsetY == 0)
            } footer: {
                Text("세로 막대는 1초 꾹 누른 뒤 위아래로 끌어서 옮길 수 있어요. 옮긴 위치는 저장돼요.")
            }
            Section {
                Toggle("스크롤할 때 숨기기", isOn: $autoHideBar)
                if autoHideBar { BarAutoHideStylePicker() }
            } footer: {
                Text(BarAutoHideStylePicker.footer)
            }
            Section {
                Toggle("⋮ 메뉴를 상단바 오른쪽에 두기", isOn: $menuInTopBar)
            } footer: {
                Text("켜면 ⋮ 메뉴가 상단바 오른쪽 위에 나오고 컨트롤바에서는 빠져요. (글쓰기 화면에서는 상단바 왼쪽)")
            }
            Section {
                Button("기본 순서로") { raw = "" }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("컨트롤바 버튼")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 도구 (글쓰기 · 댓글 · 자짤)

struct ToolsSettingsView: View {
    @AppStorage(PCWrite.key, store: Profile.defaults) private var pcWrite = PCWrite.defaultEnabled
    @ObservedObject private var autoImages = AutoImageStore.shared
    @AppStorage("dockComment", store: Profile.defaults) private var dockComment = true
    @AppStorage("nativeComment", store: Profile.defaults) private var nativeComment = true
    @AppStorage("splitView", store: Profile.defaults) private var splitView = true
    @AppStorage("splitViewPortrait", store: Profile.defaults) private var portraitSplit = true
    @EnvironmentObject private var router: AppRouter
    @State private var showSplitWaiting = false
    /// 세로로도 나눌 수 있는 기기 (아이패드·듀오)
    private var canSplitPortrait: Bool {
        let s = UIScreen.main.bounds.size
        return min(s.width, s.height) >= 600 || BrowserView.isDuoSizedScreen || UIDevice.current.userInterfaceIdiom == .pad
    }
    /// 가로로 넓어질 수 있는 기기 (분할 화면은 폭 900pt 이상 가로에서만)
    private var canSplit: Bool {
        let s = UIScreen.main.bounds.size
        return max(s.width, s.height) >= 900 || BrowserView.isDuoSizedScreen || UIDevice.current.userInterfaceIdiom == .pad
    }
    @AppStorage(WebViewModel.nativeWriteKey, store: Profile.defaults) private var nativeWrite = true
    @AppStorage(WriteImageSize.key, store: Profile.defaults) private var imageSize = WriteImageSize.original.rawValue

    var body: some View {
        Form {
            // 글쓰기
            Section {
                Toggle(isOn: $pcWrite) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PC 글쓰기")
                        Text("새 글을 쓸 때 PC 양식을 사용해요. 끄면 모바일 양식을 사용해요.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("글쓰기 화면", selection: $nativeWrite) {
                    Text("앱 글쓰기").tag(true)
                    Text("디시 원래 화면").tag(false)
                }
                if nativeWrite {
                    Picker("사진 크기", selection: $imageSize) {
                        ForEach(WriteImageSize.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }
            } header: {
                Text("글쓰기")
            } footer: {
                Text(nativeWrite
                     ? "앱이 만든 글쓰기 화면으로 써요. 사진·자짤·디시콘·동영상·유튜브·투표와 글자 꾸미기(굵게·기울임·크기·색)를 쓸 수 있고, 등록은 디시 글쓰기 페이지로 그대로 보내져요. 키보드 위 도구줄 맨 오른쪽 나침반 버튼을 누르면 디시 원래 화면으로 바꿔서 쓸 수 있어요.\n사진 크기는 디시 '이미지 크기 일괄 설정'과 같아요. 원본 크기를 고르면 사진을 줄이지 않고 올려요. 가로 크기보다 작은 사진은 그대로 올라가요."
                     : "디시 글쓰기 화면을 그대로 써요. 사진 크기는 디시 글쓰기 화면의 설정(톱니) 버튼에서 바꿀 수 있어요.")
            }

            // 댓글
            Section {
                Toggle("앱 댓글 입력창", isOn: $nativeComment)
                    .onChangeCompat(of: nativeComment) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
                Toggle("댓글창을 키보드 위에 붙이기", isOn: $dockComment)
                    .onChangeCompat(of: dockComment) { _, _ in
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    }
            } header: {
                Text("댓글")
            } footer: {
                Text("앱 댓글 입력창을 켜면 댓글 칸이나 대댓글을 눌렀을 때 앱이 만든 입력창이 키보드 위에 떠요(유동 닉네임·비밀번호·코드, 디시콘 포함). 등록은 디시 댓글 양식으로 그대로 보내져요. 끄면 디시 원래 댓글 칸을 써요. 아래 '키보드 위에 붙이기'는 앱 댓글 입력창을 끈 경우에만 쓰여요.\n댓글 입력칸을 누르면 닉네임·비밀번호·코드·디시콘 버튼이 있는 댓글창 전체가 키보드 바로 위로 올라와요. 댓글창 바깥을 누르면 원래 자리로 돌아가요.")
            }

            // 분할 화면
            Section {
                Toggle("가로 분할 화면", isOn: $splitView)
                if canSplitPortrait {
                    Toggle("세로 분할 화면", isOn: $portraitSplit)
                }
                if canSplit {
                    Button {
                        router.splitAdjusting = true
                        if router.splitActive { router.sheet = nil } else { showSplitWaiting = true }
                    } label: {
                        Label("분할화면 영역 조절하기", systemImage: "rectangle.split.2x1")
                    }
                    .disabled(!splitView && !(canSplitPortrait && portraitSplit))
                    .alert("지금은 한 화면이에요", isPresented: $showSplitWaiting) {
                        Button("확인") { router.sheet = nil }
                        Button("취소", role: .cancel) { router.splitAdjusting = false }
                    } message: {
                        Text("기기를 펼치거나 돌려 분할 화면이 되면 조절 막대가 나와요.")
                    }
                }
            } header: {
                Text("화면")
            } footer: {
                Text("아이패드·듀오 펼침처럼 넓은 화면에서 왼쪽에 글 목록, 오른쪽에 글을 나란히 보여요. 목록에서 글을 누르면 오른쪽에서 열려요. 가로일 때와 세로일 때를 따로 켜고 끌 수 있고, 접은 화면과 일반 아이폰 세로에서는 나누지 않아요.")
            }

            // 자짤
            Section {
                NavigationLink { AutoImageSettingsView() } label: {
                    LabeledContent {
                        Text(autoImages.settings.enabled ? "\(autoImages.settings.images.count)장 · 켜짐" : "꺼짐")
                    } label: {
                        Label("자짤", systemImage: "photo.on.rectangle")
                    }
                }
            } header: {
                Text("자짤")
            } footer: {
                Text("글쓰기 화면에 미리 등록한 사진을 자동으로 첨부해요.")
            }

            // 꼬릿말
            Section {
                NavigationLink { FooterSettingsView() } label: {
                    LabeledContent {
                        Text(FooterStore.enabled ? "\(FooterStore.shared.rules.count)개 · 켜짐" : "꺼짐")
                    } label: {
                        Label("꼬릿말", systemImage: "text.append")
                    }
                }
            } header: {
                Text("꼬릿말")
            } footer: {
                Text("글 맨 아래에 '-내용' 한 줄을 회색 12px로 붙여요. 계정(유동 포함)·갤러리마다 따로 정할 수 있어요.")
            }
        }
        .navigationTitle("도구")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 글자 크기 한 줄 (스테퍼). 0이면 기본값(base)을 쓰고, 기본값과 같게 고치면 0으로 저장
private struct FontSizeRow: View {
    let title: String
    let base: Int
    @AppStorage private var stored: Int

    init(title: String, key: String, base: Int) {
        self.title = title
        self.base = base
        _stored = AppStorage(wrappedValue: 0, key)
    }

    var body: some View {
        let current = stored == 0 ? base : stored
        Stepper(value: Binding(get: { current }, set: { stored = $0 == base ? 0 : $0 }), in: 10...28) {
            LabeledContent(title, value: "\(current)pt")
        }
        .onChangeCompat(of: stored) { _, _ in
            NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        }
    }
}

/// 컨트롤바 숨기는 방식 선택 (스크롤하는 동안만 / 내리면 숨기고 올리면 표시)
struct BarAutoHideStylePicker: View {
    @AppStorage(ControlBarItem.autoHideStyleKey, store: Profile.defaults) private var style = ControlBarItem.autoHideStyleScrolling
    static let footer = "스크롤하는 동안만: 스크롤하는 동안 화면 밖(가로 막대는 아래, 세로 막대는 오른쪽)으로 들어갔다가 멈추면 다시 나와요. 내리면 숨기고 올리면 표시: 아래로 스크롤하면 숨기고 멈춰도 그대로 두고, 위로 스크롤하면 다시 나와요. 댓글 영역에 닿으면 다시 나와요. 끄면 항상 보여요."
    var body: some View {
        Picker("숨기는 방식", selection: $style) {
            Text("스크롤하는 동안만").tag(ControlBarItem.autoHideStyleScrolling)
            Text("내리면 숨기고 올리면 표시").tag(ControlBarItem.autoHideStyleDirection)
        }
    }
}

/// 테마 색상 선택 (기본 프리셋 + 6자리 16진법 코드 직접 지정)
struct ThemeSettingsView: View {
    @AppStorage(DCTheme.storageKey, store: Profile.defaults) private var themeRaw = AppTheme.dc.rawValue
    @AppStorage(DCTheme.customHexKey, store: Profile.defaults) private var customHex = DCTheme.defaultCustomHex
    @ObservedObject var fonts = FontStore.shared
    @State private var hexInput = ""
    @State private var invalidHex = false

    private var previewColor: Color {
        if let norm = DCTheme.normalizedHex(hexInput), let ui = DCTheme.color(fromHex: norm) {
            return Color(uiColor: ui)
        }
        return Color(uiColor: DCTheme.customColor)
    }

    var body: some View {
        Form {
            Section("기본 프리셋") {
                ForEach(AppTheme.allCases.filter { $0 != .custom }) { t in
                    Button {
                        themeRaw = t.rawValue
                        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                    } label: {
                        HStack {
                            Image(systemName: "circle.fill")
                                .foregroundStyle(Color(uiColor: t.bar))
                            Text(t.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if themeRaw == t.rawValue {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(DCTheme.accent)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    themeRaw = AppTheme.custom.rawValue
                    NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
                } label: {
                    HStack {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(Color(uiColor: DCTheme.customColor))
                        Text(AppTheme.custom.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if themeRaw == AppTheme.custom.rawValue {
                            Image(systemName: "checkmark")
                                .foregroundStyle(DCTheme.accent)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Circle()
                        .fill(previewColor)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1))
                    Text("#")
                        .foregroundStyle(.secondary)
                    TextField("3B4890", text: $hexInput)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onSubmit { applyHex() }
                    Button("적용") { applyHex() }
                        .buttonStyle(.borderedProminent)
                        .tint(previewColor)
                }
            } header: {
                Text("직접 지정 (6자리 16진법)")
            } footer: {
                if invalidHex {
                    Text("6자리 16진법 코드(0-9, A-F)만 입력할 수 있어요. 예: 3B4890")
                        .foregroundStyle(.red)
                } else {
                    Text("예: 3B4890, FF5A5F, 03C75A (# 없이 6자리 입력)")
                }
            }
        }
        .navigationTitle("테마")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hexInput = DCTheme.normalizedHex(customHex) ?? DCTheme.defaultCustomHex
        }
    }

    private func applyHex() {
        guard let norm = DCTheme.normalizedHex(hexInput) else {
            invalidHex = true
            return
        }
        invalidHex = false
        hexInput = norm
        customHex = norm
        themeRaw = AppTheme.custom.rawValue
        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
    }
}

/// 설정 → 실험적 기능. 저장하는 키·기본값은 예전 그대로이고 자리만 모음
struct ExperimentalSettingsView: View {
    @AppStorage(PCWrite.key, store: Profile.defaults) private var pcWrite = PCWrite.defaultEnabled
    @AppStorage(PCWrite.autoTapKey, store: Profile.defaults) private var pcWriteAutoTap = false
    @AppStorage(DuoStatusBar.verticalKey, store: Profile.defaults) private var duoVerticalStatus = false
    @ObservedObject private var filters = FilterStore.shared
    @AppStorage(ControlBarItem.fanKey, store: Profile.defaults) private var fanBar = false

    @AppStorage(ControlBarItem.swipeKey, store: Profile.defaults) private var swipeBar = true
    @AppStorage(ButtonLift.movableKey, store: Profile.defaults) private var movableButton = false
    @State private var barLogCopied = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $swipeBar) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("새 컨트롤바 (스와이프 확장)")
                            Text("끄면 이전 컨트롤바 방식을 사용합니다").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "square.grid.2x2")
                    }
                }
                if swipeBar {
                    NavigationLink { FanBarSettingsView() } label: {
                        Label("항목 순서", systemImage: "arrow.up.arrow.down")
                    }
                }
            } footer: {
                Text("모서리 버튼을 누른 채 위로 밀면 세로 바, 옆으로 밀면 가로 바. 한 번 실행하면 다시 버튼 하나로 접혀요." + "\n부채꼴 컨트롤바와는 하나만 켤 수 있어요.")
            }

            if pcWrite {
                Section {
                    Toggle(isOn: $pcWriteAutoTap) {
                        Text("등록 버튼 자동 누르기 (실험)")
                    }
                } footer: {
                    Text("PC 글쓰기에서 마지막 등록 버튼을 자동으로 눌러요. 기기와 iOS 버전에 따라 동작하지 않거나 등록이 거절될 수 있어요.")
                }
            }

            if DuoStatusBar.isAvailable {      // 아이폰 듀오에서만
                Section {
                    Toggle(isOn: $duoVerticalStatus) {
                        Label("듀오 상태바 세로", systemImage: "rectangle.leadingthird.inset.filled")
                    }
                } footer: {
                    Text("켜면 시계·배터리·신호를 옆에 세로로 표시해요. 기본은 상단 가로")
                }
            }

            Section {
                Toggle(isOn: $fanBar) {
                    Label("부채꼴 컨트롤바", systemImage: "circle.grid.cross")
                }
                NavigationLink { FanBarSettingsView() } label: {
                    Label("부채꼴 컨트롤바 항목 순서", systemImage: "arrow.up.arrow.down")
                }
            } footer: {
                Text("모서리 버튼을 누르면 부채꼴이 펼쳐지고, 누른 채 칸 쪽으로 당겼다 떼면 바로 실행돼요. 위 끝·아래 끝 바깥에 손가락을 대고 있거나 당긴 채 첫 칸에서 끝 칸까지 빠르게 훑으면 다른 묶음으로 넘어가요.\n새 컨트롤바와는 하나만 켤 수 있어요.")
            }

            if swipeBar || fanBar {
                Section {
                    Toggle(isOn: $movableButton) {
                        Label("버튼 위치 옮기기", systemImage: "arrow.up.and.down.circle")
                    }
                } footer: {
                    Text("켜면 모서리 버튼을 꾹 눌러 위아래로 옮길 수 있어요. 이때는 꾹 누른 뒤 당겨서 항목을 고를 수 없으니, 자리를 옮긴 뒤에는 꺼 두세요. 끄면 옮긴 자리는 그대로 남아요.")
                }
                Section {
                    Button(barLogCopied ? "진단을 복사했어요" : "컨트롤바 진단 복사") {
                        UIPasteboard.general.string = ControlBarLog.report
                        barLogCopied = true
                    }
                } footer: {
                    Text("컨트롤바가 눌리지 않거나 바로 닫히면, 그렇게 해 본 직후에 눌러 붙여 넣어 주세요. 터치 좌표와 컨트롤바 설정만 담겨요.")
                }
            }

            Section {
                Toggle("유사 이미지 차단 (인물 중심)", isOn: $filters.settings.similarImages)
                if filters.settings.similarImages {
                    Picker("민감도", selection: $filters.settings.similarLevel) {
                        ForEach(SimilarImageLevel.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("비교할 준비가 된 차단 사진", value: "\(filters.signatureReadyCount) / \(filters.settings.images.count)")
                    if !filters.settings.similarAllowed.isEmpty {
                        Button("차단을 풀어 둔 사진 \(filters.settings.similarAllowed.count)장 다시 비교하기") {
                            filters.settings.similarAllowed = []
                        }
                    }
                }
            } footer: {
                Text("차단한 사진과 얼굴이나 구도가 비슷한 본문·댓글 사진도 가려요. 자르거나 뒤집거나 글자를 넣은 사진을 찾는 데 알맞고, 사람을 알아보는 기능이 아니라서 같은 사람의 다른 사진은 놓치거나 남의 사진을 가릴 수 있어요. 차단한 사진이 많거나 '느슨'일수록 잘못 가리는 일이 늘어요. 잘못 가린 사진은 길게 눌러 '이미지 차단 해제'를 하면 다시 가리지 않아요. 비교는 기기 안에서만 하고, 사진을 받아 분석하느라 데이터와 배터리를 더 써요.")
            }

            machuplugin001SettingsSection()
        }
        .navigationTitle("실험적 기능")
        // 두 바는 하나만: 켠 쪽이 남음. 예전에 둘 다 켜 둔 경우는 지금 보이던 부채꼴을 남김
        .onAppear { if fanBar { swipeBar = false } }
        .onChangeCompat(of: fanBar) { _, on in if on { swipeBar = false } }
        .onChangeCompat(of: swipeBar) { _, on in if on { fanBar = false } }
        .task(id: filters.settings.similarImages) {
            if filters.settings.similarImages { await filters.prepareSignatures() }
        }
    }
}

/// 설정 → 실험적 기능 → 부채꼴 컨트롤바 항목 순서 (새 컨트롤바도 같은 순서를 씀, 일반 컨트롤바 순서와 별개)
struct FanBarSettingsView: View {
    @AppStorage(FanOrder.key, store: Profile.defaults) private var orderRaw = ""

    var body: some View {
        List {
            Section {
                ForEach(FanOrder.order(from: orderRaw)) { item in
                    Label(item.title, systemImage: item.icon)
                }
                .onMove { from, to in
                    var list = FanOrder.order(from: orderRaw)
                    list.move(fromOffsets: from, toOffset: to)
                    orderRaw = list.map(\.rawValue).joined(separator: ",")
                }
            } header: {
                Text("항목 순서")
            } footer: {
                Text("위에서부터 여섯 칸이 처음 펼쳐지는 자리예요. 오른쪽 손잡이를 끌어 옮기세요. 일반 컨트롤바 순서는 바뀌지 않아요.")
            }
            Section {
                Button("기본 순서로") { orderRaw = "" }.disabled(orderRaw.isEmpty)
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("항목 순서")
    }
}

// MARK: - 알림 설정

struct NotificationSettingsView: View {
    @ObservedObject var fonts = FontStore.shared
    @AppStorage(AlarmStore.bannerKey, store: Profile.defaults) private var alarmBanner = true
    @AppStorage(AlarmStore.listRefreshKey, store: Profile.defaults) private var alarmListRefresh = true
    @AppStorage(DCNotify.enabledKey, store: Profile.defaults) private var notifyEnabled = false
    @AppStorage(DCNotify.intervalKey, store: Profile.defaults) private var notifyInterval = 15
    @State private var notifyResult: String?
    @State private var notifyChecking = false

    private func runNotifyCheck() async {
        notifyChecking = true
        notifyResult = await DCNotify.check()
        notifyChecking = false
    }

    var body: some View {
        Form {
                // 디시 알림 (앱 안)
                Section {
                    Toggle("앱 사용 중 알림 배너 띄우기", isOn: $alarmBanner)
                    Toggle("알림 온 글을 목록에서 바로 갱신·강조", isOn: $alarmListRefresh)
                } header: {
                    Text("앱 사용 중")
                } footer: {
                    Text("내 글·댓글에 새 댓글이 달리면 화면 위에 배너로 잠깐 보여 줘요. 누르면 그 글로 가요. 받은 알림은 하단 바 '갤러리' → '알림' 탭에 쌓여요.\n\n'목록에서 바로 갱신·강조'를 켜면, 글 목록이나 분할 화면을 보는 중에 새 알림이 오고 그 글이 목록에 있을 때 댓글 수를 새로 받고 잠깐 강조해요. 보던 위치와 검색·말머리는 그대로예요.")
                }

                // 알림 (백그라운드에서 디시 알림 확인 → iOS 알림) — DCNotify.featureAvailable이 false면 숨김
                if DCNotify.featureAvailable {
                Section {
                    Toggle("디시 알림 받기", isOn: $notifyEnabled)
                        .onChangeCompat(of: notifyEnabled) { _, on in
                            guard on else { DCNotify.settingsChanged(); notifyResult = nil; return }
                            Task {
                                if await DCNotify.requestPermission() {
                                    DCNotify.settingsChanged()
                                    await runNotifyCheck()
                                } else {
                                    notifyEnabled = false
                                    notifyResult = "설정 앱 → DCAPP → 알림에서 허용해주세요"
                                }
                            }
                        }
                    Picker("알림 확인 간격", selection: $notifyInterval) {
                        ForEach(DCNotify.intervals, id: \.self) { Text("\($0)분").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!notifyEnabled)
                    .onChangeCompat(of: notifyInterval) { _, _ in DCNotify.settingsChanged() }
                    if notifyEnabled {
                        Button {
                            Task { await runNotifyCheck() }
                        } label: {
                            HStack {
                                Text("지금 확인해보기")
                                if notifyChecking { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(notifyChecking)
                    }
                    if let notifyResult {
                        Text(notifyResult).font(fonts.styleFont(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } header: {
                    Text("알림 확인 간격")
                } footer: {
                    Text("앱을 보는 동안에는 50초마다 PC 화면에서 확인하고, 알림을 켜면 고른 간격마다 모바일 웹에서도 확인해요.\n\n앱을 껐을 때 알림이 안 오는 이유: 카톡처럼 바로 알려주는 알림(푸시)은 Apple의 알림 서버(APNs)를 거쳐야 하는데, 이 서버는 유료 Apple 개발자 계정이 있어야 쓸 수 있어요. 이 앱은 그 계정이 없어서, 새 알림이 왔는지 앱이 직접 확인하러 가는 방식이에요.\n\n그래서 앱을 위로 쓸어 완전히 끄면 알림을 받을 수 없어요. 홈 화면으로만 나간 상태에서도 언제 확인할지는 iOS가 정해서, 고른 간격보다 수십 분~몇 시간 늦거나 아예 건너뛸 수 있어요. 로그인한 상태에서만 동작해요.")
                }
                }
        }
        .navigationTitle("알림")
        .navigationBarTitleDisplayMode(.inline)
    }
}
