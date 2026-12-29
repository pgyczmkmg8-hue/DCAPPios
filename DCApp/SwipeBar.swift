import SwiftUI

// MARK: - 새 컨트롤바 (스와이프 확장)
// 평소에는 모서리 버튼 하나. 누른 채 위로 밀면 세로 바, 안쪽(옆)으로 밀면 가로 바가 펼쳐지고 떼면 실행 뒤 접힘.
// 그냥 누르면 마지막에 쓴 방향으로 열리고, 한 번 실행하면 접힘.
// 6칸씩 고정된 묶음. 버튼에서 먼 쪽 끝(또는 그 너머)에 손가락을 잠깐 두면 다른 묶음.
// 항목(FanItem)과 순서는 부채꼴 컨트롤바와 같은 것을 씀

struct SwipeBar: View {
    let items: [FanItem]
    let mirrored: Bool
    /// 모서리에서 버튼까지의 여백
    let sidePadding: CGFloat
    let bottomPadding: CGFloat
    @Binding var open: Bool

    @AppStorage("swipeBarVertical", store: Profile.defaults) private var lastVertical = true
    @State private var vertical = true
    @State private var page = 0
    @State private var hover: Int?
    /// 버튼을 누른 채 당기는 중
    @State private var pulling = false
    @State private var touching = false
    @State private var moved = false
    @State private var wasOpen = false
    /// 먼 쪽 끝에서 묶음을 넘기려고 기다리는 중 / 넘긴 뒤 아직 끝에 남아 있음
    @State private var farTask: Task<Void, Never>?
    @State private var farSwitched = false
    /// 이번에 당기는 동안 묶음을 넘겼는지, 그때와 지금 손가락 자리
    @State private var switched = false
    @State private var switchPoint = CGPoint.zero
    @State private var lastPoint = CGPoint.zero
    /// 펼친 바 위에서 쓸었던 시각 (뗄 때 칸 버튼이 따로 눌리지 않게)
    @State private var swipedAt = Date.distantPast
    @State private var waitingID: String?
    @State private var waitingTask: Task<Void, Never>?

    /// 버튼을 올려 둔 높이 (저장값 / 옮기는 중인 값)
    @AppStorage(ButtonLift.key, store: Profile.defaults) private var savedLift = 0.0
    @State private var liftDraft: CGFloat?
    /// 꾹 누르기를 기다리는 중 / 옮기기 시작할 때의 높이
    @State private var liftStart: CGFloat?
    /// 옮기기 시작한 순간까지 손가락이 움직인 거리 (그만큼 빼야 버튼이 튀지 않음), 그리고 지금 거리
    @State private var liftBase: CGFloat = 0
    @State private var dragHeight: CGFloat = 0

    private static let space = "swipebar"
    private static let perPage = 6
    private static let button: CGFloat = 56
    private static let thickness: CGFloat = 60
    private static let gap: CGFloat = 8

    private var pages: Int { max(1, (items.count + Self.perPage - 1) / Self.perPage) }
    /// 지금 묶음의 칸
    private var slots: [FanItem] { items.slots(page: page) }
    private var slotCount: Int { max(slots.count, 1) }

    /// 화면 크기에 따른 자리
    private struct Layout {
        let buttonCenter: CGPoint
        let bar: CGRect
        let cell: CGFloat
        var below = false      // 위에 자리가 모자라 세로 바를 버튼 아래로 펼침
    }

    private func layout(_ size: CGSize, vertical: Bool) -> Layout {
        let n = CGFloat(Self.perPage)
        let lift = ButtonLift.clamped(liftDraft ?? savedLift, height: size.height, bottomPadding: bottomPadding, button: Self.button)
        let c = CGPoint(x: mirrored ? sidePadding + Self.button / 2 : size.width - sidePadding - Self.button / 2,
                        y: size.height - bottomPadding - Self.button / 2 - lift)
        if vertical {
            // 위에 6칸(48pt씩)이 안 들어가고 아래가 더 넓으면 아래로
            let above = c.y - Self.button / 2 - Self.gap - 32
            let under = size.height - c.y - Self.button / 2 - Self.gap - 12
            let below = above < 48 * n && under > above
            let cell = min(56, max(36, (below ? under : above) / n))
            let h = cell * n + 8      // 막대 길이는 6칸 기준으로 두고, 칸이 적으면(홈) 나눠 넓힘
            let x = min(max(c.x - Self.thickness / 2, 2), size.width - Self.thickness - 2)
            let y = below ? c.y + Self.button / 2 + Self.gap : c.y - Self.button / 2 - Self.gap - h
            return Layout(buttonCenter: c, bar: CGRect(x: x, y: y, width: Self.thickness, height: h),
                          cell: cell * n / CGFloat(slotCount), below: below)
        }
        let used = sidePadding + Self.button + Self.gap
        let cell = min(62, max(40, (size.width - used - 10) / n))
        let w = cell * n + 8
        let x = mirrored ? used : size.width - used - w
        return Layout(buttonCenter: c, bar: CGRect(x: x, y: c.y - Self.thickness / 2, width: w, height: Self.thickness),
                      cell: cell * n / CGFloat(slotCount))
    }

