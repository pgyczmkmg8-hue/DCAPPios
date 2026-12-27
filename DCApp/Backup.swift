import SwiftUI
import UniformTypeIdentifiers

/// 백업 파일 내용 (JSON). 계정 비밀번호는 보안상 넣지 않아요.
struct BackupFile: Codable {
    var version = 1
    var createdAt: Date
    var favorites: [Gallery]
    var filters: FilterSettings
    var savedPosts: [SavedPost]
    var folders: [PostFolder]
    var archives: [String: Data]?          // 보관한 글 본문 사본 (파일 이름 → 내용)
    var drafts: [Draft]
    var autoImages: AutoImageSettings
    var autoImageFiles: [String: Data]?    // 자짤 사진 (파일 이름 → 내용)
    var prefs: [String: Bool]
    var stringPrefs: [String: String]? = nil     // 테마 등 (예전 백업에는 없음)
    var memos: [UserMemo]? = nil                 // 유저 메모 (예전 백업에는 없음)
    var recentSearches: [String]
    var visited: [VisitedGallery]? = nil
    var settings: Data? = nil                    // 그 밖의 설정 (property list, 예전 백업에는 없음)
    var readPosts: [ReadPost]? = nil
    var draftImages: [String: Data]? = nil       // 임시저장 글의 사진 (파일 이름 → 내용, 예전 백업에는 없음)
    var accountStyles: [String: [String: String]]? = nil     // 계정별 색·사진 (예전 백업에는 없음)
    var accountIcons: [String: Data]? = nil
}

@MainActor
enum BackupManager {
    /// 앱 설정 스위치들 (UserDefaults)
    static let prefKeys = ["autoLogin", "dockComment", "fullSwipeBack", "hideSiteHeader", "homeRankOnly", "showFloatingBar", "adBlock", "hideDory", "alarmBanner", "appLockEnabled", "privacyBlur", "menuInTopBar", "nativeComment", "splitView", "splitViewPortrait", "compactTopBar", "showIdCode", "controlBarVerticalLandscape", "controlBarVerticalPortrait", "controlBarAutoHide", "controlBarCollapsed", "controlBarMirrored", "duoStatusBarHorizontal", "duoStatusBarVertical", "pcWriteExperiment", "appTunnelBarButton", "controlBarFan", "controlBarSwipe", "swipeBarVertical", "controlBarButtonMove"]
    /// 문자열 설정들 (UserDefaults)
    static let stringPrefKeys = ["appTheme", "controlBarOrder", "controlBarAutoHideStyle", "controlBarFanOrder"]

    /// 그 밖의 설정 (숫자·문자·목록 등). `settings`에 한 덩어리로 담음. 로그인 정보·비밀번호는 넣지 않음
    static let settingKeys = [
        // 화면·글꼴·다크모드
        "textSizeTitle", "textSizeBody", "textSizeComment", "textSizeList", "selectedFontID",
        "darkMode", "darkModeFollowSystem", "appThemeCustomHex", "barGlassTint", "compactTopRatio", "sideBarOffsetY", "splitListRatio", "controlBarButtonLift",
        // 읽기·조작
        "swipeSensitivity", "gallerySwipeOpensList", "showImgNumber", "showImgNumberOnAt", "hideImgCommentButton",
        "deferPostImages", "mixAudioWithOthers", "gallerySearchType",
        // 글쓰기
        "nativeWrite", "bgPost", "writeImageSize", "footerEnabled", "footerRules", "anonNick", "anonNickByGallery",
        "dcconTabOrder", "dcconTabHidden", "dcconFavoriteFolders", "recentDccon", "commentDrafts",
        // 메모·알림·잠금·저장·업데이트
        "autoMemo", "autoMemoMode", "autoMemoAllGalleries", "autoMemoGalleries",
        "notifyEnabled", "notifyIntervalMinutes", "appLockGraceMinutes", "photoSaveAskAlbum",
        "installerApp", "updateAutoCheck", "updateCheckFrequency",
    ]

    private static func packSettings() -> Data? {
        var dict: [String: Any] = [:]
        for k in settingKeys { if let v = Profile.defaults.object(forKey: k) { dict[k] = v } }
        return try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    private static func unpackSettings(_ data: Data) {
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return }
        for k in settingKeys { if let v = dict[k] { Profile.defaults.set(v, forKey: k) } }
        // 켤 때 한 번만 읽는 저장소는 바로 다시 맞춤
        if let d = dict["footerRules"] as? Data, let rules = try? JSONDecoder().decode([FooterRule].self, from: d) {
            FooterStore.shared.rules = rules
        }
        if let id = dict["selectedFontID"] as? String { FontStore.shared.select(id) }   // 받아 둔 글꼴일 때만 바뀜
        DarkMode.apply()
        NotificationCenter.default.post(name: DcconOrderStore.changed, object: nil)
    }

