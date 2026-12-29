import SwiftUI
import UIKit
import Combine

/// iPhone Duo가 접혀 있는지(= 바깥 디스플레이를 쓰는 중인지) 알려 줌.
/// iOS 27.1의 힌지 상태(`UIHingeInteraction`)를 읽음: 닫힘 = 바깥 디스플레이, 부분·완전히 열림 = 안쪽 디스플레이
@MainActor
final class DisplayState: ObservableObject {
    static let shared = DisplayState()
    /// 힌지가 닫혀 있음 (바깥 디스플레이). 상태를 모르면 false
    @Published var outerDisplay = false
}

/// 화면 뒤에 붙여 두면 힌지 상태가 바뀔 때마다 DisplayState를 갱신하는 보이지 않는 뷰
struct HingeProbe: UIViewRepresentable {
    @Binding var bookFold: Bool

    final class ProbeView: UIView {
        var partiallyOpen = false
        var report: ((Bool) -> Void)?
        private var lastBookFold = false

        override func layoutSubviews() {
            super.layoutSubviews()
            guard #available(iOS 27.1, *) else { return }
            // layoutSubviews에서 조회해야 회전·힌지 영역 변경 때 UIKit이 다시 배치한다.
            let regions = reservedRegions(kind: .division)
            let book = partiallyOpen && regions.contains {
                $0.isActive && $0.frame.height > $0.frame.width &&
                    $0.frame.midX > bounds.minX && $0.frame.midX < bounds.maxX
            }
            guard book != lastBookFold else { return }
            lastBookFold = book
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastBookFold == book else { return }
                self.report?(book)
            }
        }
    }

    func makeUIView(context: Context) -> UIView {
        let v = ProbeView(frame: .zero)
        v.report = { bookFold = $0 }
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak v] _, update in
                let closed = update.hinge?.status == .closed
                let partial = update.hinge?.status == .partiallyOpen
                if v?.partiallyOpen != partial {
                    v?.partiallyOpen = partial
                    v?.setNeedsLayout()
                }
                Task { @MainActor in
                    if DisplayState.shared.outerDisplay != closed { DisplayState.shared.outerDisplay = closed }
                }
            }
            v.addInteraction(interaction)
        }
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