    var body: some View {
        GeometryReader { geo in
            let l = layout(geo.size, vertical: vertical)
            ZStack {
                if open {
                    // 바깥을 누르면 닫음. 쓸기로는 닫지 않고, 바 언저리에서 시작한 쓸기는 묶음을 넘김
                    Color.black.opacity(0.08)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onEnded { v in
                            if hypot(v.translation.width, v.translation.height) < 16 { close() }
                            else if l.bar.insetBy(dx: -40, dy: -40).contains(v.startLocation) { flip(v.translation) }
                        })
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .accessibilityLabel("컨트롤바 닫기")
                    bar(l, size: geo.size)
                        .transition(.scale(scale: 0.5, anchor: anchor(l, size: geo.size)).combined(with: .opacity))
                    if pages > 1 { dots(l) }
                }
                mainButton(geo.size)
                    .position(l.buttonCenter)
            }
            .coordinateSpace(name: Self.space)
        }
        .onChangeCompat(of: items.count) { _, _ in page = min(page, pages - 1) }
        .onChangeCompat(of: open) { _, on in ControlBarLog.add("새바 \(on ? "열림" : "닫힘")") }
        .onDisappear { ControlBarLog.add("새바 사라짐"); reset(); liftDraft = nil; liftStart = nil; open = false }
    }

    private func anchor(_ l: Layout, size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .bottomTrailing }
        return UnitPoint(x: l.buttonCenter.x / size.width, y: l.buttonCenter.y / size.height)
    }

    // MARK: 바

    private func bar(_ l: Layout, size: CGSize) -> some View {
        let cells = ForEach(Array(slots.enumerated()), id: \.element.id) { slot, item in
            Group {
                if !item.blank {
                    cell(item, highlighted: hover == slot, width: l.bar.width, length: l.cell)
                } else {
                    Color.clear
                }
            }
            .frame(width: vertical ? Self.thickness - 8 : l.cell, height: vertical ? l.cell : Self.thickness - 8)
        }
        return Group {
            if vertical { VStack(spacing: 0) { cells } } else { HStack(spacing: 0) { cells } }
        }
        .padding(4)
        .frame(width: l.bar.width, height: l.bar.height)
        .modifier(SwipeBarGlass())
        .contentShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        // 펼친 바를 쓸면 다른 묶음 (실행·닫기 없음). highPriority는 칸의 빠른 두 번째 탭을 삼키므로 함께 받음
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { _ in swipedAt = Date() }
                .onEnded { v in
                    swipedAt = Date()
                    flip(v.translation)
                }
        )
        .position(x: l.bar.midX, y: l.bar.midY)
        .accessibilityElement(children: .contain)
    }

    private func cell(_ item: FanItem, highlighted: Bool, width: CGFloat, length: CGFloat) -> some View {
        Button { tap(item) } label: {
            VStack(spacing: 2) {
                Group {
                    if let view = item.iconView {
                        view
                    } else if let color = item.iconTint, !highlighted {
                        Image(systemName: item.icon).font(.system(size: 19, weight: .medium)).foregroundStyle(color)
                    } else {
                        Image(systemName: item.icon).font(.system(size: 19, weight: .medium))
                    }
                }
                .frame(height: 24)
                .overlay {
                    if item.id == "gallery" { ControlUnreadDot().offset(x: 11, y: -9) }
                }
                if !vertical || length >= 46 {
                    Text(item.title).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(highlighted ? Color.white : (item.tint ?? (item.selected ? DCTheme.accent : Color.primary)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(highlighted ? DCTheme.accent : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.35)
        .accessibilityLabel(item.title)
    }

    /// 묶음 점: 세로 바는 안쪽 옆, 가로 바는 위. 본문 글자 위에서도 보이게 바탕을 깖
    private func dots(_ l: Layout) -> some View {
        let buttons = ForEach(0..<pages, id: \.self) { i in
            Button { move(to: i == page ? (page + 1) % pages : i) } label: {
                Circle()
                    .fill(i == page ? DCTheme.accent : Color.primary.opacity(0.3))
                    .frame(width: i == page ? 10 : 8, height: i == page ? 10 : 8)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(i + 1)번째 묶음")
            .accessibilityAddTraits(i == page ? .isSelected : [])
        }
        return Group {
            if vertical { VStack(spacing: 2) { buttons } } else { HStack(spacing: 2) { buttons } }
        }
        .padding(2)
        .background(.regularMaterial, in: Capsule())
        .position(vertical ? CGPoint(x: mirrored ? l.bar.maxX + 18 : l.bar.minX - 18, y: l.bar.midY)
                           : CGPoint(x: l.bar.midX, y: l.bar.minY < 44 ? l.bar.maxY + 18 : l.bar.minY - 18))      // 버튼을 맨 위로 올리면 바 아래에
    }

    // MARK: 버튼

    private func mainButton(_ size: CGSize) -> some View {
        Image(systemName: open ? "xmark" : "square.grid.2x2")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Color.primary)
            .frame(width: Self.button, height: Self.button)
            .modifier(SwipeBarGlass())
            .contentShape(Circle())
            .modifier(ButtonLiftHighlight(active: liftStart != nil))
            .overlay(alignment: .topTrailing) {
                if !open { ControlUnreadDot().padding(5) }
            }
            .accessibilityLabel(open ? "컨트롤바 닫기" : "컨트롤바 열기")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("swipeButton")
            .accessibilityAction { if open { close() } else { vertical = lastVertical; setOpen(true) } }
            .overlay(ButtonTouch(
                changed: { o, t in touchMoved(location(o, size), t, size) },
                held: { beginLift(size) },
                ended: { o, t, cancelled in
                    ControlBarLog.add("새바 뗌 \(ControlBarLog.point(o)) 이동=\(Int(hypot(t.width, t.height))) 취소=\(cancelled) 당김=\(pulling) 열림=\(open) 눌기전=\(wasOpen)")
                    touchEnded(location(o, size), size, cancelled) }).accessibilityHidden(true))      // 손쉬운 사용에는 아래 버튼 하나만 보이게
    }

    /// 버튼 가운데에서 잰 손가락 자리 → 이 화면의 좌표
    private func location(_ offset: CGPoint, _ size: CGSize) -> CGPoint {
        let c = layout(size, vertical: vertical).buttonCenter
        return CGPoint(x: c.x + offset.x, y: c.y + offset.y)
    }

    private func touchMoved(_ location: CGPoint, _ t: CGSize, _ size: CGSize) {
        dragHeight = t.height
        if let start = liftStart {      // 위치 옮기는 중: 창 좌표의 변화량 그대로
            liftDraft = ButtonLift.clamped(start - (t.height - liftBase), height: size.height, bottomPadding: bottomPadding, button: Self.button)
            return
        }
        if !touching { touching = true; wasOpen = open; moved = false }
        let center = layout(size, vertical: vertical).buttonCenter
        // 버튼으로 되돌아오면 방향을 다시 고를 수 있음
        if pulling, hypot(location.x - center.x, location.y - center.y) < 24 {
            pulling = false; hover = nil; stopFar(); farSwitched = false; switched = false
        }
        if !pulling, hypot(t.width, t.height) > 26 {
            moved = true
            let inward = t.width * (mirrored ? 1 : -1)
            let below = layout(size, vertical: true).below
            if abs(t.height) > abs(t.width), t.height < 0 || below {
                start(vertical: true)
            } else if inward > 0, inward >= abs(t.height) {
                start(vertical: false)
            }
        }
        if pulling { track(location, layout(size, vertical: vertical)) }
    }

    private func beginLift(_ size: CGSize) {
        guard touching, !pulling, !moved else { return }
        guard ButtonLift.movable else {
            if !open { vertical = lastVertical; setOpen(true) }
            return
        }
        close()
        liftBase = dragHeight
        liftStart = ButtonLift.clamped(savedLift, height: size.height, bottomPadding: bottomPadding, button: Self.button)
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }

    private func touchEnded(_ location: CGPoint, _ size: CGSize, _ cancelled: Bool) {
        defer { touching = false; pulling = false }
        if liftStart != nil {      // 옮긴 자리 저장 (열거나 닫지 않음)
            if let liftDraft { savedLift = liftDraft }
            liftDraft = nil; liftStart = nil
        } else if cancelled {
            if pulling { close() }
        } else if pulling {
            release(location, layout(size, vertical: vertical))
        } else if moved || wasOpen {
            close()
        } else {
            vertical = lastVertical
            setOpen(true)
        }
    }

    private func start(vertical v: Bool) {
        pulling = true
        switched = false
        lastVertical = v
        if open {
            withAnimation(.spring(duration: 0.25)) { vertical = v }
        } else {
            vertical = v
            setOpen(true)
        }
    }

    // MARK: 손가락 위치

    private enum Zone: Equatable { case slot(Int), far, outside }

    /// 버튼에서 먼 쪽 끝에 있는 칸
    private func farSlot(_ l: Layout) -> Int { (vertical ? l.below : mirrored) ? slotCount - 1 : 0 }

    private func zone(_ p: CGPoint, _ l: Layout) -> Zone {
        let cross = vertical ? abs(p.x - l.bar.midX) : abs(p.y - l.bar.midY)
        guard cross <= 90 else { return .outside }
        let isFar = vertical ? (l.below ? p.y > l.bar.maxY - 10 : p.y < l.bar.minY + 10)
                             : (mirrored ? p.x > l.bar.maxX - 14 : p.x < l.bar.minX + 14)
        if isFar { return .far }
        let along = (vertical ? p.y - l.bar.minY : p.x - l.bar.minX) - 4
        let slot = Int((along / l.cell).rounded(.down))
        // 먼 쪽 끝을 뺀 바깥(버튼 쪽)은 고르지 않음
        return (0..<slotCount).contains(slot) ? .slot(slot) : .outside
    }

    private func usable(_ slot: Int) -> FanItem? {
        guard slot < slots.count, !slots[slot].blank, slots[slot].enabled else { return nil }
        return slots[slot]
    }

    /// 펼친 바를 쓸어 1↔2 묶음 (바 방향으로 충분히 움직였을 때만)
    private func flip(_ translation: CGSize) {
        guard pages > 1, abs(vertical ? translation.height : translation.width) > 24 else { return }
        move(to: (page + 1) % pages)
    }

    private func track(_ point: CGPoint, _ l: Layout) {
        lastPoint = point
        var next: Int?
        switch zone(point, l) {
        case .far:
            if pages > 1, farTask == nil, !farSwitched {
                farTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    farTask = nil
                    farSwitched = true      // 끝에서 벗어나기 전에는 다시 넘기지 않음
                    switched = true
                    switchPoint = lastPoint
                    hover = nil
                    move(to: (page + 1) % pages)
                }
            }
            if !farSwitched, usable(farSlot(l)) != nil { next = farSlot(l) }
        case .slot(let slot):
            stopFar(); farSwitched = false
            if usable(slot) != nil { next = slot }
        case .outside:
            stopFar(); farSwitched = false
        }
        if next != hover {
            hover = next
            if next != nil { UISelectionFeedbackGenerator().selectionChanged() }
        }
    }

    /// 놓음: 칸 위면 실행하고 접음. 묶음을 넘긴 경우(머물러서 넘겼거나 끝 너머에서 뗌)는 열어 둠
    private func release(_ point: CGPoint, _ l: Layout) {
        stopFar()
        defer { hover = nil; farSwitched = false; switched = false }
        let zone = zone(point, l)
        if switched {
            // 넘긴 뒤 손이 조금 흔들린 것은 고른 것으로 치지 않음. 확실히 옮겨 칸에서 뗐을 때만 실행
            if case .slot(let s) = zone, hypot(point.x - switchPoint.x, point.y - switchPoint.y) > 40, let item = usable(s) { run(item) }
            return
        }
        let cross = vertical ? abs(point.x - l.bar.midX) : abs(point.y - l.bar.midY)
        let beyond = vertical ? (l.below ? point.y > l.bar.maxY : point.y < l.bar.minY)
                              : (mirrored ? point.x > l.bar.maxX : point.x < l.bar.minX)
        if pages > 1, beyond, cross <= 90 {
            move(to: (page + 1) % pages)
            return
        }
        let slot: Int
        switch zone {
        case .far: slot = farSlot(l)
        case .slot(let s): slot = s
        case .outside: close(); return
        }
        if let item = usable(slot) { run(item) } else { close() }
    }

    // MARK: 동작

    private func stopFar() {
        farTask?.cancel()
        farTask = nil
    }

    private func reset() {
        stopFar()
        stopWaiting()
        farSwitched = false
        switched = false
        hover = nil
        pulling = false
        touching = false
    }

    private func setOpen(_ on: Bool) {
        if on, !open { page = 0; farSwitched = false; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        withAnimation(.spring(duration: 0.25)) { open = on }
    }

    private func close() {
        stopFar()
        stopWaiting()
        hover = nil
        setOpen(false)
    }

    private func move(to target: Int) {
        let next = min(max(target, 0), pages - 1)
        guard next != page else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(duration: 0.25)) { page = next }
    }

    /// 눌러서 실행. 두 번 누르기가 있는 칸은 첫 탭 뒤에도 잠깐 열어 두고 두 번째 탭을 받음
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

private struct SwipeBarGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
    }
}
