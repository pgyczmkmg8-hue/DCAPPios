import SwiftUI

// MARK: - 부채꼴 컨트롤바 (실험)
// 모서리의 버튼 하나를 중심으로 90° 부채꼴이 펼쳐짐. 6칸씩 고정된 묶음(마지막 묶음은 남는 칸이 빔), 위아래로 쓸면 다음 묶음.
// 버튼을 누른 채 칸 쪽으로 당겼다가 떼면 바로 실행. 당긴 채 맨 위 칸에서 맨 아래 칸까지 빠르게 훑으면 다른 묶음

struct FanItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var iconView: AnyView? = nil      // 계정 사진·색처럼 아이콘을 직접 그릴 때
    var tint: Color? = nil
    var iconTint: Color? = nil      // 아이콘만 물들일 때 (글자는 기본색). 가리키는 중에는 흰색
    var selected = false
    var enabled = true
    /// 눌러서 실행할 때 빠르게 두 번 누르기가 있는 칸 (검색·글쓰기)
    var doubleTap = false
    var blank = false      // 이 화면에 없는 항목의 빈 자리 (뒤 칸이 당겨지지 않게)
    var gone = false       // 자리째 빠진 항목 (홈의 새로고침). 그 묶음은 남은 칸이 넓어짐
    let action: () -> Void

    static func empty(_ id: String) -> FanItem { FanItem(id: id, title: "", icon: "", enabled: false, blank: true) {} }
    static func removed(_ id: String) -> FanItem { FanItem(id: id, title: "", icon: "", enabled: false, blank: true, gone: true) {} }
}

extension Array where Element == FanItem {
    /// 한 묶음(6개씩)에 놓을 칸. 보통은 6칸 고정(모자라면 빈 칸), 자리째 빠진 항목이 있는 화면(홈)은 있는 것만
    func slots(page: Int) -> [FanItem] {
        var list = self[Swift.min(page * 6, count)..<Swift.min(page * 6 + 6, count)].filter { !$0.gone }
        if !contains(where: \.gone) {
            while list.count < 6 { list.append(.empty("pad-\(page)-\(list.count)")) }
        }
        return list
    }
}

/// 부채꼴의 칸 순서 (일반 컨트롤바 순서와 별개로 저장)
enum FanOrder: String, CaseIterable, Identifiable {
    case account, gallery, recommend, search, write, vpn, refresh, more, block, keep, namu, share, dark
    var id: String { rawValue }
    static let key = "controlBarFanOrder"
    var title: String {
        switch self {
        case .account: "로그인 / 계정"
        case .gallery: "메뉴 (갤러리·기록)"
        case .recommend: "개념글 / 전체글 / 댓글작성"
        case .search: "검색"
        case .write: "글쓰기"
        case .vpn: "VPN (버튼 옵션을 켰을 때)"
        case .refresh: "새로고침"
        case .more: "설정 (⋮) / 홈"
        case .block: "차단·메모"
        case .keep: "즐겨찾기 / 보관함"
        case .namu: "나무위키"
        case .share: "링크 공유"
        case .dark: "다크모드 (칸이 남을 때)"
        }
    }
    var icon: String {
        switch self {
        case .account: "person.crop.circle"
        case .gallery: "square.stack"
        case .recommend: "star"
        case .search: "magnifyingglass"
        case .write: "square.and.pencil"
        case .vpn: "lock.shield"
        case .refresh: "arrow.clockwise"
        case .more: "ellipsis"
        case .block: "hand.raised"
        case .keep: "folder.badge.plus"
        case .namu: "text.book.closed"
        case .share: "link"
        case .dark: "moon"
        }
    }
    /// 저장된 순서 → 목록. 빠진 칸은 뒤에 붙이고, 모르는 이름은 버림 (비어 있으면 기본 순서)
    static func order(from raw: String) -> [FanOrder] {
        var list: [FanOrder] = []
        for part in raw.split(separator: ",") {
            if let item = FanOrder(rawValue: String(part)), !list.contains(item) { list.append(item) }
        }
        for item in allCases where !list.contains(item) { list.append(item) }
        return list
    }
}

