import SwiftUI
import Combine

// MARK: - 모델

/// 디시 알림 등은 미니 갤러리를 "mi$갤ID", 인물 갤러리를 "pr$갤ID"로 줌 → 모바일 주소로 바꾸기
enum DCGalleryID {
    /// 앞머리(mi$·pr$)를 뗀 진짜 갤러리 ID
    nonisolated static func bare(_ id: String) -> String {
        for p in ["mi$", "pr$"] where id.hasPrefix(p) { return String(id.dropFirst(p.count)) }
        return id
    }
    /// 글 주소 (PC웹: /board/view/, /mini/board/view/, /person/board/view/)
    nonisolated static func postURL(_ id: String, no: Int, comments: Bool) -> URL {
        let prefix = id.hasPrefix("mi$") ? "/mini" : (id.hasPrefix("pr$") ? "/person" : "")
        return URL(string: "https://gall.dcinside.com\(prefix)/board/view/?id=\(bare(id))&no=\(no)" + (comments ? "#focus_cmt" : ""))!
    }
    /// 디시 알림의 주소. 갤로그 알림(type "G", 방명록 등)은 PC 갤로그 주소로 연다
    nonisolated static func alarmURL(_ id: String, no: Int, comment: Int?, type: String) -> URL {
        if type == "G" {
            let user = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
            return URL(string: "https://gallog.dcinside.com/\(user)") ?? URL(string: "https://www.dcinside.com/")!
        }
        let url = postURL(id, no: no, comments: false)
        // 댓글 번호는 #조각에만 실음 (서버로 가지 않음). 열 때 AppRouter가 떼어 그 댓글을 강조함
        guard let comment, comment > 0 else { return url }
        return URL(string: url.absoluteString + "#\(alarmCommentPrefix)\(comment)") ?? url
    }
    nonisolated static let alarmCommentPrefix = "dcapp_c"
}

enum GalleryKind: String, Codable, CaseIterable, Identifiable {
    case board   // 일반 + 마이너 갤러리 (모바일에서는 둘 다 /board/{id})
    case mini    // 미니 갤러리
    case person  // 인물 갤러리 (/person/{id})

    var id: String { rawValue }
    var label: String {
        switch self {
        case .board: "일반/마이너"
        case .mini: "미니"
        case .person: "인물"
        }
    }
}

struct Gallery: Codable, Identifiable, Hashable {
    var galleryID: String
    var name: String
    var kind: GalleryKind

    var id: String { "\(kind.rawValue):\(galleryID)" }

    var url: URL {
        switch kind {
        case .board: URL(string: "https://gall.dcinside.com/board/lists/?id=\(galleryID)")!
        case .mini:  URL(string: "https://gall.dcinside.com/mini/board/lists/?id=\(galleryID)")!
        case .person: URL(string: "https://gall.dcinside.com/person/board/lists/?id=\(galleryID)")!
        }
    }

