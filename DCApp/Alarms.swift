import SwiftUI
import Combine

/// 디시 알림 (내 글·댓글에 달린 댓글 등) — 디시 모바일이 화면 아래에 띄우는 알림 배너와 같은 데이터
/// 페이지가 몰래 불러오는 /alarm/notification 응답을 가로채서 쌓아 둠 → 하단 바 '갤러리' 창의 '알림' 탭
struct AlarmItem: Codable, Identifiable, Hashable {
    let galleryID: String
    let postNo: Int
    let commentNo: Int?
    let type: String
    let subject: String
    var receivedAt: Date
    var read: Bool = false
    /// PC 알림 목록: 댓글 번호가 없는 알림은 같은 글의 새 알림을 시각으로 구분
    var stamp: Int? = nil
    /// PC 알림 목록에서 받은 것 (nil = 모바일). 두 곳은 종류·시각 표기가 달라 같은 알림을 글·댓글 번호로 맞춰 봄
    var pc: Bool? = nil

    /// 같은 알림인지
    func isSame(as o: AlarmItem) -> Bool {
        if id == o.id { return true }
        guard (pc ?? false) != (o.pc ?? false), DCGalleryID.bare(galleryID) == DCGalleryID.bare(o.galleryID),
              postNo == o.postNo, commentNo == o.commentNo else { return false }
        return commentNo != nil || abs(receivedAt.timeIntervalSince(o.receivedAt)) < 600
    }

    var id: String { "\(galleryID)-\(postNo)-\(commentNo ?? 0)-\(type)" + (stamp.map { "-\($0)" } ?? "") }

    var url: URL {
        // 미니(mi$)·인물(pr$) 갤러리 주소도, 갤로그 알림(G)은 갤로그 주소로
        DCGalleryID.alarmURL(galleryID, no: postNo, comment: commentNo, type: type)
    }

    var title: String {
        if type == "G" { return "갤로그" }
        return commentNo != nil ? "새 댓글" : "알림"
    }
}

/// 컨트롤바의 메뉴와 접힌 버튼이 같은 읽음 상태를 구독한다.
struct ControlUnreadDot: View {
    @ObservedObject private var alarms = AlarmStore.shared

    var body: some View {
        if alarms.unreadCount > 0 {
            Circle()
                .fill(Color(red: 1, green: 0.16, blue: 0.2))
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.25))
                .frame(width: 10, height: 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

@MainActor
final class AlarmStore: ObservableObject {
    static let shared = AlarmStore()
    private let key = "alarmItems"

    @Published private(set) var items: [AlarmItem] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(items) { Profile.defaults.set(data, forKey: key) }
        }
    }

    var unreadCount: Int { items.filter { !$0.read }.count }

    /// 방금 새로 들어온 알림 (앱 사용 중 화면 위 배너용). more: 같이 들어온 나머지 개수
    @Published var incoming: (item: AlarmItem, more: Int)?
    static let bannerKey = "alarmBanner"
    static var bannerEnabled: Bool { Profile.defaults.object(forKey: bannerKey) as? Bool ?? true }
    /// 새 알림이 온 글이 보고 있는 목록에 있으면 갱신·강조 (AppRouter가 목록 화면을 선택)
    static let listRefreshKey = "alarmListRefresh"
    static var listRefreshEnabled: Bool { Profile.defaults.object(forKey: listRefreshKey) as? Bool ?? true }
    /// 처음 들어온 알림만 보냄 (이미 있는 알림은 다시 보내지 않음)
    let arrived = PassthroughSubject<[AlarmItem], Never>()

    private init() {
        // 베타(API 전용): 예전 웹 수집 알람을 한 번 비우고, API에서 받은 것만 씁니다
        if !Profile.defaults.bool(forKey: "alarmApiOnlyV1") {
            Profile.defaults.set(true, forKey: "alarmApiOnlyV1")
            Profile.defaults.removeObject(forKey: key)
            Profile.defaults.removeObject(forKey: skippedKey)
            return
        }
        if let data = Profile.defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([AlarmItem].self, from: data) {
            items = saved
        }
    }

    /// 차단한 사람이 보낸 것이라 버린 알림 (디시가 같은 알림을 계속 다시 보내서, 다시 확인하지 않게 기억)
    private let skippedKey = "alarmSkipped"
    private lazy var skipped: [String] = Profile.defaults.stringArray(forKey: skippedKey) ?? []
    /// 작성자를 확인하는 중인 알림
    private var checking = Set<String>()

