import UIKit

/// 말머리 줄 깔때기 둘레의 '불러오는 중' 링.
/// 새 페이지로 바뀌는 동안에는 웹 화면 안에서 그릴 페이지가 없으므로, 앱이 웹 화면 위(스크롤 내용)에 직접 그림
final class FunnelRingView: UIView {
    static let size: CGFloat = 25
    /// 링이 번쩍하고 사라지지 않게 하는 최소 표시 시간
    static let minimumVisible: TimeInterval = 0.5
    private let arc = CAShapeLayer()
    var color: UIColor = .systemBlue {
        didSet { arc.strokeColor = color.resolvedColor(with: traitCollection).cgColor }
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "불러오는 중"
        layer.zPosition = 1000
        arc.frame = bounds
        arc.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).cgPath
        arc.fillColor = UIColor.clear.cgColor
        arc.strokeColor = color.cgColor
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.strokeEnd = 0.28          // 상단바 필터 버튼의 링과 같은 길이
        layer.addSublayer(arc)
    }

    required init?(coder: NSCoder) { nil }

    /// 0.8초에 한 바퀴. 앱이 뒤로 갔다 오면 애니메이션이 지워지므로 보일 때마다 확인
    func spin() {
        guard arc.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = 2 * Double.pi
        a.duration = 0.8
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        arc.add(a, forKey: "spin")
    }
}
