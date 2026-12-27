import Foundation

/// 화면 쓸기가 '뒤로'인지 판정. 세로·대각선 스크롤 중에 뒤로가 되지 않도록, 처음 움직인 방향이 세로였으면 끝까지 무시하고
/// 도중에 위아래로 많이 움직인 것(스크롤했다가 되돌아온 것 포함)도 무시함
nonisolated struct SwipeBackJudge {
    var ratio: CGFloat = 1.5
    /// 손가락을 대는 순간 화면이 스크롤 중·직후였음 (가장자리에서 시작한 것은 제외)
    var blocked = false
    private var directionChecked = false
    private var rejected = false
    private var maxX: CGFloat = 0
    private var maxY: CGFloat = 0

    /// 화면 왼쪽 끝에서 시작하면 의도한 뒤로가기로 보고 스크롤 직후여도 받음
    static let edgeWidth: CGFloat = 24
    /// 이만큼 움직였을 때 방향을 정함
    static let decideDistance: CGFloat = 14
    /// 스크롤이 멈춘 뒤 이 시간 안에 댄 손가락은 스크롤의 연장으로 봄
    static let scrollCooldown: TimeInterval = 0.2

    init(ratio: CGFloat = 1.5, blocked: Bool = false) {
        self.ratio = ratio
        self.blocked = blocked
    }

    mutating func move(x: CGFloat, y: CGFloat) {
        maxX = max(maxX, x)
        maxY = max(maxY, abs(y))
        if !directionChecked, (x * x + y * y).squareRoot() >= Self.decideDistance {
            directionChecked = true
            if x <= abs(y) * ratio { rejected = true }
        }
    }

    func accepts(x: CGFloat, y: CGFloat, velocityX: CGFloat, distance: CGFloat, flickSpeed: CGFloat) -> Bool {
        guard !blocked, !rejected, x > abs(y) * ratio else { return false }
        guard maxY <= max(40, maxX / ratio) else { return false }
        return x > distance || (x > distance / 2 && velocityX > flickSpeed)
    }
}