    /// 디시 주소에서 갤러리 ID를 뽑아냅니다. (모바일/PC 주소 모두 지원)
    ///  - https://m.dcinside.com/board/{id}[/글번호]
    ///  - https://m.dcinside.com/mini/{id}
    ///  - https://gall.dcinside.com/board/lists?id={id}
    ///  - https://gall.dcinside.com/mgallery/board/lists?id={id}
    ///  - https://gall.dcinside.com/mini/board/lists?id={id}
    nonisolated static func parse(_ url: URL) -> (id: String, kind: GalleryKind)? {
        guard let host = url.host?.lowercased(), host.hasSuffix("dcinside.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }

        // 갤로그(/gallog/아이디, 방명록·활동 페이지)는 갤러리가 아님 — 아이디를 갤러리 ID로 읽지 않게 먼저 거름
        if parts.first == "gallog" { return nil }
        if host == "m.dcinside.com" {
            guard parts.count >= 2 else { return nil }
            // 미니 갤러리 글쓰기·수정 주소(/mini/write/갤ID 등)에서 'write'를 갤러리로 잘못 읽지 않게
            var id = DCGalleryID.bare(parts[1])
            if ["write", "modify", "delete"].contains(id) {
                guard parts.count >= 3 else { return nil }
                id = DCGalleryID.bare(parts[2])
            }
            switch parts[0] {
            case "board": return (id, .board)
            case "mini":  return (id, .mini)
            case "person": return (id, .person)
            default:      return nil
            }
        }
        if host == "gall.dcinside.com",
           let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value,
           !id.isEmpty {
            return (id, parts.first == "mini" ? .mini : (parts.first == "person" ? .person : .board))
        }
        return nil
    }

    /// "OO 갤러리 - 커뮤니티 포털 디시인사이드" → "OO 갤러리"
    nonisolated static func cleanTitle(_ title: String) -> String {
        // 뒤에 붙는 ' - OO 갤러리', ' - 커뮤니티 포털 디시인사이드'만 떼고, 글 제목 안의 ' - '는 남김 (PC 글 제목: '글 제목 - OO 갤러리')
        var parts = title.components(separatedBy: " - ")
        while parts.count > 1, let last = parts.last?.trimmingCharacters(in: .whitespaces),
              last.contains("디시인사이드") || last.hasSuffix("갤러리") || last.hasSuffix("갤") {
            parts.removeLast()
        }
        return parts.joined(separator: " - ").trimmingCharacters(in: .whitespaces)
    }

    /// 페이지 제목에서 갤러리 이름 추측. 글 보기 화면이면 글 제목이 아닌 갤러리 이름을 고르고, 모르면 ID 사용.
    nonisolated static func guessName(title: String, url: URL, id: String) -> String {
        let parts = title.components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("디시인사이드") }
        if let g = parts.last(where: { $0.hasSuffix("갤러리") || $0.hasSuffix("갤") }) { return g }
        let isPostPage = url.pathComponents.filter { $0 != "/" }.count >= 3
            || url.query?.contains("no=") == true
        if !isPostPage, let first = parts.first { return first }
        return id
    }
}

// MARK: - 저장소 (UserDefaults에 JSON으로 저장)

@MainActor
final class FavoritesStore: ObservableObject {
    @Published private(set) var items: [Gallery] = []
    private let key = "favoriteGalleries"

    init() {
        if let data = Profile.defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([Gallery].self, from: data) {
            items = saved
        }
    }

    func contains(galleryID: String, kind: GalleryKind) -> Bool {
        items.contains { $0.galleryID == galleryID && $0.kind == kind }
    }

    func add(_ g: Gallery) {
        guard !contains(galleryID: g.galleryID, kind: g.kind) else { return }
        items.append(g); save()
    }

    func remove(galleryID: String, kind: GalleryKind) {
        items.removeAll { $0.galleryID == galleryID && $0.kind == kind }; save()
    }

    func rename(_ g: Gallery, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = items.firstIndex(where: { $0.id == g.id }) else { return }
        items[i].name = n; save()
    }

    func remove(at offsets: IndexSet) { items.remove(atOffsets: offsets); save() }

    /// 백업 복원용
    func replaceAll(_ list: [Gallery]) { items = list; save() }
    func move(from: IndexSet, to: Int) { items.move(fromOffsets: from, toOffset: to); save() }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            Profile.defaults.set(data, forKey: key)
        }
    }
}

// MARK: - 즐겨찾기 탭

enum LibrarySection: String, CaseIterable, Identifiable {
    case visited = "방문한 갤러리"
    case galleries = "즐겨찾기"
    case posts = "보관함"
    case read = "읽은 글"
    case written = "작성한 글"
    case commented = "댓글 작성한 글"
    var id: Self { self }
}

// MARK: - 방문한 갤러리 기록

struct VisitedGallery: Codable, Identifiable, Hashable {
    var gallery: Gallery
    var lastVisited: Date
    var id: String { gallery.id }
}

@MainActor
final class VisitedStore: ObservableObject {
    static let shared = VisitedStore()
    @Published private(set) var items: [VisitedGallery] = []
    private let key = "visitedGalleries"
    private let limit = 100

    private init() {
        if let data = Profile.defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([VisitedGallery].self, from: data) {
            // 예전에 미니 갤러리 글쓰기 주소를 잘못 읽어 생긴 'write' 같은 가짜 갤러리 지우기
            items = saved.filter { !["write", "modify", "delete"].contains($0.gallery.galleryID) && !$0.gallery.galleryID.contains("$") }
            if items.count != saved.count { save() }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            Profile.defaults.set(data, forKey: key)
        }
    }