    /// 받은 알림 중 아직 모르는 것(이미 쌓였거나, 버렸거나, 확인 중인 것 제외)
    func candidates(_ raw: [[String: Any]]) -> [AlarmItem] {
        let known = Set(skipped).union(checking)
        var out: [AlarmItem] = []
        for item in parse(raw) where !known.contains(item.id) && !items.contains(where: item.isSame) && !out.contains(where: item.isSame) {
            out.append(item)
        }
        checking.formUnion(out.map(\.id))
        return out
    }

    /// 작성자 확인을 마친 알림: 통과한 건 쌓고, 차단된 건 기억해 두고 버림
    func finishCheck(keep: [AlarmItem], skip: [AlarmItem]) {
        checking.subtract(keep.map(\.id)); checking.subtract(skip.map(\.id))
        if !skip.isEmpty {
            skipped = Array((skip.map(\.id) + skipped).prefix(500))
            Profile.defaults.set(skipped, forKey: skippedKey)
        }
        insert(keep)
    }

    private func parse(_ raw: [[String: Any]]) -> [AlarmItem] {
        func int(_ v: Any?) -> Int? {
            if let n = v as? NSNumber { return n.intValue }
            if let s = v as? String { return Int(s) }
            return nil
        }
        var out: [AlarmItem] = []
        for d in raw {
            guard let gid = d["gallery_id"] as? String, let no = int(d["gallery_no"]) else { continue }
            let subject = (d["subject"] as? String ?? "")
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#039;", with: "'")
                .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
            let rawCno = int(d["comment_no"]) ?? int(d["fcno"]) ?? int(d["c_no"]) ?? int(d["cno"]) ?? int(d["reply_no"])
            let cno = rawCno.flatMap { $0 > 0 ? $0 : nil }
            let time = int(d["time"]) ?? 0
            let item = AlarmItem(galleryID: gid, postNo: no, commentNo: cno,
                                 type: d["type"] as? String ?? "", subject: subject,
                                 receivedAt: time > 0 ? Date(timeIntervalSince1970: TimeInterval(time)) : Date(),
                                 stamp: cno == nil && time > 0 ? time : nil, pc: (d["pc"] as? Bool) == true ? true : nil)
            out.append(item)
        }
        return out
    }

    /// PC 알림 목록은 지난 알림까지 다 옴 → 처음 확인하기 전 것은 배너 없이 읽은 상태로 쌓고, 새 것만 돌려줌
    func takeOld(_ raw: [[String: Any]]) -> [[String: Any]] {
        let sinceKey = "alarmPCSince"
        var since = Profile.defaults.double(forKey: sinceKey)
        if since == 0 {
            since = Date().timeIntervalSince1970 - 600
            Profile.defaults.set(since, forKey: sinceKey)
        }
        func isOld(_ d: [String: Any]) -> Bool {
            let t = (d["time"] as? NSNumber)?.doubleValue ?? 0
            return t > 0 && t < since
        }
        let old = parse(raw.filter(isOld)).filter { a in !items.contains(where: a.isSame) }.map { a in var x = a; x.read = true; return x }
        if !old.isEmpty { items = Array((items + old).prefix(300)) }
        return raw.filter { !isOld($0) }
    }

    /// 페이지에서 받은 알림 목록을 작성자 확인 없이 바로 쌓기 (이미 있는 건 건너뜀, 새것은 맨 위에)
    func add(_ raw: [[String: Any]]) {
        insert(candidates(raw))
        checking.removeAll()
    }

    private func insert(_ incomingItems: [AlarmItem]) {
        let new = incomingItems.filter { a in !items.contains(where: a.isSame) }
        guard !new.isEmpty else { return }
        var list = new + items
        if list.count > 300 { list.removeLast(list.count - 300) }
        items = list
        arrived.send(new)
        if Self.bannerEnabled, let first = new.first { incoming = (first, new.count - 1) }
    }

    /// 이 글·댓글의 알림이 앱 알림 창에 이미 있는지
    func has(galleryID: String, postNo: Int, commentNo: Int?) -> Bool {
        let g = DCGalleryID.bare(galleryID)
        return items.contains { DCGalleryID.bare($0.galleryID) == g && $0.postNo == postNo && $0.commentNo == commentNo }
    }