/// 기본 배치의 치수 (pt)
private enum FanMetrics {
    static let button: CGFloat = 56
    static let inner: CGFloat = 68
    static let outer: CGFloat = 236
    static let iconRadius: CGFloat = 200      // 칸의 바깥 원호 가까이
    static let corner: CGFloat = 24           // 부채꼴 바깥 모서리
    static let innerCorner: CGFloat = 10
    static let popOut: CGFloat = 20           // 가리키는 칸이 바깥으로 튀어나오는 길이
    static let dotRadius: CGFloat = 93
    static let perPage = 6
    // 칸은 부채꼴(90…180°) 안쪽의 91…173°에 놓음: 맨 아래 칸의 글자가 아래 테두리에 붙지 않게
    static let firstAngle: Double = 91, lastAngle: Double = 173
    /// 안쪽 원호의 묶음 점 사이 각도 (누를 수 있게 넉넉히)
    static let dotStep: Double = 23
}

/// 버튼 가운데에서 본 각도(도): 90 = 위, 180 = 왼쪽. 좌우반전이면 0 = 오른쪽
/// flipped = 버튼을 높이 올려 부채꼴을 아래로 펼침 (위아래 거울)
private func fanOffset(_ degrees: Double, _ radius: CGFloat, mirrored: Bool, flipped: Bool) -> CGSize {
    let a = (mirrored ? 180 - degrees : degrees) * .pi / 180
    return CGSize(width: radius * cos(a), height: (flipped ? radius : -radius) * sin(a))
}

/// 원호를 따라 움직이게 (자리를 직선으로 잇지 않고 각도를 움직임)
private struct ArcPosition: ViewModifier, Animatable {
    var degrees: Double
    let radius: CGFloat
    let mirrored: Bool
    let flipped: Bool
    let step: Double
    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }
    func body(content: Content) -> some View {
        // 90…180 밖으로 나가는 칸은 옅어지며 사라짐
        let outside = max(90 - degrees, degrees - 180, 0)
        content
            .offset(fanOffset(degrees, radius, mirrored: mirrored, flipped: flipped))
            .opacity(max(0, 1 - outside / (step / 2)))
    }
}

/// 모서리를 둥글린 고리 조각. 각도는 버튼에서 본 각도(90 = 위, 180 = 왼쪽)
private struct RoundedSector: Shape {
    let center: CGPoint
    let mirrored: Bool
    var flipped = false
    var from: Double = 90
    var to: Double = 180
    var inner: CGFloat = FanMetrics.inner
    var outer: CGFloat
    var corner: CGFloat = FanMetrics.corner
    var animatableData: CGFloat {
        get { outer }
        set { outer = newValue }
    }
    func path(in rect: CGRect) -> Path {
        // 화면 좌표의 각도(오른쪽 0, 시계 방향)로 바꿈
        var a = (mirrored ? 180 + from : 360 - to) * .pi / 180
        var b = (mirrored ? 180 + to : 360 - from) * .pi / 180
        if flipped { (a, b) = (2 * .pi - b, 2 * .pi - a) }
        func pt(_ r: CGFloat, _ angle: Double) -> CGPoint { CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle)) }
        let c = min(corner, (outer - inner) / 2, inner * (b - a) / 2)
        let ci = min(FanMetrics.innerCorner, c)
        let dOut = Double(c / outer), dIn = Double(ci / inner)
        var p = Path()
        p.move(to: pt(outer, a + dOut))
        p.addArc(center: center, radius: outer, startAngle: .radians(a + dOut), endAngle: .radians(b - dOut), clockwise: false)
        p.addQuadCurve(to: pt(outer - c, b), control: pt(outer, b))
        p.addLine(to: pt(inner + ci, b))
        p.addQuadCurve(to: pt(inner, b - dIn), control: pt(inner, b))
        p.addArc(center: center, radius: inner, startAngle: .radians(b - dIn), endAngle: .radians(a + dIn), clockwise: true)
        p.addQuadCurve(to: pt(inner + ci, a), control: pt(inner, a))
        p.addLine(to: pt(outer - c, a))
        p.addQuadCurve(to: pt(outer, a + dOut), control: pt(outer, a))
        p.closeSubpath()
        return p
    }
}