    static func makeBackup(favorites: FavoritesStore, includeArchives: Bool, includeImages: Bool) throws -> URL {
        let posts = SavedPostStore.shared
        let auto = AutoImageStore.shared

        var archives: [String: Data]?
        if includeArchives {
            var dict: [String: Data] = [:]
            for p in posts.posts {
                if let f = p.archiveFile, let d = try? Data(contentsOf: posts.archiveDir.appendingPathComponent(f)) {
                    dict[f] = d
                }
            }
            archives = dict
        }

        var images: [String: Data]?
        if includeImages {
            var dict: [String: Data] = [:]
            for img in auto.settings.images {
                if let d = try? Data(contentsOf: auto.fileURL(img)) { dict[img.filename] = d }
            }
            images = dict
        }

        var draftImages: [String: Data] = [:]
        for name in DraftStore.shared.drafts.flatMap({ $0.parts ?? [] }).flatMap({ [$0.file, $0.origFile].compactMap { $0 } })
        where draftImages[name] == nil {
            draftImages[name] = DraftImageStore.load(name)
        }

        let accountStyles = Profile.defaults.dictionary(forKey: AccountStyleStore.key) as? [String: [String: String]] ?? [:]
        var accountIcons: [String: Data] = [:]
        for name in accountStyles.values.compactMap({ $0["image"].flatMap(safeFileName) }) {
            accountIcons[name] = try? Data(contentsOf: AccountStyleStore.shared.folder.appendingPathComponent(name))
        }

        var prefs: [String: Bool] = [:]
        for k in prefKeys {
            if let v = Profile.defaults.object(forKey: k) as? Bool { prefs[k] = v }
        }

        let backup = BackupFile(
            createdAt: Date(),
            favorites: favorites.items,
            filters: FilterStore.shared.settings,
            savedPosts: posts.posts,
            folders: posts.folders,
            archives: archives,
            drafts: DraftStore.shared.drafts,
            autoImages: auto.settings,
            autoImageFiles: images,
            prefs: prefs,
            stringPrefs: Dictionary(uniqueKeysWithValues: stringPrefKeys.compactMap { k in
                Profile.defaults.string(forKey: k).map { (k, $0) }
            }),
            memos: MemoStore.shared.memos,
            recentSearches: Profile.defaults.stringArray(forKey: "recentSearches") ?? [],
            visited: VisitedStore.shared.items,
            settings: packSettings(),
            readPosts: ReadPostStore.shared.items,
            draftImages: draftImages,
            accountStyles: accountStyles,
            accountIcons: accountIcons
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)

        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DCApp-백업-\(f.string(from: Date())).json")
        try data.write(to: url)
        return url
    }

    static func read(_ url: URL) throws -> BackupFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupFile.self, from: data)
    }

    /// 백업 파일에 적힌 파일 이름을 폴더 안의 이름 하나로만 받음 ("../x"처럼 경로가 섞인 이름으로 폴더 밖에 쓰거나 지우는 것 방지).
    /// 앱이 만든 이름(UUID.확장자)은 그대로 통과하고, 비었거나 "."·".." 같은 쓸 수 없는 이름은 nil
    nonisolated static func safeFileName(_ name: String) -> String? {
        let last = (name as NSString).lastPathComponent
        guard !last.isEmpty, last != ".", last != "..", last != "/", !last.contains("\0") else { return nil }
        return last
    }

    /// 백업 내용으로 지금 데이터를 바꿈 (계정 목록은 건드리지 않음)
    /// 돌려주는 값: 파일에 없거나 저장하지 못해 빠진 임시저장 사진 수
    @discardableResult
    static func restore(_ b: BackupFile, favorites: FavoritesStore) -> Int {
        favorites.replaceAll(b.favorites)
        FilterStore.shared.settings = b.filters

        let posts = SavedPostStore.shared
        if let archives = b.archives {
            for (name, data) in archives {
                guard let safe = safeFileName(name) else { continue }
                try? data.write(to: posts.archiveDir.appendingPathComponent(safe))
            }
        }
        // 글 목록에 적힌 사본 파일 이름도 같은 규칙으로 (나중에 읽거나 지울 때 폴더 밖을 가리키지 않게)
        let restoredPosts = b.savedPosts.map { p -> SavedPost in
            var p = p
            p.archiveFile = p.archiveFile.flatMap(safeFileName)
            return p
        }
        posts.replaceAll(posts: restoredPosts, folders: b.folders)

        // 사진 파일을 먼저 쓰고 글 목록을 바꿈 (목록을 먼저 바꾸면 안 쓰는 파일로 보고 지움)
        var missingImages = 0
        let restoredDrafts = b.drafts.map { d -> Draft in
            var d = d
            d.parts = d.parts?.map { p in
                var p = p
                p.file = p.file.flatMap(safeFileName)
                p.origFile = p.origFile.flatMap(safeFileName)
                return p
            }
            return d
        }
        for (name, data) in b.draftImages ?? [:] {
            if let safe = safeFileName(name) { _ = DraftImageStore.restore(safe, data) }
        }
        for name in restoredDrafts.flatMap({ $0.parts ?? [] }).compactMap(\.file) where DraftImageStore.load(name) == nil { missingImages += 1 }
        DraftStore.shared.replaceAll(restoredDrafts)

        let auto = AutoImageStore.shared
        if let files = b.autoImageFiles {
            for (name, data) in files {
                guard let safe = safeFileName(name) else { continue }
                try? data.write(to: auto.folder.appendingPathComponent(safe))
            }
        }
        var autoSettings = b.autoImages
        autoSettings.images = autoSettings.images.compactMap { img in
            guard let safe = safeFileName(img.filename) else { return nil }
            var img = img
            img.filename = safe
            return img
        }
        auto.settings = autoSettings

        for (k, v) in b.prefs where prefKeys.contains(k) { Profile.defaults.set(v, forKey: k) }
        for (k, v) in b.stringPrefs ?? [:] where stringPrefKeys.contains(k) { Profile.defaults.set(v, forKey: k) }
        if let data = b.settings { unpackSettings(data); ButtonLift.normalizeBars() }
        Profile.defaults.set(b.recentSearches, forKey: "recentSearches")
        if let v = b.visited { VisitedStore.shared.replaceAll(v) }
        if let m = b.memos { MemoStore.shared.replaceAll(m) }
        if let rp = b.readPosts { ReadPostStore.shared.replaceAll(rp) }

        if let styles = b.accountStyles { AccountStyleStore.shared.restore(styles, files: b.accountIcons ?? [:]) }
        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        return missingImages
    }
}

