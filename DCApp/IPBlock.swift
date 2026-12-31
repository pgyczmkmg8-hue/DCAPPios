import Foundation

/// 디시가 글·댓글을 막은 이유가 '지금 쓰는 IP'인지 (통신사 공용 IP 등). 글쓰기와 댓글이 같이 씀
/// 디시 스크립트의 기준: 실패 사유에 '통신사 IP' 또는 'VPN IP'가 들어 있으면 IP 안내 창을 띄움
nonisolated enum IPBlock {
    /// VPN으로 IP를 바꾸면 풀릴 수 있는 차단. VPN·해외 IP를 막는 안내, 입력 오류·도배·요청 제한·계정 문제는 아님
    static func matches(_ message: String) -> Bool {
        let m = normalized(message)
        guard !m.isEmpty, !blocksVPN(m) else { return false }
        // 글·댓글·추천을 함께 나열하는 디시 안내는 추천 단독 오류보다 먼저 판별한다.
        if m.hasPrefix("[통신사 ip 제한]") || m.hasPrefix("[통신사ip 제한]") { return true }
        // "[비회원 제한] … 통신사 IP(LTE, 5G 연결)는 글, 댓글 쓰기와 추천이 불가능합니다": '추천'이 함께 적혀 있어도 글·댓글 차단임
        if m.range(of: "통신사 ?(ip|아이피)", options: .regularExpression) != nil, !m.contains("등록 응답이 없어요"),
           ["쓰기", "댓글", "작성", "등록"].contains(where: { m.contains($0) }),
           ["불가", "제한", "차단", "금지", "할 수 없", "쓸 수 없"].contains(where: { m.contains($0) }) { return true }
        let other = ["추천", "금지어", "금칙어", "너무 많은 요청", "등록 응답이 없어요",
                     "차단 등록", "차단 해제", "차단이 해제", "차단을 해제", "차단하시", "차단할"]      // 앱의 안내, 사용자가 직접 하는 차단
        guard !other.contains(where: { m.contains($0) }) else { return false }
        if m.contains("통신사 ip") || m.contains("통신사ip") || m.contains("통신사 아이피") { return true }
        let aboutIP = m.contains("통신사") || m.contains("아이피")
            || m.range(of: "(^|[^a-z0-9])ip([^a-z0-9]|$)", options: .regularExpression) != nil
        let blocked = ["차단", "제한", "금지", "불가", "막혀", "막힌", "할 수 없", "하실 수 없", "쓸 수 없"]
        return aboutIP && blocked.contains { m.contains($0) }
    }

    /// VPN·프록시·해외 IP를 막는 안내 → VPN을 켜면 오히려 막힘
    static func blocksVPN(_ message: String) -> Bool {
        let m = normalized(message)
        return ["vpn", "프록시", "proxy", "해외 ip", "해외ip", "해외 아이피", "해외에서"].contains { m.contains($0) }
    }

    private static func normalized(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