    /// 갤러리에 들어갈 때마다 기록 (맨 위로 올림). 이름을 모르면 예전에 알던 이름 유지
    func record(galleryID: String, kind: GalleryKind, name: String) {
        let old = items.first { $0.gallery.galleryID == galleryID && $0.gallery.kind == kind }
        let betterName = (name == galleryID ? old?.gallery.name : nil) ?? name
        items.removeAll { $0.gallery.galleryID == galleryID && $0.gallery.kind == kind }
        items.insert(VisitedGallery(gallery: Gallery(galleryID: galleryID, name: betterName, kind: kind),
                                    lastVisited: Date()), at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    func remove(_ v: VisitedGallery) { items.removeAll { $0.id == v.id }; save() }
    func remove(at offsets: IndexSet) { items.remove(atOffsets: offsets); save() }
    func removeAll() { items.removeAll(); save() }
    /// 조건에 맞는 것만 남기고 지우기 (예: 즐겨찾기한 갤러리는 남김)
    func removeAll(keeping keep: (Gallery) -> Bool) { items.removeAll { !keep($0.gallery) }; save() }
    func replaceAll(_ list: [VisitedGallery]) { items = list; save() }
}

/// List의 자동 행 선택에 의존하지 않고 여백까지 한 버튼으로 처리한다.
/// 별도의 탭 제스처를 붙이지 않아 스와이프·편집·포인터 클릭이 같은 동작을 공유한다.
struct GalleryRowButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
    }
}

/// 방문한 갤러리 목록 (개별 삭제 가능)
struct VisitedGalleriesList: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var store = VisitedStore.shared
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var router: AppRouter

    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
            ForEach(store.items) { v in
                let g = v.gallery
                let fav = favorites.items.first { $0.galleryID == g.galleryID && $0.kind == g.kind }
                GalleryRowButton {
                    router.open(g.url)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fav?.name ?? g.name).foregroundStyle(.primary)
                            Text("\(g.kind.label) · \(g.galleryID) · \(v.lastVisited.shortKorean)")
                                .font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if fav != nil {
                            Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { store.remove(v) } label: { Label("삭제", systemImage: "trash") }
                }
                .swipeActions(edge: .leading) {
                    if fav == nil {
                        Button { favorites.add(g) } label: { Label("즐겨찾기", systemImage: "star") }
                            .tint(.yellow)
                    }
                }
            }
            .onDelete { store.remove(at: $0) }
            } header: {
                if !store.items.isEmpty {
                    HStack {
                        Spacer()
                        Button("전체 삭제", role: .destructive) { confirmClear = true }
                            .textCase(nil)
                    }
                    .padding(.top, 12).padding(.bottom, 6)
                }
            }
        }
        .confirmationDialog("방문 기록을 모두 지울까요?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) {
                store.removeAll { favorites.contains(galleryID: $0.galleryID, kind: $0.kind) }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("즐겨찾기한 갤러리는 남겨둬요.")
        }
        .overlay {
            if store.items.isEmpty {
                EmptyStateView("방문한 갤러리가 없어요", systemImage: "clock",
                                       description: Text("갤러리에 들어가면 여기에 자동으로 기록돼요."))
            }
        }
    }
}

/// 하단 바 "갤러리": 방문한 갤러리 / 즐겨찾는 갤러리 (임시저장은 글쓰기 화면의 '불러오기'에서)
struct FavoritesView: View {
    @ObservedObject var fonts = FontStore.shared
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var router: AppRouter
    @ObservedObject private var alarms = AlarmStore.shared
    @AppStorage("librarySection", store: Profile.defaults) private var sectionRaw = LibrarySection.visited.rawValue
    @State private var galleryQuery = ""
    @State private var showingAdd = false
    @State private var showAlarms = false
    @State private var renaming: Gallery?
    @State private var renameText = ""

