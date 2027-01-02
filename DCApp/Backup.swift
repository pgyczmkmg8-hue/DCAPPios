import SwiftUI
import UniformTypeIdentifiers

/// 백업 파일 내용 (JSON). 계정 비밀번호는 보안상 넣지 않아요.
struct BackupFile: Codable {
    var version = 2     // v1은 임시저장 사진·아이콘을 일부 제외한 백업도 있음
    var createdAt: Date
    var favorites: [Gallery]
    var filters: FilterSettings     // 움짤 5프레임 검사 포함. 구버전은 FilterSettings에서 꺼짐으로 복원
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
    static let prefKeys = ["autoLogin", "dockComment", "fullSwipeBack", "hideSiteHeader", "hideOriginalAttachments", "homeRankOnly", "showFloatingBar", "adBlock", "hideDory", "alarmBanner", "alarmListRefresh", "appLockEnabled", "privacyBlur", "menuInTopBar", "nativeComment", "splitView", "splitViewPortrait", "compactTopBar", "showIdCode", "controlBarVerticalLandscape", "controlBarVerticalPortrait", "controlBarAutoHide", "controlBarCollapsed", "controlBarMirrored", "duoStatusBarHorizontal", "duoStatusBarVertical", PCWrite.key, PCWrite.autoTapKey, "appTunnelBarButton", "controlBarFan", "controlBarSwipe", "swipeBarVertical", "controlBarButtonMove"]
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
                if let f = p.archiveFile {
                    dict[f] = try Data(contentsOf: posts.archiveDir.appendingPathComponent(f))
                }
            }
            archives = dict
        }

        var images: [String: Data]?
        if includeImages {
            var dict: [String: Data] = [:]
            for img in auto.settings.images {
                dict[img.filename] = try Data(contentsOf: auto.fileURL(img))
            }
            images = dict
        }

        var draftImages: [String: Data] = [:]
        for name in DraftStore.shared.drafts.flatMap({ $0.parts ?? [] }).flatMap({ [$0.file, $0.origFile].compactMap { $0 } })
        where draftImages[name] == nil {
            guard let image = DraftImageStore.load(name), !image.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            draftImages[name] = image
        }

        let accountStyles = Profile.defaults.dictionary(forKey: AccountStyleStore.key) as? [String: [String: String]] ?? [:]
        var accountIcons: [String: Data] = [:]
        for name in accountStyles.values.compactMap({ $0["image"].flatMap(safeFileName) }) {
            accountIcons[name] = try Data(contentsOf: AccountStyleStore.shared.folder.appendingPathComponent(name))
        }

        var prefs: [String: Bool] = [
            PCWrite.key: PCWrite.defaultEnabled, PCWrite.autoTapKey: PCWrite.autoTapEnabled
        ]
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

    /// 모든 참조 파일을 먼저 검증한다. 같은 이름의 기존 파일도 덮어쓰지 않고,
    /// 설치가 중단되면 이번 작업에서 새로 만든 파일만 정리한다.
    static func restore(_ b: BackupFile, favorites: FavoritesStore) throws -> Int {
        let fm = FileManager.default
        let stage = Profile.supportDir.appendingPathComponent("Restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        var moves: [(URL, URL)] = [], installed: [URL] = []
        var committed = false
        defer {
            if !committed { for file in installed { try? fm.removeItem(at: file) } }
            try? fm.removeItem(at: stage)
        }
        let invalid = CocoaError(.fileReadCorruptFile)
        var missing = 0
        func prepare(_ files: [String: Data]?, names: [String], folder: URL, archive: Bool = false,
                     originals: Set<String> = [], allowMissing: Bool = false) throws -> [String: String] {
            var mapping: [String: String] = [:]
            for name in Set(names) {
                guard safeFileName(name) == name else { throw invalid }
                let existing = folder.appendingPathComponent(name)
                if files?[name] == nil, allowMissing {
                    // 구버전이 파일을 담지 않았을 때만 현재 기기의 같은 파일을 사용한다.
                    if let local = try? Data(contentsOf: existing), !local.isEmpty,
                       originals.contains(name) || UIImage(data: local) != nil {
                        mapping[name] = name
                    } else {
                        missing += 1
                    }
                    continue
                }
                guard let data = files?[name], !data.isEmpty else { throw invalid }
                if archive {
                    guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                          plist["WebMainResource"] != nil else { throw invalid }
                } else if !originals.contains(name), UIImage(data: data) == nil { throw invalid }
                if (try? Data(contentsOf: existing)) == data {
                    mapping[name] = name
                    continue
                }
                let ext = (name as NSString).pathExtension
                let fresh = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
                let source = stage.appendingPathComponent(fresh)
                guard DraftImageStore.restore(fresh, data, in: stage),
                      try Data(contentsOf: source) == data else { throw CocoaError(.fileWriteUnknown) }
                moves.append((source, folder.appendingPathComponent(fresh)))
                mapping[name] = fresh
            }
            return mapping
        }

        if let data = b.settings {
            guard try PropertyListSerialization.propertyList(from: data, format: nil) is [String: Any] else { throw invalid }
        }
        let posts = SavedPostStore.shared, auto = AutoImageStore.shared
        var restoredPosts = b.savedPosts, drafts = b.drafts, autoSettings = b.autoImages
        var styles = b.accountStyles
        let parts = drafts.flatMap { $0.parts ?? [] }
        let displayed = parts.compactMap(\.file), originals = parts.compactMap(\.origFile)
        let photos = try prepare(b.draftImages, names: displayed + originals, folder: DraftImageStore.dir,
                                 originals: Set(originals).subtracting(displayed), allowMissing: b.version < 2 || b.draftImages == nil)
        for i in drafts.indices {
            drafts[i].parts = drafts[i].parts?.map { part in
                var p = part
                p.file = p.file.flatMap { photos[$0] }
                p.origFile = p.origFile.flatMap { photos[$0] }
                return p
            }
        }
        // 사용자가 백업에서 제외한 본문·자짤은 기존 기기에 있는 파일만 연결한다.
        let archives = try prepare(b.archives, names: b.archives == nil ? [] : restoredPosts.compactMap(\.archiveFile),
                                   folder: posts.archiveDir, archive: true)
        func local(_ name: String, in folder: URL) -> String? {
            guard safeFileName(name) == name, fm.fileExists(atPath: folder.appendingPathComponent(name).path) else { return nil }
            return name
        }
        for i in restoredPosts.indices {
            if let name = restoredPosts[i].archiveFile {
                restoredPosts[i].archiveFile = archives[name] ?? local(name, in: posts.archiveDir)
            }
        }
        let images = try prepare(b.autoImageFiles, names: b.autoImageFiles == nil ? [] : autoSettings.images.map(\.filename), folder: auto.folder)
        autoSettings.images = autoSettings.images.compactMap { item in
            guard let name = images[item.filename] ?? local(item.filename, in: auto.folder) else { return nil }
            var copy = item
            copy.filename = name
            return copy
        }
        if let raw = styles {
            let icons = try prepare(b.accountIcons, names: raw.values.compactMap { $0["image"] }, folder: AccountStyleStore.shared.folder, allowMissing: b.version < 2)
            for (id, style) in raw {
                if let name = style["image"] { styles?[id]?["image"] = icons[name] }
            }
        }
        _ = try JSONEncoder().encode(drafts)
        for (source, destination) in moves {
            try fm.moveItem(at: source, to: destination)
            installed.append(destination)
        }
        committed = true
        favorites.replaceAll(b.favorites)
        FilterStore.shared.settings = b.filters
        posts.replaceAll(posts: restoredPosts, folders: b.folders)
        DraftStore.shared.replaceAll(drafts)
        auto.settings = autoSettings

        // 구버전 백업에 새 글 양식이 없으면 복원 기기에 남은 설정 대신 기본값을 쓴다.
        if b.prefs[PCWrite.key] == nil { Profile.defaults.set(PCWrite.defaultEnabled, forKey: PCWrite.key) }
        for (k, v) in b.prefs where prefKeys.contains(k) { Profile.defaults.set(v, forKey: k) }
        for (k, v) in b.stringPrefs ?? [:] where stringPrefKeys.contains(k) { Profile.defaults.set(v, forKey: k) }
        if let data = b.settings { unpackSettings(data); ButtonLift.normalizeBars() }
        Profile.defaults.set(b.recentSearches, forKey: "recentSearches")
        if let v = b.visited { VisitedStore.shared.replaceAll(v) }
        if let m = b.memos { MemoStore.shared.replaceAll(m) }
        if let rp = b.readPosts { ReadPostStore.shared.replaceAll(rp) }

        if let styles { AccountStyleStore.shared.restore(styles, files: [:]) }
        NotificationCenter.default.post(name: DC.filtersChanged, object: nil)
        return missing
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
                do {
                    let missing = try BackupManager.restore(b, favorites: favorites)
                    message = "복원했어요. (\(b.createdAt.shortKorean)에 만든 백업)"
                        + (missing > 0 ? "\n백업과 기기에 없는 임시저장 사진·원본·아이콘 \(missing)개는 제외했어요." : "")
                } catch {
                    message = "복원하지 못했어요. 기존 데이터를 유지했어요. 백업 파일과 저장 공간을 확인해 주세요.\n\(error.localizedDescription)"
                }
            }
            Button("취소", role: .cancel) {}
        } message: { b in
            Text("\(b.createdAt.shortKorean) 백업 · 갤러리 \(b.favorites.count)개, 보관한 글 \(b.savedPosts.count)개, 임시저장 \(b.drafts.count)개\n지금 데이터가 이 내용으로 바뀌어요."
                 + (b.version < 2 || b.draftImages == nil ? "\n백업과 현재 기기에 없는 사진·원본·아이콘은 제외하고 복원해요." : ""))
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
