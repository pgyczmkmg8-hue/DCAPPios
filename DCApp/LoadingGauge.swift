import UIKit

/// 페이지를 불러오는 동안 웹 화면 맨 위(상단바 바로 아래)에 긋는 얇은 진행 막대.
/// 새 페이지로 바뀌는 동안에도 보이도록 웹 화면 안이 아니라 WKWebView 위에 직접 그림
final class LoadingGaugeView: UIView {
    static let height: CGFloat = 2.5
    private let bar = UIView()
    private var active = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
        autoresizingMask = [.flexibleWidth]
        clipsToBounds = true
        layer.zPosition = 1000
        bar.backgroundColor = UIColor(red: 0.47, green: 0.55, blue: 0.72, alpha: 0.6)   // 눈에 덜 띄는 블루그레이 (밝은·어두운 화면 공통)
        addSubview(bar)
        isAccessibilityElement = true
        accessibilityLabel = "불러오는 중"
    }

    required init?(coder: NSCoder) { nil }

    /// progress: 0…1. 끝나면 끝까지 채운 뒤 옅어지며 사라짐
    func update(loading: Bool, progress: Double) {
        guard let host = superview else { return }
        frame = CGRect(x: 0, y: host.safeAreaInsets.top, width: host.bounds.width, height: Self.height)
        if loading {
            if !active {
                active = true
                bar.layer.removeAllAnimations()
                layer.removeAllAnimations()
                bar.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.08, height: Self.height)
                alpha = 1
                isHidden = false
            }
            let width = bounds.width * min(max(progress, 0.08), 0.95)
            guard width > bar.frame.width else { return }
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.bar.frame.size.width = width }
        } else if active {
            active = false
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState]) { self.bar.frame.size.width = self.bounds.width }
            UIView.animate(withDuration: 0.3, delay: 0.2, options: []) { self.alpha = 0 } completion: { done in
                if done, !self.active { self.isHidden = true }
            }
        }
    }
}
