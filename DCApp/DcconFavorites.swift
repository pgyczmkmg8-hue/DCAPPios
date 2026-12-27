import SwiftUI

// MARK: - 디시콘 즐겨찾기 폴더
// 이 기기에만 저장 (백업 파일에 함께 담김). 디시 계정의 디시콘 사용 설정(/dccon/save_setting)과는 따로라 서버로 보내지 않음.
// 스티커는 팩 번호·스티커 번호로 기억하고, 넣을 때는 평소 디시콘과 같은 길을 씀 (사용 중이 아닌 팩의 것은 디시가 거절)

struct DcconFavoriteItem: Codable, Hashable, Identifiable {
    var pkg: String
    var detail: String
    var alt: String
    var src: String
    var id: String { pkg + "-" + detail }
    var item: DcconItem { DcconItem(pkg: pkg, detail: detail, alt: alt, src: URL(string: src)) }
}

struct DcconFavoriteFolder: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name: String
    /// 디시콘 창에 탭으로 보일지
    var visible = true
    var items: [DcconFavoriteItem] = []
}

@MainActor
enum DcconFavorites {
    static let key = "dcconFavoriteFolders"
    static let maxFolders = 10
    static let maxItems = 50
    static let maxName = 10
    private static let tabPrefix = "fav:"

    static var folders: [DcconFavoriteFolder] {
        get {
            guard let data = Profile.defaults.data(forKey: key),
                  let list = try? JSONDecoder().decode([DcconFavoriteFolder].self, from: data) else { return [] }
            return list
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            Profile.defaults.set(data, forKey: key)
            NotificationCenter.default.post(name: DcconOrderStore.changed, object: nil)      // 열려 있는 디시콘 창이 탭을 다시 만듦
        }
    }

    /// 앞뒤 공백을 빼고, 비었거나 너무 길거나 다른 폴더와 같으면 이유를 돌려줌 (괜찮으면 nil)
    static func nameProblem(_ name: String, excluding id: String?) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "폴더명을 입력해 주세요." }
        if n.count > maxName { return "폴더명은 \(maxName)자까지예요." }
        if folders.contains(where: { $0.id != id && $0.name == n }) { return "같은 이름의 폴더가 있어요." }
        return nil
    }

    /// 담기. 안 되면 이유
    @discardableResult
    static func add(_ item: DcconItem, to folderID: String) -> String? {
        var list = folders
        guard let at = list.firstIndex(where: { $0.id == folderID }) else { return "폴더를 찾지 못했어요." }
        guard !item.pkg.isEmpty, !item.detail.isEmpty, let src = item.src?.absoluteString else { return "담을 수 없는 디시콘이에요." }
        if list[at].items.contains(where: { $0.id == item.id }) { return "이미 담겨 있어요." }
        guard list[at].items.count < maxItems else { return "한 폴더에는 \(maxItems)개까지 담을 수 있어요." }
        list[at].items.append(DcconFavoriteItem(pkg: item.pkg, detail: item.detail, alt: item.alt, src: src))
        folders = list
        return nil
    }

    static func contains(_ itemID: String) -> Bool {
        folders.contains { $0.items.contains { $0.id == itemID } }
    }

    /// 새 폴더를 만들고 바로 담기. 안 되면 이유 (담지 못하면 폴더도 만들지 않음)
    static func create(_ name: String, with item: DcconItem) -> String? {
        if let problem = nameProblem(name, excluding: nil) { return problem }
        var list = folders
        guard list.count < maxFolders else { return "폴더는 \(maxFolders)개까지 만들 수 있어요." }
        guard !item.pkg.isEmpty, !item.detail.isEmpty, let src = item.src?.absoluteString else { return "담을 수 없는 디시콘이에요." }
        list.append(DcconFavoriteFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                        items: [DcconFavoriteItem(pkg: item.pkg, detail: item.detail, alt: item.alt, src: src)]))
        folders = list
        return nil
    }

    static func remove(_ itemID: String, from folderID: String) {
        var list = folders
        guard let at = list.firstIndex(where: { $0.id == folderID }) else { return }
        list[at].items.removeAll { $0.id == itemID }
        folders = list
    }

    // MARK: 디시콘 창의 탭

    static func folderID(of tabIdx: String) -> String? {
        tabIdx.hasPrefix(tabPrefix) ? String(tabIdx.dropFirst(tabPrefix.count)) : nil
    }

    static var tabs: [DcconTab] {
        folders.filter(\.visible).map { f in
            DcconTab(idx: tabPrefix + f.id, folder: "", name: f.name, thumb: f.items.first.flatMap { URL(string: $0.src) })
        }
    }

    static func items(of folderID: String) -> [DcconItem] {
        folders.first { $0.id == folderID }?.items.map(\.item) ?? []
    }
}