    private var section: LibrarySection { LibrarySection(rawValue: sectionRaw) ?? .visited }
    private var showsRecap: Bool { galleryQuery.trimmingCharacters(in: .whitespaces).isEmpty }
    private let cardInset: CGFloat = 16
    private let cardRadius: CGFloat = 16

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                sectionTabs
                if showsRecap { recapRow }
                Group {
                    if !showsRecap {
                        GalleryFindResults(query: galleryQuery)    // 갤러리 검색 중
                    } else {
                        switch section {
                        case .visited: VisitedGalleriesList()
                        case .galleries: galleriesList
                        case .posts: SavedPostsList()     // 글 보관함
                        case .read: ReadPostsList()
                        case .written: WrittenList(kind: .post)
                        case .commented: WrittenList(kind: .comment)
                        }
                    }
                }
                .overlay(alignment: .top) {
                    // 목록을 위로 밀어도 배너 바로 아래의 두 모서리만 둥글게 유지한다.
                    if showsRecap {
                        GeometryReader { geo in
                            let rect = CGRect(x: 0, y: 0, width: geo.size.width, height: cardRadius * 2)
                            Path { path in
                                path.addRect(rect)
                                path.addPath(RoundedRectangle(cornerRadius: cardRadius, style: .continuous).path(in: rect))
                            }
                            .fill(Color(uiColor: .systemGroupedBackground), style: FillStyle(eoFill: true))
                        }
                            .frame(height: cardRadius)
                            .clipped()
                            .padding(.horizontal, cardInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .searchable(text: $galleryQuery, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "갤러리 이름이나 ID로 찾기")
            .navigationTitle("메뉴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                // 디시 첫 화면으로 (하단 바의 홈 버튼을 이쪽으로 옮김)
                ToolbarItem(placement: .topBarLeading) {
                    Button { router.open(DC.home) } label: {
                        Label("홈", systemImage: "house")
                    }
                }
                if section == .visited || section == .galleries || section == .posts {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                }
                // 알림 (탭에서 종 버튼으로 옮김) — 안 읽은 알림이 있으면 빨간 점
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAlarms = true } label: {
                        Image(systemName: alarms.unreadCount > 0 ? "bell.badge" : "bell")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.red, Color.accentColor)
                    }
                    .accessibilityLabel("알림")
                }
            }
            .navigationDestination(isPresented: $showAlarms) { AlarmsScreen() }
            .sheet(isPresented: $showingAdd) { AddGalleryView().sheetUnderBlueBar() }
            .alert("이름 변경",
                   isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("갤러리 이름", text: $renameText)
                Button("취소", role: .cancel) {}
                Button("저장") { if let g = renaming { favorites.rename(g, to: renameText) } }
            }
        }
        .presentationBackgroundCompat(Color(uiColor: .systemGroupedBackground))
    }

    /// 올해의 디시 리캡 — 탭 아래 얇은 한 줄
    private var recapRow: some View {
        Button { router.open(DC.recap) } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(DCTheme.accent)
                Text(DC.recapTitle).font(fonts.styleFont(.subheadline, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, cardInset).padding(.bottom, 10)
    }

    /// 탭 6개 — 옆으로 밀어서 넘김
    private var sectionTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LibrarySection.allCases) { s in
                        let on = s == section
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { sectionRaw = s.rawValue }
                            withAnimation { proxy.scrollTo(s, anchor: .center) }
                        } label: {
                            Text(s.rawValue)
                                .font(fonts.styleFont(.subheadline, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? .white : .primary)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(on ? DCTheme.navy : Color(uiColor: .secondarySystemBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(s)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            // 옆 세로 상태바 화면: 홈·종 버튼 밑으로 탭이 들어가지 않게 탭 줄 자체를 좁힘
            .padding(.trailing, BrowserView.hasSideColumnOnly ? 60 : 0)
            .onAppear { proxy.scrollTo(section, anchor: .center) }
        }
    }

    private var galleriesList: some View {
        List {
            Section {
            ForEach(favorites.items) { g in
                GalleryRowButton {
                    router.open(g.url)   // 홈 탭 브라우저에서 열기
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name).foregroundStyle(.primary)
                            Text("\(g.kind.label) · \(g.galleryID)")
                                .font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contextMenu {
                    Button { startRename(g) } label: { Label("이름 변경", systemImage: "pencil") }
                    Button(role: .destructive) {
                        favorites.remove(galleryID: g.galleryID, kind: g.kind)
                    } label: { Label("삭제", systemImage: "trash") }
                }
                .swipeActions(edge: .leading) {
                    Button { startRename(g) } label: { Label("이름 변경", systemImage: "pencil") }
                        .tint(.orange)
                }
            }
            .onDelete { favorites.remove(at: $0) }
            .onMove { favorites.move(from: $0, to: $1) }
            } header: {
                HStack {
                    Spacer()
                    Button { showingAdd = true } label: { Label("갤러리 추가", systemImage: "plus") }
                        .textCase(nil)
                }
                .padding(.top, 12).padding(.bottom, 6)
            }
        }
        .overlay {
            if favorites.items.isEmpty {
                EmptyStateView(
                    "즐겨찾는 갤러리가 없어요",
                    systemImage: "star",
                    description: Text("갤러리를 보다가 아래 ☆ 버튼을 누르면 바로 추가돼요.\n길게 누르면 이름을 바꿀 수 있어요.")
                )
            }
        }
    }

    private func startRename(_ g: Gallery) {
        renameText = g.name
        renaming = g
    }
}

// MARK: - 직접 추가 화면

struct AddGalleryView: View {
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var name = ""
    @State private var kind: GalleryKind = .board

    /// 주소를 붙여넣었으면 거기서 ID/종류를 뽑고, 아니면 입력값을 ID로 사용
    private var parsed: (id: String, kind: GalleryKind)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), url.host != nil { return Gallery.parse(url) }
        return (text, kind)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("갤러리 ID 또는 주소", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("표시 이름 (선택)", text: $name)
                    Picker("종류", selection: $kind) {
                        ForEach(GalleryKind.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("예: dcbest 또는 https://m.dcinside.com/board/dcbest\n주소를 붙여넣으면 종류는 자동으로 판단해요.")
                }
                if !input.isEmpty && parsed == nil {
                    Text("디시 갤러리 주소를 인식하지 못했어요.").foregroundStyle(.red)
                }
            }
            .navigationTitle("갤러리 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("추가") {
                        if let p = parsed {
                            favorites.add(Gallery(galleryID: p.id,
                                                  name: name.isEmpty ? p.id : name,
                                                  kind: p.kind))
                        }
                        dismiss()
                    }
                    .disabled(parsed == nil)
                }
            }
        }
    }
}