// MARK: - 설정 → 백업 화면

struct BackupView: View {
    @ObservedObject var fonts = FontStore.shared
    @EnvironmentObject private var favorites: FavoritesStore
    @AppStorage("backupIncludeArchives", store: Profile.defaults) private var includeArchives = true
    @AppStorage("backupIncludeImages", store: Profile.defaults) private var includeImages = true

    @State private var backupURL: URL?
    @State private var isWorking = false
    @State private var showImporter = false
    @State private var pending: BackupFile?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("보관한 글 본문 사본 포함", isOn: $includeArchives)
                Toggle("자짤 사진 포함", isOn: $includeImages)
                Button {
                    makeBackup()
                } label: {
                    Label(isWorking ? "만드는 중…" : "백업 파일 만들기", systemImage: "square.and.arrow.down.on.square")
                }
                .disabled(isWorking)
                if let backupURL {
                    ShareLink(item: backupURL) {
                        Label("백업 파일 저장 / 공유", systemImage: "square.and.arrow.up")
                    }
                    Text(backupURL.lastPathComponent + " · " + fileSize(backupURL))
                        .font(fonts.styleFont(.caption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("백업")
            } footer: {
                Text("즐겨찾는 갤러리, 보관한 글과 폴더, 임시저장, 차단 목록, 숨긴 요소, 자짤, 앱 설정이 파일 하나에 담겨요. '저장 / 공유'에서 '파일에 저장'을 고르면 iCloud Drive 등에 보관할 수 있어요.\n글꼴 파일과 디시 로그인은 담기지 않아요(글꼴은 선택만 기억). 계정 비밀번호는 보안을 위해 포함하지 않아요.")
            }

            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("백업 파일에서 복원", systemImage: "arrow.counterclockwise")
                }
            } header: {
                Text("복원")
            } footer: {
                Text("복원하면 지금 앱에 있는 위 항목들이 백업 파일 내용으로 바뀌어요. (저장된 계정은 그대로 유지돼요)")
            }

            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("백업 / 복원")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showImporter) {
            // 파일을 앱 안으로 복사해서 받음 (SwiftUI 파일 가져오기가 고른 뒤 반응하지 않던 문제 회피)
            DocumentPicker { url in
                showImporter = false
                guard let url else { message = "파일 고르기를 취소했어요."; return }
                do {
                    let b = try BackupManager.read(url)
                    message = "백업을 확인하는 중… (글 \(b.savedPosts.count)개)"
                    Task {
                        try? await Task.sleep(for: .milliseconds(700))
                        pending = b
                    }
                } catch {
                    message = "백업 파일을 읽지 못했어요: \(error.localizedDescription)"
                }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog("이 백업으로 복원할까요?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible,
                            presenting: pending) { b in
            Button("복원하기", role: .destructive) {
                let missing = BackupManager.restore(b, favorites: favorites)
                message = "복원했어요. (\(b.createdAt.shortKorean)에 만든 백업)"
                    + (missing > 0 ? "\n임시저장 사진 \(missing)장은 이 백업에 없어서 되살리지 못했어요." : "")
            }
            Button("취소", role: .cancel) {}
        } message: { b in
            Text("\(b.createdAt.shortKorean) 백업 · 갤러리 \(b.favorites.count)개, 보관한 글 \(b.savedPosts.count)개, 임시저장 \(b.drafts.count)개\n지금 데이터가 이 내용으로 바뀌어요.")
        }
    }

    private func makeBackup() {
        isWorking = true
        defer { isWorking = false }
        do {
            backupURL = try BackupManager.makeBackup(favorites: favorites,
                                                     includeArchives: includeArchives,
                                                     includeImages: includeImages)
            message = nil
        } catch {
            message = "백업 파일을 만들지 못했어요: \(error.localizedDescription)"
        }
    }

    private func fileSize(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}


/// 파일 고르기 창 (UIDocumentPicker, 복사 모드)
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .data, .item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void
        init(onPick: @escaping (URL?) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}