/// 디시콘 창 아래(위) 탭 그림: 최근 = 시계, 즐겨찾기 = 첫 스티커에 별, 그 밖 = 팩 그림
struct DcconTabIcon: View {
    let tab: DcconTab
    var body: some View {
        if tab.idx == "0" {
            Image(systemName: "clock").font(.system(size: 18))
        } else if DcconFavorites.folderID(of: tab.idx) != nil {
            Group {
                if tab.thumb != nil { DcconThumb(url: tab.thumb) }
                else { Image(systemName: "folder").font(.system(size: 18)) }
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "star.fill").font(.system(size: 10))
                    .foregroundStyle(.yellow)
                    .shadow(color: .black.opacity(0.5), radius: 1)
            }
        } else {
            DcconThumb(url: tab.thumb)
        }
    }
}

/// 디시콘 창의 스티커 칸: 탭과 꾹 누르기를 겹치지 않게 받음 (꾹 누른 손을 떼도 탭으로 치지 않아 댓글이 등록되지 않음)
struct DcconStickerCell: View {
    let item: DcconItem
    let size: CGFloat
    let busy: Bool
    let tap: () -> Void
    let hold: () -> Void

    var body: some View {
        DcconThumb(url: item.src, animated: true)
            .frame(width: size, height: size)
            .overlay { if busy { ProgressView() } }
            .contentShape(Rectangle())
            .onTapGesture(perform: tap)
            .onLongPressGesture(minimumDuration: 0.4) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                hold()
            }
            // 손쉬운 사용에는 버튼으로 보이게 (제스처만 붙인 그림은 읽히지 않음). 즐겨찾기는 동작 목록에서
            .accessibilityRepresentation {
                Button(item.alt.isEmpty ? "디시콘" : item.alt, action: tap)
                    .accessibilityAction(named: "즐겨찾기", hold)
            }
    }
}

/// 고른 스티커 미리보기 막대: 왼쪽 별(즐겨찾기), 오른쪽 닫기
struct DcconPickBar: View {
    let item: DcconItem
    let hint: String
    let close: () -> Void
    @State private var starring = false
    @State private var saved = false