// MARK: - 갤러리 찾기 (하단 바 "갤러리" 창의 검색)

struct GalleryFindResults: View {
    @ObservedObject var fonts = FontStore.shared
    let query: String
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var router: AppRouter
    @ObservedObject private var visited = VisitedStore.shared
    /// 디시 갤러리 실시간 검색 (타이핑 중 디바운스, 이전 요청 취소)
    @StateObject private var live = GalleryLiveSearch()

    private var q: String { query.trimmingCharacters(in: .whitespaces) }

    /// 즐겨찾기 + 방문한 갤러리 중 이름/ID가 맞는 것 (중복 제거)
    private var localMatches: [Gallery] {
        let key = q.lowercased()
        var seen = Set<String>()
        var out: [Gallery] = []
        for g in favorites.items + visited.items.map(\.gallery) where !seen.contains(g.id) {
            if g.name.lowercased().contains(key) || g.galleryID.lowercased().contains(key) {
                seen.insert(g.id); out.append(g)
            }
        }
        return out
    }

    /// 영문/숫자/밑줄만 있으면 갤러리 ID로 보고 바로 가기 제안
    private var looksLikeID: Bool {
        q.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil
    }

    var body: some View {
        List {
            if !localMatches.isEmpty {
                Section("즐겨찾기 · 방문한 갤러리") {
                    ForEach(localMatches) { g in
                        GalleryRowButton { router.open(g.url) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(g.name).foregroundStyle(.primary)
                                    Text("\(g.kind.label) · \(g.galleryID)").font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if favorites.contains(galleryID: g.galleryID, kind: g.kind) {
                                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                                }
                            }
                        }
                    }
                }
            }
            GalleryLiveResults(live: live, excluded: Set(localMatches.map { DCGalleryID.bare($0.galleryID) }), open: { router.open($0) })

            Section {
                GalleryRowButton { router.open(DC.search(q)) } label: {
                    Label("'\(q)' 디시에서 갤러리 찾기", systemImage: "magnifyingglass")
                }
                if looksLikeID {
                    GalleryRowButton {
                        router.open(Gallery(galleryID: q, name: q, kind: .board).url)
                    } label: {
                        Label("ID '\(q)' 갤러리로 바로 가기", systemImage: "arrow.right.circle")
                    }
                }
            } footer: {
                Text("디시 통합검색 결과에서 갤러리를 고르면 그 갤러리로 가요.")
            }
        }
        .onAppear { live.update(query) }
        .onChangeCompat(of: query) { _, q in live.update(q) }
        .onDisappear { live.cancel() }
    }
}