    func markRead(_ item: AlarmItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }), !items[i].read else { return }
        items[i].read = true
    }

    /// 이 글에 달린 알림 전부 읽음으로 (배너를 눌러 들어가거나, 다른 길로 그 글을 열었을 때)
    func markRead(galleryID: String, postNo: Int) {
        let g = DCGalleryID.bare(galleryID)       // 알림은 mi$갤ID, 글 주소는 갤ID
        guard items.contains(where: { !$0.read && DCGalleryID.bare($0.galleryID) == g && $0.postNo == postNo }) else { return }
        items = items.map { a in
            var x = a
            if DCGalleryID.bare(a.galleryID) == g && a.postNo == postNo { x.read = true }
            return x
        }
    }

    /// 베타: 공식 앱 API 알림함(type I)을 받아 앱 알림 목록에 합칩니다. 새로 추가된 개수를 돌려줍니다.
    @discardableResult
    func refreshFromAPI() async -> Int {
        guard CredentialStore.currentAccountID != nil,
              let raw = await DCAPIBridge.shared.fetchAlarmMessages(type: "I") else { return 0 }
        var mapped: [AlarmItem] = []
        for d in raw {
            let gid = DCJson.str(d["gallery_id"])
            guard !gid.isEmpty else { continue }
            let no = DCJson.int(d["content_no"])
            let cno = DCJson.int(d["comment_no"])
            let type = DCJson.str(d["type"])
            let title = DCJson.str(d["title"])
            let message = DCJson.str(d["message"])
            let subject = title.isEmpty ? message : title
            mapped.append(AlarmItem(galleryID: gid, postNo: no, commentNo: cno > 0 ? cno : nil,
                                    type: type.isEmpty ? DCJson.str(d["alarm_type"]) : type,
                                    subject: subject, receivedAt: Date()))
        }
        let before = items.count
        insert(mapped)
        return items.count - before
    }

    func markAllRead() { items = items.map { var x = $0; x.read = true; return x } }
    func remove(at offsets: IndexSet) { items.remove(atOffsets: offsets) }
    func removeAll() { items = [] }
}

/// 갤러리 창 → 알림 탭
struct AlarmsList: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject private var store = AlarmStore.shared
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        List {
            ForEach(store.items) { a in
                Button {
                    store.markRead(a)
                    router.open(a.url)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(a.read ? Color.clear : DCTheme.accent)
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(a.subject.isEmpty ? "(제목 없음)" : a.subject)
                                .foregroundStyle(a.read ? .secondary : .primary)
                                .lineLimit(2)
                            Text("\(a.title) · \(a.galleryID) · \(a.receivedAt.shortKorean)")
                                .font(fonts.styleFont(.caption))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())      // 글자가 없는 오른쪽 빈 곳도 눌리게
                }
                .buttonStyle(.plain)                // 시트 안에서 버튼 글자가 전부 파란 링크색으로 칠해지지 않게
            }
            .onDelete { store.remove(at: $0) }
        }
        .overlay {
            if store.items.isEmpty {
                EmptyStateView("받은 알림이 없어요", systemImage: "bell",
                                       description: Text("로그인한 상태로 디시를 보는 동안 내 글·댓글에 달린 새 댓글 알림이 여기에 쌓여요."))
            }
        }
    }
}


/// 배너의 표시·해제와 애니메이션이 양쪽 브라우저를 감싼 RootView까지 갱신하지 않게 분리한다.
struct AlarmBannerOverlay: View {
    @ObservedObject private var alarms = AlarmStore.shared
    let onOpen: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let inc = alarms.incoming {
                AlarmBanner(item: inc.item, more: inc.more, onTap: {
                    alarms.markRead(inc.item)
                    if inc.item.type != "G" {
                        alarms.markRead(galleryID: inc.item.galleryID, postNo: inc.item.postNo)
                    }
                    onOpen(inc.item.url)
                    alarms.incoming = nil
                }, onClose: { alarms.incoming = nil })
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(inc.item.id)
            }
        }
        .animation(.spring(duration: 0.35), value: alarms.incoming?.item.id)
        .task(id: alarms.incoming?.item.id) {
            guard let id = alarms.incoming?.item.id else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, alarms.incoming?.item.id == id { alarms.incoming = nil }
        }
    }
}

/// 앱 사용 중 새 알림이 오면 화면 위에 잠깐 뜨는 배너 (누르면 그 글로, 위로 밀면 닫힘)
struct AlarmBanner: View {
    @ObservedObject var fonts = FontStore.shared
    let item: AlarmItem
    let more: Int
    let onTap: () -> Void
    let onClose: () -> Void
    @State private var dragY: CGFloat = 0

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.badge.fill")
                .font(.title3)
                .foregroundStyle(DCTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title + (more > 0 ? " 외 \(more)개" : ""))
                    .font(fonts.styleFont(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(item.subject.isEmpty ? item.galleryID : item.subject)
                    .font(fonts.styleFont(.subheadline, weight: .medium))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(.horizontal, 12)
        .offset(y: min(0, dragY))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .gesture(
            DragGesture()
                .onChanged { dragY = $0.translation.height }
                .onEnded { v in
                    if v.translation.height < -30 { onClose() } else { withAnimation(.spring) { dragY = 0 } }
                }
        )
    }
}