struct FanBar: View {
    let items: [FanItem]
    let mirrored: Bool
    /// 모서리에서 버튼까지의 여백
    let sidePadding: CGFloat
    let bottomPadding: CGFloat
    @Binding var open: Bool
    /// 지금 묶음
    @State private var page = 0
    /// 빠른 쓸기: 맨 위 칸에 있는지, 거기서 벗어난 시각
    @State private var onTop = false
    @State private var leftTopAt: Date?
    /// 쓸어서 묶음을 넘긴 직후: 넘길 때의 끝 칸. 손가락이 끝 쪽에 남아 있는 동안은 고르지 않음
    @State private var sweptEnd: Int?
    @State private var lockedUntil = Date.distantPast
    @State private var dialTask: Task<Void, Never>?
    @State private var dialDirection = 0
    /// 버튼 가운데 (이 막대 화면 좌표)
    @State private var centerPoint = CGPoint.zero
    private static let space = "fanbar"
    /// 버튼을 올려 둔 높이 (저장값 / 옮기는 중인 값)
    @AppStorage(ButtonLift.key, store: Profile.defaults) private var savedLift = 0.0
    @State private var liftDraft: CGFloat?
    @State private var liftStart: CGFloat?
    /// 옮기기 시작한 순간까지 손가락이 움직인 거리 (그만큼 빼야 버튼이 튀지 않음), 그리고 지금 거리
    @State private var liftBase: CGFloat = 0
    @State private var dragHeight: CGFloat = 0
    /// 이 화면 높이와, 위에 자리가 모자라 아래로 펼치는지
    @State private var areaHeight: CGFloat = 0
    private var lift: CGFloat {
        ButtonLift.clamped(liftDraft ?? savedLift, height: areaHeight, bottomPadding: bottomPadding, button: FanMetrics.button)
    }
    private var flipped: Bool {
        areaHeight - bottomPadding - lift - FanMetrics.button / 2 < FanMetrics.outer + 24 && lift > areaHeight / 3
    }
    /// 당기는 중에 가리키는 칸 (이 묶음 안 순서)
    @State private var hover: Int?
    @State private var pulling = false
    /// 누르기 시작할 때 이미 열려 있었는지 (다시 누르면 닫기)
    @State private var wasOpen = false
    @State private var touching = false
    /// 두 번 누를 수 있는 칸을 한 번 누른 뒤, 두 번째 탭을 기다리는 동안
    @State private var waitingID: String?
    @State private var waitingTask: Task<Void, Never>?
    /// 칸 위에서 쓸었던 시각 (쓸기를 뗄 때 그 칸이 눌리지 않게)
    @State private var swipedAt = Date.distantPast
    /// 묶음을 넘기는 방법 안내를 본 적이 있는지 (처음 한 번만)
    @AppStorage("fanPagerHintSeen", store: Profile.defaults) private var hintSeen = false

    private var pages: Int { max(1, (items.count + FanMetrics.perPage - 1) / FanMetrics.perPage) }
    /// 지금 묶음의 칸 (위에서부터)
    private var slots: [FanItem] { items.slots(page: page) }
    private var slotCount: Int { Swift.max(slots.count, 1) }
    /// 칸 하나의 각도
    private var step: Double { (FanMetrics.lastAngle - FanMetrics.firstAngle) / Double(slotCount) }
    /// 지금 묶음에서 항목이 있는 마지막 칸
    private var lastSlot: Int {
        slots.lastIndex { !$0.blank } ?? 0
    }
    private var extent: CGFloat { FanMetrics.outer + FanMetrics.button }