    var body: some View {
        HStack(spacing: 10) {
            Button { starring = true } label: {
                Image(systemName: saved ? "star.fill" : "star")
                    .font(.system(size: 20))
                    .foregroundStyle(saved ? Color.yellow : Color.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(saved ? "즐겨찾기에 담겨 있음" : "즐겨찾기에 담기")
            DcconThumb(url: item.src, animated: true).frame(width: 36, height: 36)
            Text(hint).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("선택 닫기")
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { saved = DcconFavorites.contains(item.id) }
        .onChangeCompat(of: item.id) { _, id in saved = DcconFavorites.contains(id) }
        .onReceive(NotificationCenter.default.publisher(for: DcconOrderStore.changed)) { _ in saved = DcconFavorites.contains(item.id) }
        .sheet(isPresented: $starring) { DcconStarSheet(item: item) }
    }
}

/// 스티커 하나를 어느 폴더에 담을지 (폴더가 없으면 여기서 만듦)
struct DcconStarSheet: View {
    let item: DcconItem
    @Environment(\.dismiss) private var dismiss
    @State private var folders = DcconFavorites.folders
    @State private var newName = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if !folders.isEmpty {
                    Section("폴더") {
                        ForEach(folders) { f in
                            let has = f.items.contains { $0.id == item.id }
                            Button {
                                if has { DcconFavorites.remove(item.id, from: f.id) }
                                else { message = DcconFavorites.add(item, to: f.id) }
                                folders = DcconFavorites.folders
                            } label: {
                                HStack {
                                    Image(systemName: has ? "star.fill" : "star").foregroundStyle(has ? Color.yellow : Color.secondary)
                                    Text("\(f.name) (\(f.items.count)/\(DcconFavorites.maxItems))").foregroundStyle(.primary)
                                }
                            }
                            .accessibilityLabel("\(f.name) \(has ? "에서 빼기" : "에 담기")")
                        }
                    }
                }
                if folders.count < DcconFavorites.maxFolders {
                    Section("새 폴더") {
                        TextField("폴더명 (\(DcconFavorites.maxName)자까지)", text: $newName)
                            .autocorrectionDisabled()
                            .onSubmit { create() }
                        Button("만들고 담기") { create() }
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("즐겨찾기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() }.fontWeight(.bold) } }
            .alert("즐겨찾기", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundCompat(Color(uiColor: .systemGroupedBackground))
    }

    private func create() {
        message = DcconFavorites.create(newName, with: item)
        if message == nil { newName = "" }
        folders = DcconFavorites.folders
    }
}

// MARK: - 디시콘 설정 화면의 '즐겨찾기' 섹션

struct DcconFavoriteSection: View {
    /// 편집 창·안내는 목록 바깥(DcconFavoriteSheets)에서 띄움: Section에 붙이면 줄마다 붙어 창이 겹쳐 닫힘
    @Binding var editing: DcconFavoriteFolder?
    @Binding var message: String?
    @State private var folders = DcconFavorites.folders

    var body: some View {
        Section {
            ForEach(folders) { f in
                HStack(spacing: 12) {
                    Button { toggle(f) } label: {
                        Image(systemName: f.visible ? "checkmark.square.fill" : "square")
                            .font(.system(size: 20))
                            .foregroundStyle(f.visible ? DCTheme.accent : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(f.name) \(f.visible ? "표시" : "숨김")")
                    Image(systemName: "folder.fill").foregroundStyle(DCTheme.accent).frame(width: 32)
                    Text("\(f.name) (\(f.items.count)/\(DcconFavorites.maxItems))").lineLimit(1)
                    Spacer()
                    Button("편집") { editing = f }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("\(f.name) 편집")
                }
            }
            .onMove { from, to in
                folders.move(fromOffsets: from, toOffset: to)
                DcconFavorites.folders = folders
            }
            Button {
                if folders.count >= DcconFavorites.maxFolders { message = "폴더는 \(DcconFavorites.maxFolders)개까지 만들 수 있어요." }
                else { editing = DcconFavoriteFolder(name: "") }
            } label: {
                Label("폴더 추가", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        } header: {
            Text("즐겨찾기")
        } footer: {
            Text("이 기기에만 저장되고 바로 반영돼요. 체크한 폴더는 디시콘 창에서 '최근 사용' 다음에 나와요.")
        }
        .onReceive(NotificationCenter.default.publisher(for: DcconOrderStore.changed)) { _ in folders = DcconFavorites.folders }
    }

    private func toggle(_ f: DcconFavoriteFolder) {
        guard let at = folders.firstIndex(where: { $0.id == f.id }) else { return }
        folders[at].visible.toggle()
        DcconFavorites.folders = folders
    }
}

/// 즐겨찾기 섹션이 띄우는 폴더 편집 창과 안내 (목록 전체에 한 번만 붙임)
struct DcconFavoriteSheets: ViewModifier {
    let model: WebViewModel
    @Binding var editing: DcconFavoriteFolder?
    @Binding var message: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { f in DcconFolderEditor(folder: f, model: model) }
            .alert("즐겨찾기", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
    }
}

// MARK: - 폴더 편집

struct DcconFolderEditor: View {
    let model: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DcconFavoriteFolder
    @State private var adding = false
    @State private var confirmDelete = false
    @State private var message: String?
    private let isNew: Bool

    init(folder: DcconFavoriteFolder, model: WebViewModel) {
        self.model = model
        _draft = State(initialValue: folder)
        isNew = !DcconFavorites.folders.contains { $0.id == folder.id }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("폴더명") {
                    TextField("폴더명 (\(DcconFavorites.maxName)자까지)", text: $draft.name)
                        .autocorrectionDisabled()
                }
                Section {
                    ForEach(draft.items) { it in
                        HStack(spacing: 12) {
                            Button { draft.items.removeAll { $0.id == it.id } } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(it.alt) 빼기")
                            DcconThumb(url: URL(string: it.src)).frame(width: 40, height: 40)
                            Text(it.alt.isEmpty ? "디시콘" : it.alt).lineLimit(1)
                            Spacer()
                        }
                    }
                    .onMove { draft.items.move(fromOffsets: $0, toOffset: $1) }
                    Button { adding = true } label: {
                        Label("디시콘 추가 (\(draft.items.count)/\(DcconFavorites.maxItems))", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
                if !isNew {
                    Section {
                        Button("폴더 삭제", role: .destructive) { confirmDelete = true }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(isNew ? "폴더 추가" : "폴더 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { save() }.fontWeight(.bold) }
            }
            .confirmationDialog("'\(draft.name)' 폴더를 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("삭제", role: .destructive) {
                    DcconFavorites.folders.removeAll { $0.id == draft.id }
                    dismiss()
                }
            }
            .alert("즐겨찾기", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
        .interactiveDismissDisabled()
        .presentationBackgroundCompat(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $adding) {
            DcconStickerChooser(model: model, chosen: $draft.items)
        }
    }

    private func save() {
        if let problem = DcconFavorites.nameProblem(draft.name, excluding: draft.id) { message = problem; return }
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = DcconFavorites.folders
        if let at = list.firstIndex(where: { $0.id == draft.id }) { list[at] = draft }
        else if list.count < DcconFavorites.maxFolders { list.append(draft) }
        else { message = "폴더는 \(DcconFavorites.maxFolders)개까지 만들 수 있어요."; return }
        DcconFavorites.folders = list
        dismiss()
    }
}

/// 쓰는 중인 디시콘 팩에서 폴더에 담을 스티커 고르기 (다시 누르면 빼기)
struct DcconStickerChooser: View {
    let model: WebViewModel
    @Binding var chosen: [DcconFavoriteItem]
    @Environment(\.dismiss) private var dismiss
    @State private var tabs: [DcconTab] = []
    @State private var current = ""
    @State private var items: [DcconItem] = []
    @State private var loading = true
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tabs) { t in
                                Button { select(t) } label: {
                                    DcconTabIcon(tab: t)
                                        .frame(width: 36, height: 36)
                                        .padding(5)
                                        .background(current == t.idx ? DCTheme.accent.opacity(0.18) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(t.idx == "0" ? "최근 사용" : t.name)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    Divider()
                }
                ScrollView {
                    if loading {
                        ProgressView().padding(40)
                    } else if items.isEmpty {
                        Text("디시콘 목록을 불러오지 못했거나 비어 있어요").foregroundStyle(.secondary).padding(40)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                            ForEach(items) { it in
                                let picked = chosen.contains { $0.id == it.id }
                                Button { toggle(it) } label: {
                                    DcconThumb(url: it.src, animated: true)
                                        .frame(width: 72, height: 72)
                                        .overlay(alignment: .topTrailing) {
                                            if picked {
                                                Image(systemName: "checkmark.circle.fill").font(.system(size: 20))
                                                    .foregroundStyle(.white, DCTheme.accent)
                                            }
                                        }
                                        .opacity(picked ? 0.65 : 1)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(it.alt)
                                .accessibilityAddTraits(picked ? .isSelected : [])
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .navigationTitle("\(chosen.count)/\(DcconFavorites.maxItems)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() }.fontWeight(.bold) } }
            .alert("즐겨찾기", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
        .presentationBackgroundCompat(Color(uiColor: .systemBackground))
        .task {
            guard tabs.isEmpty else { return }
            if let r = await model.dcconTabs() {
                tabs = r.tabs
                current = r.current.isEmpty ? (r.tabs.first?.idx ?? "") : r.current
                items = r.items
            }
            loading = false
        }
    }

    private func select(_ t: DcconTab) {
        guard t.idx != current else { return }
        current = t.idx
        loading = true
        Task {
            let list = await model.dcconItems(t)
            guard current == t.idx else { return }
            items = list
            loading = false
        }
    }

    private func toggle(_ it: DcconItem) {
        if chosen.contains(where: { $0.id == it.id }) { chosen.removeAll { $0.id == it.id }; return }
        guard chosen.count < DcconFavorites.maxItems else { message = "한 폴더에는 \(DcconFavorites.maxItems)개까지 담을 수 있어요."; return }
        guard !it.pkg.isEmpty, !it.detail.isEmpty, let src = it.src?.absoluteString else { return }
        chosen.append(DcconFavoriteItem(pkg: it.pkg, detail: it.detail, alt: it.alt, src: src))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
