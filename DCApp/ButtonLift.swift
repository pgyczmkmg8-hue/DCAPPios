import SwiftUI

// MARK: - 컨트롤바 버튼 위치 (새 컨트롤바·부채꼴 공통)
// 설정에서 켜면 버튼을 제자리에서 꾹 눌러 위아래로 옮길 수 있음. 저장하는 값은 기본 자리(아래)에서 올린 높이

enum ButtonLift {
    static let key = "controlBarButtonLift"
    /// 꾹 눌러 옮기기 (기본 꺼짐). 꺼져 있으면 꾹 눌러도 펼치기만 해서, 오래 누른 뒤 당겨도 항목을 고를 수 있음
    static let movableKey = "controlBarButtonMove"
    static var movable: Bool { Profile.defaults.bool(forKey: movableKey) }

    /// 새 컨트롤바와 부채꼴은 하나만: 둘 다 켜진 저장값(업데이트 전에 켜 둔 것·백업 복원)은 부채꼴만 남김
    static func normalizeBars() {
        if Profile.defaults.bool(forKey: ControlBarItem.fanKey), ControlBarItem.swipeBarOn {
            Profile.defaults.set(false, forKey: ControlBarItem.swipeKey)
        }
    }
    /// 꾹 누르기로 보는 시간과, 그 사이 손가락이 움직여도 되는 거리 (더 움직이면 밀어서 펼치기)
    static let holdSeconds = 0.5
    static let slop: CGFloat = 14
    /// 화면 위쪽에 남기는 여백
    static let topMargin: CGFloat = 12

    static func clamped(_ lift: CGFloat, height: CGFloat, bottomPadding: CGFloat, button: CGFloat) -> CGFloat {
        min(max(lift, 0), max(0, height - bottomPadding - button - topMargin))
    }
}

/// 컨트롤바 버튼의 터치를 UIKit 뷰 하나가 처음부터 끝까지 받음 (탭·밀기·꾹 누르기 모두).
/// SwiftUI 끌기 제스처와 길게 누르기를 따로 두면 서로 터치를 두고 겨뤄, 누름이 늦게 전달되거나 옮기다 끊겼음.
/// 누르는 순간 시작하고 다른 제스처는 기다리게 해 터치를 뺏기지 않음. 자리는 누른 순간의 버튼 가운데에서 잰 거리로 넘김
/// (화면 좌표와 SwiftUI 좌표를 맞바꾸지 않으므로 기기·배치에 따라 어긋날 일이 없음. 버튼이 움직여도 흔들리지 않음)
struct ButtonTouch: UIViewRepresentable {
    /// (누른 순간의 버튼 가운데에서 손가락까지, 누른 자리에서 움직인 거리)
    let changed: (CGPoint, CGSize) -> Void
    /// 제자리에서 꾹 누름
    let held: () -> Void
    /// cancelled = 시스템이 터치를 거둠 (실행하지 않음)
    let ended: (CGPoint, CGSize, Bool) -> Void

    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ view: Pad, context: Context) { view.changed = changed; view.held = held; view.ended = ended }
    static func dismantleUIView(_ view: Pad, coordinator: ()) { view.cancelHold() }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var changed: (CGPoint, CGSize) -> Void = { _, _ in }
        var held: () -> Void = {}
        var ended: (CGPoint, CGSize, Bool) -> Void = { _, _, _ in }
        private var start = CGPoint.zero
        private var anchor = CGPoint.zero      // 누른 순간의 버튼 가운데 (창 좌표)
        private var hold: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            accessibilityElementsHidden = true
            let g = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
            g.minimumPressDuration = 0
            g.allowableMovement = .greatestFiniteMagnitude
            g.delegate = self
            addGestureRecognizer(g)
        }
        required init?(coder: NSCoder) { nil }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }

        func cancelHold() {
            hold?.cancel()
            hold = nil
        }

        @objc private func handle(_ g: UILongPressGestureRecognizer) {
            // location(in: nil)은 화면이 돌아간 상태에서 세로 기준 좌표를 돌려줌 (가로에서 손가락 자리와 당기는 방향이 90도 어긋남)
            // → 이 뷰 안의 자리를 읽어 창 좌표로 바꿈 (버튼 가운데와 같은 변환)
            let p = convert(g.location(in: self), to: nil)
            if g.state == .began {
                start = p
                anchor = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)
            }
            let t = CGSize(width: p.x - start.x, height: p.y - start.y)
            let offset = CGPoint(x: p.x - anchor.x, y: p.y - anchor.y)
            switch g.state {
            case .began:
                changed(offset, t)
                cancelHold()
                hold = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(ButtonLift.holdSeconds))
                    guard let self, !Task.isCancelled else { return }
                    self.held()
                }
            case .changed:
                if hypot(t.width, t.height) > ButtonLift.slop { cancelHold() }      // 밀기 시작 → 꾹 누르기 아님
                changed(offset, t)
            case .ended, .cancelled, .failed:
                cancelHold()
                ended(offset, t, g.state != .ended)
            default: break
            }
        }
    }
}

/// 위치 옮기는 중인 버튼 표시
struct ButtonLiftHighlight: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .overlay(Circle().stroke(DCTheme.accent, lineWidth: active ? 3 : 0))
            .scaleEffect(active ? 1.18 : 1)
            .shadow(color: .black.opacity(active ? 0.3 : 0), radius: 10, y: 4)
            .animation(.spring(duration: 0.2), value: active)
    }
}

/// 버튼 하나짜리 컨트롤바의 터치 기록 (설정 → 실험적 기능 → 컨트롤바 진단 복사). 기기에서만 나는 문제를 확인하는 용도.
/// 좌표와 상태만 담고 보던 글·계정 정보는 담지 않음. 앱을 끄면 지워짐
enum ControlBarLog {
    private static var lines: [String] = []
    private static let started = Date()

    static func add(_ s: String) {
        lines.append(String(format: "%.2f ", Date().timeIntervalSince(started)) + s)
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
    }

    static func point(_ p: CGPoint) -> String { "(\(Int(p.x)),\(Int(p.y)))" }

    static var report: String {
        let d = Profile.defaults
        let screen = UIScreen.main.bounds.size
        let info = Bundle.main.infoDictionary
        let head = "디캡 \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model) \(Int(screen.width))x\(Int(screen.height))\n"
            + "부채꼴=\(d.bool(forKey: ControlBarItem.fanKey)) 새바=\(ControlBarItem.swipeBarOn) 옮기기=\(ButtonLift.movable) 올림=\(Int(d.double(forKey: ButtonLift.key))) 좌우반전=\(d.bool(forKey: ControlBarItem.mirroredKey))"
        return head + "\n" + (lines.isEmpty ? "(터치 기록 없음)" : lines.joined(separator: "\n"))
    }
}
