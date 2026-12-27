import SwiftUI
import WebKit

/// PC 글쓰기(실험): 앱 '등록' 자리에 얹는 투명한 판. 디시 버튼은 페이지 가운데에 두고, 가려진 웹뷰를 옮겨 이 판 밑에 오게 함.
/// 준비가 다 됐을 때만 그 자리의 터치를 뒤의 웹뷰(같은 자리에 둔 디시의 진짜 '등록' 버튼)로 보냄.
/// 준비가 안 됐거나 자리를 못 맞추면 터치를 받지 않아 앱의 '등록'이 눌림 (→ 확인 칸·'등록' 카드 방식)
struct PCSubmitTapThrough: UIViewRepresentable {
    let model: WebViewModel

    func makeUIView(context: Context) -> Plate { Plate(model: model) }
    func updateUIView(_ view: Plate, context: Context) {}
    static func dismantleUIView(_ view: Plate, coordinator: ()) { view.stop() }

    final class Plate: UIView {
        private weak var model: WebViewModel?
        private var timer: Timer?

        init(model: WebViewModel) {
            self.model = model
            super.init(frame: .zero)
            backgroundColor = .clear
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else { return }
            // 0.2초마다: 바뀐 내용을 PC 양식에 채우고, 버튼 자리를 다시 맞춤 (회전·키보드·분할 화면)
            let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)      // 화면을 만지거나 쓸는 동안에도
            timer = t
        }

        func stop() { timer?.invalidate(); timer = nil; model?.pcLiveRelease() }

        private func tick() {
            guard let model, window != nil else { return }
            model.pcLiveTick(plateRect())
        }

        /// 이 판의 자리 (창 좌표). 웹뷰가 어디 있든 창 기준으로 맞춤
        private func plateRect() -> CGRect? {
            guard window != nil, bounds.width > 4, bounds.height > 4 else { return nil }
            return convert(bounds, to: nil)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard bounds.contains(point), let model else { return nil }
            let rect = plateRect()
            guard model.pcLiveArmed(at: rect) else {
                model.pcLiveFellBack(at: rect)      // 앱 '등록'이 눌림 → 왜 1탭이 안 됐는지 남김
                return nil
            }
            // 웹뷰에 물으면 iOS의 스크롤 가장자리 효과 뷰(ScrollEdgeEffectView)가 대신 받아 터치가 페이지에 안 감 → 웹 본문 뷰에 직접
            guard let content = model.pcContentView else { return nil }
            return content.hitTest(convert(point, to: content), with: event) ?? content
        }
    }
}
