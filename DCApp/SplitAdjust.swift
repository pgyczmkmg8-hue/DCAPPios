import SwiftUI

// MARK: - 분할 화면 영역 조절
// 설정 → 도구 → '분할화면 영역 조절하기'로 들어옴. 가운데 경계선을 끌어 왼쪽(목록)·오른쪽(글) 폭을 정하고 '완료'로 저장

nonisolated enum SplitRatio {
    static let key = "splitListRatio"      // 왼쪽(목록) 칸이 차지하는 비율
    static let standard = 0.42
    static let range = 0.28...0.65         // 양쪽 화면이 깨지지 않는 범위
    static let snaps = [standard, 0.5]     // 이 근처로 오면 딱 붙음
    static let snapWidth = 0.025

    /// 화면 폭에 따른 범위: 좁은 화면(세로 분할)에서는 왼쪽 240pt·오른쪽 280pt는 남김
    static func range(total: CGFloat) -> ClosedRange<Double> {
        guard total > 0 else { return range }
        let low = max(range.lowerBound, 240 / Double(total))
        return low...max(low, min(range.upperBound, 1 - 280 / Double(total)))
    }
    static func clamped(_ value: Double, total: CGFloat) -> Double {
        let r = range(total: total)
        return min(max(value, r.lowerBound), r.upperBound)
    }
    static func snapped(_ value: Double, total: CGFloat) -> Double {
        let v = clamped(value, total: total)
        return snaps.first { abs($0 - v) <= snapWidth && range(total: total).contains($0) } ?? v
    }
}

struct SplitAdjustOverlay: View {
    /// 화면 전체 폭
    let total: CGFloat
    /// 지금 조절 중인 비율
    let ratio: Double
    let change: (Double) -> Void
    let done: () -> Void

    @State private var startRatio: Double?
    private var x: CGFloat { (total * ratio).rounded() }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 조절하는 동안 뒤 화면은 눌리지 않게
                Color.black.opacity(0.12)
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                handle(height: geo.size.height)
                    .position(x: x, y: geo.size.height / 2)
                guide
                    .position(x: geo.size.width / 2, y: 120)
            }
            .coordinateSpace(name: "splitAdjust")
        }
    }

    private func handle(height: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(DCTheme.accent)
                .frame(width: 4, height: height)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 72)
                .background(DCTheme.accent, in: Capsule())
                .overlay(Capsule().stroke(Color.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
        .frame(width: 64, height: height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("splitAdjust"))
                .onChanged { v in
                    // 잡은 자리에서 튀지 않게 처음 비율에서 움직인 만큼만
                    let start = startRatio ?? ratio
                    startRatio = start
                    set(start + Double(v.translation.width / max(total, 1)))
                }
                .onEnded { _ in startRatio = nil }
        )
        .accessibilityElement()
        .accessibilityLabel("분할 경계선")
        .accessibilityIdentifier("splitHandle")
        .accessibilityAdjustableAction { direction in set(ratio + (direction == .increment ? 0.05 : -0.05)) }
    }

    private func set(_ raw: Double) {
        let next = SplitRatio.snapped(raw, total: total)
        guard next != ratio else { return }
        if SplitRatio.snaps.contains(next) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        change(next)
    }

    private var guide: some View {
        let left = Int((ratio * 100).rounded())
        return HStack(spacing: 14) {
            Text("\(left)% : \(100 - left)%")
                .font(.system(size: 17, weight: .bold).monospacedDigit())
                .frame(minWidth: 104)
            Button("기본값") { set(SplitRatio.standard) }
                .font(.system(size: 15, weight: .semibold))
                .disabled(ratio == SplitRatio.snapped(SplitRatio.standard, total: total))
            Button(action: done) {
                Text("완료")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(DCTheme.accent, in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(uiColor: .systemBackground), in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .fixedSize()
    }
}