    var body: some View {
        ZStack(alignment: mirrored ? .bottomLeading : .bottomTrailing) {
            if open {
                // 바깥을 누르면 닫음. 위·아래 끝 바깥에 손가락을 대고 있으면 한 칸씩 돌아감
                Color.black.opacity(0.12)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                            .onChanged { v in
                                let z = zone(at: v.location)
                                if !pulling, z == .up || z == .down { pulling = true }
                                if pulling { track(z) }
                            }
                            .onEnded { v in
                                if pulling { release(zone(at: v.location)) } else { close() }
                                stopDial(); resetSweep(); pulling = false; hover = nil
                            }
                    )
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .accessibilityLabel("부채꼴 닫기")
            }
            ZStack {
                if open { fan.transition(.scale(scale: 0.4, anchor: mirrored ? .bottomLeading : .bottomTrailing).combined(with: .opacity)) }
                if open && pages > 1 && !hintSeen && !pulling {
                    Label("위아래로 쓸거나 점을 누르면 더 있어요", systemImage: "arrow.up.and.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(DCTheme.navy, in: Capsule())
                        .fixedSize()
                        .position(x: mirrored ? center.x + 96 : center.x - 96, y: center.y + (flipped ? 1 : -1) * (FanMetrics.outer + 24))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                mainButton
                    .position(center)
            }
            .frame(width: extent, height: extent)
            .background {
                GeometryReader { g in
                    let f = g.frame(in: .named(Self.space))
                    Color.clear
                        .onAppear { centerPoint = CGPoint(x: f.minX + center.x, y: f.minY + center.y) }
                        .onChangeCompat(of: f) { _, f in centerPoint = CGPoint(x: f.minX + center.x, y: f.minY + center.y) }
                }
            }
            .padding(mirrored ? .leading : .trailing, sidePadding)
            // 아래로 펼칠 때는 틀이 버튼에서 아래로 뻗으므로 그만큼 내림
            .padding(.bottom, bottomPadding + lift - (flipped ? extent - FanMetrics.button : 0))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: mirrored ? .bottomLeading : .bottomTrailing)
        .coordinateSpace(name: Self.space)
        .background {
            GeometryReader { g in
                Color.clear
                    .onAppear { areaHeight = g.size.height }
                    .onChangeCompat(of: g.size.height) { _, h in areaHeight = h }
            }
        }
        .onChangeCompat(of: items.count) { _, _ in page = min(page, pages - 1) }
        .onChangeCompat(of: open) { _, on in ControlBarLog.add("부채꼴 \(on ? "열림" : "닫힘")") }
        .onDisappear { ControlBarLog.add("부채꼴 사라짐"); stopDial(); stopWaiting(); liftDraft = nil; liftStart = nil }
    }

    private var centerInset: CGSize { CGSize(width: FanMetrics.button / 2, height: FanMetrics.button / 2) }
    /// 부채꼴 틀 안에서 버튼 가운데
    private var center: CGPoint {
        CGPoint(x: mirrored ? centerInset.width : extent - centerInset.width, y: flipped ? centerInset.height : extent - centerInset.height)
    }

    private var fan: some View {
        let sector = RoundedSector(center: center, mirrored: mirrored, flipped: flipped, outer: FanMetrics.outer)
        return ZStack {
            background(sector)
            // 칸 구분선
            Path { p in
                for i in 1..<Swift.max(slotCount, 2) where i < slotCount {
                    let d = FanMetrics.firstAngle + step * Double(i)
                    let a = fanOffset(d, FanMetrics.inner + 52, mirrored: mirrored, flipped: flipped), b = fanOffset(d, FanMetrics.outer - 18, mirrored: mirrored, flipped: flipped)
                    p.move(to: CGPoint(x: center.x + a.width, y: center.y + a.height))
                    p.addLine(to: CGPoint(x: center.x + b.width, y: center.y + b.height))
                }
            }
            .stroke(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            // 가리키는 칸: 바깥으로 튀어나오는 색 조각
            ForEach(0..<slotCount, id: \.self) { slot in
                let on = hover == slot
                let start = FanMetrics.firstAngle + step * Double(slot)
                RoundedSector(center: center, mirrored: mirrored, flipped: flipped, from: start - 1.5, to: start + step + 1.5,
                              inner: FanMetrics.iconRadius - 56, outer: on ? FanMetrics.outer + FanMetrics.popOut : FanMetrics.outer - 8, corner: 16)
                    .fill(DCTheme.accent)
                    .shadow(color: .black.opacity(on ? 0.3 : 0), radius: 10, y: 3)
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(false)
            }
            ForEach(Array(items.enumerated()).filter { !$0.element.gone }, id: \.element.id) { index, item in
                let slot = slots.firstIndex { $0.id == item.id }
                // 지금 묶음은 위에서부터 차례로, 앞 묶음은 위 끝 너머, 뒤 묶음은 아래 끝 너머 (원호를 따라 들어오고 나감)
                let degrees = slot.map { FanMetrics.firstAngle + step * (Double($0) + 0.5) }
                    ?? (index / FanMetrics.perPage < page ? FanMetrics.firstAngle - step / 2 : FanMetrics.lastAngle + step / 2)
                let shown = slot != nil && !item.blank
                let lit = shown && hover == slot
                cell(item, highlighted: lit)
                    .allowsHitTesting(shown)
                    .accessibilityHidden(!shown)
                    .opacity(shown ? 1 : 0)
                    .modifier(ArcPosition(degrees: degrees, radius: FanMetrics.iconRadius + (lit ? 14 : 0), mirrored: mirrored, flipped: flipped, step: step))
                    .zIndex(lit ? 1 : 0)
                    .position(center)
            }
            // 안쪽 원호의 묶음 점: 누르면 그 묶음, 지금 묶음을 누르면 다음으로
            if pages > 1 {
                ForEach(0..<pages, id: \.self) { i in
                    let degrees = 135 + (Double(i) - Double(pages - 1) / 2) * FanMetrics.dotStep
                    Button { move(to: i == page ? (page + 1) % pages : i) } label: {
                        Circle()
                            .fill(i == page ? DCTheme.accent : Color.primary.opacity(0.28))
                            .frame(width: i == page ? 11 : 8, height: i == page ? 11 : 8)
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(fanOffset(degrees, FanMetrics.dotRadius, mirrored: mirrored, flipped: flipped))
                    .position(center)
                    .accessibilityLabel("\(i + 1)번째 묶음")
                    .accessibilityAddTraits(i == page ? .isSelected : [])
                }
            }
        }
        .animation(.spring(duration: 0.22), value: hover)
        .contentShape(sector)
        // 원호 방향(위아래)으로 쓸면 다음 묶음. 버튼 위에서 시작해도 쓸기로 처리.
        // highPriorityGesture는 칸의 빠른 두 번째 탭을 삼켜서 함께 받는 방식으로 두고, 쓸기 중 눌림은 tap에서 버림
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onChanged { _ in swipedAt = Date() }
                .onEnded { v in
                    swipedAt = Date()
                    let up = (flipped ? v.translation.height : -v.translation.height) + (mirrored ? -v.translation.width : v.translation.width)
                    if abs(up) > 24 { move(to: page + (up > 0 ? 1 : -1)) }
                }
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func background(_ sector: RoundedSector) -> some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: sector)
                .overlay(sector.stroke(Color.primary.opacity(0.1), lineWidth: 1))
        } else {
            sector.fill(.regularMaterial)
                .overlay(sector.stroke(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        }
    }

    private func cell(_ item: FanItem, highlighted: Bool) -> some View {
        Button { tap(item) } label: {
            VStack(spacing: 2) {
                Group {
                    if let view = item.iconView {
                        view
                    } else if let color = item.iconTint, !highlighted {
                        Image(systemName: item.icon).font(.system(size: 18, weight: .medium)).foregroundStyle(color)
                    } else {
                        Image(systemName: item.icon).font(.system(size: 18, weight: .medium))
                    }
                }
                .frame(height: 24)
                .overlay {
                    if item.id == "gallery" { ControlUnreadDot().offset(x: 11, y: -9) }
                }
                Text(item.title).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(highlighted ? Color.white : (item.tint ?? (item.selected ? DCTheme.accent : Color.primary)))
            .frame(width: 45, height: 44)
            .shadow(color: .black.opacity(highlighted ? 0.25 : 0), radius: 3, y: 1)
            .scaleEffect(highlighted ? 1.28 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.35)
        .accessibilityLabel(item.title)
    }

    private var mainButton: some View {
        Image(systemName: open ? "xmark" : "square.grid.2x2")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.primary)
            .frame(width: FanMetrics.button, height: FanMetrics.button)
            .modifier(FanButtonGlass())
            .contentShape(Circle())
            .modifier(ButtonLiftHighlight(active: liftStart != nil))
            .overlay(alignment: .topTrailing) {
                if !open { ControlUnreadDot().padding(5) }
            }
            .accessibilityLabel(open ? "부채꼴 닫기" : "부채꼴 열기")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("fanButton")
            .accessibilityAction { if open { close() } else { setOpen(true) } }
            .overlay(ButtonTouch(
                changed: { o, t in touchMoved(CGPoint(x: centerPoint.x + o.x, y: centerPoint.y + o.y), t) },
                held: { beginLift() },
                ended: { o, t, cancelled in
                    ControlBarLog.add("부채꼴 뗌 \(ControlBarLog.point(o)) 이동=\(Int(hypot(t.width, t.height))) 취소=\(cancelled) 당김=\(pulling) 열림=\(open) 눌기전=\(wasOpen)")
                    touchEnded(CGPoint(x: centerPoint.x + o.x, y: centerPoint.y + o.y), cancelled) }).accessibilityHidden(true))      // 손쉬운 사용에는 아래 버튼 하나만 보이게
    }

    private func touchMoved(_ location: CGPoint, _ t: CGSize) {
        dragHeight = t.height
        if let start = liftStart {      // 위치 옮기는 중: 창 좌표의 변화량 그대로
            liftDraft = ButtonLift.clamped(start - (t.height - liftBase), height: areaHeight, bottomPadding: bottomPadding, button: FanMetrics.button)
            return
        }
        if !touching { touching = true; wasOpen = open }
        // 버튼 가장자리를 그냥 누른 것은 당김이 아님: 손가락이 실제로 움직였고 버튼을 벗어났을 때만
        if hypot(t.width, t.height) > ButtonLift.slop, hypot(location.x - centerPoint.x, location.y - centerPoint.y) > 26 { pulling = true }
        guard pulling else { return }
        if !open { setOpen(true) }
        track(zone(at: location))
    }

    private func beginLift() {
        guard touching, !pulling else { return }
        guard ButtonLift.movable else {
            if !open { setOpen(true) }
            return
        }
        close()
        liftBase = dragHeight
        liftStart = lift
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }

    private func touchEnded(_ location: CGPoint, _ cancelled: Bool) {
        defer { stopDial(); resetSweep(); touching = false; pulling = false; hover = nil }
        if liftStart != nil {      // 옮긴 자리 저장 (열거나 닫지 않음)
            if let liftDraft { savedLift = liftDraft }
            liftDraft = nil; liftStart = nil
        } else if cancelled {
            if pulling { close() }
        } else if pulling {
            release(zone(at: location))
        } else if wasOpen {
            close()
        } else {
            setOpen(true)
        }
    }

    /// 손가락이 있는 곳: 칸 / 위 끝 바깥(앞 묶음으로) / 아래 끝 바깥(뒤 묶음으로) / 버튼·안쪽 / 그 밖
    private enum Zone: Equatable { case slot(Int), up, down, center, outside }

    private func zone(at point: CGPoint) -> Zone {
        let dx = point.x - centerPoint.x, dy = (point.y - centerPoint.y) * (flipped ? -1 : 1)      // 아래로 펼치면 위아래를 뒤집어 같은 식으로
        let distance = hypot(dx, dy)
        if distance < 34 { return .center }
        var degrees = atan2(-dy, dx) * 180 / .pi
        if mirrored { degrees = 180 - degrees }
        degrees = (degrees + 360).truncatingRemainder(dividingBy: 360)
        guard distance <= FanMetrics.outer + FanMetrics.popOut + 30 else { return .outside }
        if degrees >= 89, degrees <= 182 {
            guard distance >= FanMetrics.inner else { return .center }
            return .slot(min(slotCount - 1, max(0, Int((degrees - FanMetrics.firstAngle) / step))))
        }
        if degrees < 89 || degrees > 300 { return .up }      // 부채꼴 위 끝 바깥 (좌우반전이면 거울 자리)
        return degrees <= 280 ? .down : .outside             // 아래 끝 바깥
    }

    private func track(_ zone: Zone) {
        if sweep(zone) { return }
        var next: Int?
        switch zone {
        case .slot(let slot):
            stopDial()
            if slot < slots.count, slots[slot].enabled { next = slot }
        case .up: dial(-1)      // 위에 대면 앞 묶음을, 아래에 대면 뒤 묶음을 불러옴
        case .down: dial(1)
        case .center, .outside: stopDial()
        }
        if next != hover {
            hover = next
            if next != nil { UISelectionFeedbackGenerator().selectionChanged() }
        }
    }

    /// 당긴 채 맨 위 칸에서 끝 칸(또는 아래 끝 바깥)까지 0.35초 안에 훑으면 다른 묶음으로.
    /// true면 이 위치는 고르기·돌리기에 쓰지 않음 (넘긴 직후 0.4초, 그리고 끝 쪽에 손가락이 남아 있는 동안)
    private func sweep(_ zone: Zone) -> Bool {
        let now = Date()
        var slot: Int?
        if case .slot(let s) = zone { slot = s }
        if let end = sweptEnd {
            if now < lockedUntil || zone == .down || (slot ?? -1) >= end { return true }
            sweptEnd = nil
        }
        guard slot != nil || zone == .down else {
            onTop = false; leftTopAt = nil
            return false
        }
        if slot == 0 {
            onTop = true
            return false
        }
        if onTop { onTop = false; leftTopAt = now }
        let end = lastSlot
        guard pages > 1, end > 1, zone == .down || (slot ?? 0) >= end,
              let left = leftTopAt, now.timeIntervalSince(left) <= 0.35 else { return false }
        leftTopAt = nil
        sweptEnd = end
        lockedUntil = now.addingTimeInterval(0.4)
        stopDial()
        hover = nil
        move(to: (page + 1) % pages)
        return true
    }

    private func resetSweep() {
        onTop = false
        leftTopAt = nil
        sweptEnd = nil
    }

    /// 놓음: 칸 위면 실행, 돌리는 자리·쓸어 넘긴 직후면 열어 둔 채, 그 밖은 닫음
    private func release(_ zone: Zone) {
        if sweep(zone) { return }
        switch zone {
        case .slot(let slot):
            if slot < slots.count, slots[slot].enabled { run(slots[slot]) } else { close() }
        case .up, .down: break
        case .center, .outside: close()
        }
    }

    /// 손가락을 대고 있는 동안 0.32초마다 한 묶음. 끝에 닿으면 멈춤
    private func dial(_ direction: Int) {
        guard direction != dialDirection else { return }
        stopDial()
        dialDirection = direction
        dialTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            while !Task.isCancelled {
                move(to: page + direction)
                try? await Task.sleep(for: .milliseconds(320))
            }
        }
    }

    private func stopDial() {
        dialTask?.cancel()
        dialTask = nil
        dialDirection = 0
    }

    private func setOpen(_ on: Bool) {
        if on, !open { page = 0; resetSweep(); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        withAnimation(.spring(duration: 0.25)) { open = on }
    }

    private func close() {
        stopWaiting()
        if open && pages > 1 { hintSeen = true }      // 한 번 보고 닫았으면 안내는 더 띄우지 않음
        setOpen(false)
    }

    private func move(to target: Int) {
        let next = min(max(target, 0), pages - 1)
        guard next != page else { return }
        hintSeen = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(duration: 0.3)) { page = next }
    }

    /// 눌러서 실행. 두 번 누르기가 있는 칸은 첫 탭 뒤에도 잠깐 열어 두고 두 번째 탭을 받음
    /// (한 번 / 두 번의 구분은 일반 컨트롤바와 같은 action 안에서 함)
    private func tap(_ item: FanItem) {
        guard Date().timeIntervalSince(swipedAt) > 0.15 else { return }
        guard item.doubleTap, waitingID != item.id else { run(item); return }
        guard item.enabled else { return }
        stopWaiting()
        waitingID = item.id
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        item.action()
        waitingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    private func stopWaiting() {
        waitingTask?.cancel()
        waitingTask = nil
        waitingID = nil
    }

    private func run(_ item: FanItem) {
        guard item.enabled else { return }
        close()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        item.action()
    }
}

private struct FanButtonGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle()).shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
    }
}
