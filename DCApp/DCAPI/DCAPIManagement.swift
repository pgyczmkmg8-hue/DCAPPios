import Foundation

/// 차단 사유입니다. `custom`이면 `reason`을 함께 넘깁니다.
enum DCManagementBlockCategory: Int {
    case obscene = 1
    case advertisement = 2
    case cussWords = 3
    case spamming = 4
    case piracy = 5
    case defamation = 6
    case custom = 7
}

/// 매니저 관리 내역 분류입니다.
enum DCManagementHistoryCategory: String {
    case avoid
    case delete
    case setting
}

/// 비회원 이미지 차단 상태 값입니다.
enum DCManagementImageBlockStatus: String {
    case none = ""
    case a = "A"
    case p = "P"
    case m = "M"
    case pm = "P,M"
}

/// 이미지 차단에 필요한 값입니다. 글 이미지의 `data-rel1`/`data-rel2`에서 얻습니다.
struct DCManagementImageTarget {
    let rel1: String
    let rel2: String
}

/// dcinside.js `ManagementApi`입니다. 모두 로그인과 해당 갤러리 권한이 필요합니다.
extension DCClient {
    // MARK: - 글 관리

    /// 공지로 올리거나 내립니다. (`POST /api/_manager_request.php`, `mode=notify`)
    func managementSetNotice(gallery: String, no: Int) async throws -> [String: Any] {
        try await managementRequest(gallery: gallery, no: no, fields: [("mode", "notify")])
    }

    /// 개념글로 지정하거나 해제합니다. (`POST /api/_manager_request.php`, `mode=recommend`)
    func managementSetRecommend(gallery: String, no: Int) async throws -> [String: Any] {
        try await managementRequest(gallery: gallery, no: no, fields: [("mode", "recommend")])
    }

    /// 글을 끌어올립니다. (`POST /api/_manager_request.php`, `mode=bump`)
    func managementBump(gallery: String, no: Int) async throws -> [String: Any] {
        try await managementRequest(gallery: gallery, no: no, fields: [("mode", "bump")])
    }

    /// 말머리를 바꿉니다. (`POST /api/_manager_request.php`, `mode=headtext`)
    func managementChangeHeadText(gallery: String, no: Int, headNo: Int) async throws -> [String: Any] {
        try await managementRequest(gallery: gallery, no: no, fields: [
            ("mode", "headtext"),
            ("headtxt_no", String(headNo))
        ])
    }

    /// 공지 순서를 바꿉니다. `order`는 공지 글 번호를 원하는 순서대로 넘깁니다. (`POST /api/_manager_request.php`, `mode=change_noti`)
    func managementReorderNotices(gallery: String, no: Int, order: [Int]) async throws -> [String: Any] {
        var fields: [(String, String)] = [("mode", "change_noti")]
        for (index, noticeNo) in order.enumerated() { fields.append(("o_no[\(index)]", String(noticeNo))) }
        return try await managementRequest(gallery: gallery, no: no, fields: fields)
    }

    /// 오늘의 글로 고정합니다. (`POST /api/fixtoday`)
    func managementFixToday(gallery: String, no: Int) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost("/api/fixtoday", fields: [
            ("user_id", userId),
            ("id", gallery),
            ("no", String(no))
        ]).firstObject
    }

    // MARK: - 이미지 차단

    /// 글의 이미지를 차단합니다. (`POST /management/{minor,mini,person}/blockImg/{id}`)
    func managementBlockImage(
        gallery: String,
        no: Int,
        target: DCManagementImageTarget,
        imgSrc: String,
        subject: String
    ) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost(managementPath("blockImg", gallery: gallery), fields: [
            ("confirm_id", userId),
            ("no", String(no)),
            ("rel1", target.rel1),
            ("rel2", target.rel2),
            ("imgSrc", imgSrc),
            ("subject", subject)
        ]).firstObject
    }

    /// 이미지 차단을 풉니다. (`POST /management/{minor,mini,person}/blockImgClear/{id}`)
    func managementClearImageBlock(gallery: String, target: DCManagementImageTarget) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost(managementPath("blockImgClear", gallery: gallery), fields: [
            ("confirm_id", userId),
            ("rel1", target.rel1),
            ("rel2", target.rel2)
        ]).firstObject
    }

    // MARK: - 관리 내역·매니저

    /// 관리 내역입니다. (`POST /api/managehistory`)
    func managementHistory(
        gallery: String,
        category: DCManagementHistoryCategory? = nil,
        page: Int = 1,
        mine: Bool = false,
        search: String? = nil
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = [("confirm_id", try managementUserId()), ("id", gallery)]
        if let category { fields.append(("category", category.rawValue)) }
        fields.append(("page", String(page)))
        fields.append(("mylist", mine ? "1" : "0"))
        if let search { fields.append(("search", search)) }
        return try await appPost("/api/managehistory", fields: fields).firstObject
    }

    /// 매니저/부매니저 정보와 위임 가능 회원입니다. (`POST /api/manager_info`)
    func managementManagerInfo(gallery: String) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost("/api/manager_info", fields: [
            ("confirm_id", userId),
            ("id", gallery)
        ]).firstObject
    }

    /// 매니저 위임을 신청합니다. (`POST /api/manager_entrust`)
    func managementEntrust(gallery: String, memo: String) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost("/api/manager_entrust", fields: [
            ("confirm_id", userId),
            ("entrust_memo", memo),
            ("id", gallery)
        ]).firstObject
    }

    /// 매니저 임명 제안에 응답합니다. (`POST /minor/minor-appointagreemanager`)
    func managementRespondAppointment(gallery: String, mode: String, agree: Bool) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost("/minor/minor-appointagreemanager", fields: [
            ("id", gallery),
            ("confirm_id", userId),
            ("mode", mode),
            ("agree", agree ? "1" : "0")
        ]).firstObject
    }

    // MARK: - 이용자 차단

    /// 이용자를 차단합니다. `hours`는 시간 단위입니다. (`POST /api/minor_avoidadd`)
    @available(*, deprecated, message: "앱 5.3.40이 제거한 요청입니다. managementBlockUserURL의 웹페이지를 쓰세요.")
    func managementBlockUser(
        gallery: String,
        no: Int,
        commentNo: Int? = nil,
        hours: Int = 1,
        category: DCManagementBlockCategory = .custom,
        reason: String? = nil
    ) async throws -> [String: Any] {
        let userId = try managementUserId()
        return try await appPost("/api/minor_avoidadd", fields: [
            ("user_id", userId),
            ("_token", ""),
            ("avoid_hour", String(hours)),
            ("avoid_category", String(category.rawValue)),
            ("avoid_memo", category == .custom ? (reason ?? "") : ""),
            ("id", gallery),
            ("no", String(no)),
            ("comment_no", commentNo.map { String($0) } ?? "")
        ]).firstObject
    }

    /// 비회원 IP/통신사/이미지 차단을 설정합니다. (`POST m.dcinside.com/management/minor/nomember/{id}`)
    @available(*, deprecated, message: "앱 5.3.40이 제거한 요청입니다. managementSettingsURL의 웹페이지를 쓰세요.")
    func managementBlockNoMember(
        gallery: String,
        proxyUntil: Date? = nil,
        cellularUntil: Date? = nil,
        image: (until: Date, status: DCManagementImageBlockStatus)? = nil
    ) async throws -> [String: Any] {
        _ = try requireLogin()
        return try await appPost(DCConst.mobileBase + "/management/minor/nomember/" + gallery, fields: [
            ("proxyDate", managementDate(proxyUntil)),
            ("mobileDate", managementDate(cellularUntil)),
            ("imgDate", managementDate(image?.until)),
            ("imgStatus", image?.status.rawValue ?? "")
        ]).firstObject
    }

    // MARK: - 관리 웹페이지 주소

    /// 앱의 갤러리 관리 웹페이지 주소입니다. 메인 갤러리는 `main: true`. (`m.dcinside.com/management/{종류}/main/{id}`, 메인은 `gall.dcinside.com/management/mobile`)
    func managementSettingsURL(gallery: String, main: Bool = false) async throws -> URL {
        _ = try requireLogin()
        if main {
            return try await managementWebURL("https://" + DCConst.pcHost + "/management/mobile", items: [("id", gallery)])
        }
        let path = "/management/\(managementKind(gallery))/main/\(managementStripPrefix(gallery))"
        return try await managementWebURL(DCConst.mobileBase + path, items: [])
    }

    /// 앱의 이용자 차단 웹페이지 주소입니다. (`m.dcinside.com/api/minor_avoid`)
    func managementBlockUserURL(gallery: String, no: Int, commentNo: Int? = nil) async throws -> URL {
        _ = try requireLogin()
        var items: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let commentNo, commentNo != 0 { items.append(("comment_no", String(commentNo))) }
        return try await managementWebURL(DCConst.mobileBase + "/api/minor_avoid", items: items)
    }

    // MARK: - 내부 헬퍼

    /// 로그인 `user_id`를 꺼냅니다. 로그인이 아니면 오류입니다.
    private func managementUserId() throws -> String {
        try requireLogin().userId ?? ""
    }

    /// 글 관리 공통 요청입니다. (`POST /api/_manager_request.php`)
    private func managementRequest(gallery: String, no: Int, fields: [(String, String)]) async throws -> [String: Any] {
        var all: [(String, String)] = [
            ("id", gallery),
            ("user_id", try managementUserId()),
            ("no", String(no))
        ]
        all.append(contentsOf: fields)
        return try await appPost("/api/_manager_request.php", fields: all).firstObject
    }

    /// 이미지 차단 요청 경로입니다. (`/management/{종류}/{동작}/{id}`)
    private func managementPath(_ action: String, gallery: String) -> String {
        "/management/\(managementKind(gallery))/\(action)/\(managementStripPrefix(gallery))"
    }

    /// `mi$`/`pr$` 접두사로 관리 주소의 갤러리 종류를 정합니다. 접두사가 없으면 `minor`입니다.
    private func managementKind(_ gallery: String) -> String {
        if gallery.hasPrefix("mi$") { return "mini" }
        if gallery.hasPrefix("pr$") { return "person" }
        return "minor"
    }

    /// `mi$`/`pr$` 접두사를 뗀 갤러리 ID입니다.
    private func managementStripPrefix(_ gallery: String) -> String {
        gallery.hasPrefix("mi$") || gallery.hasPrefix("pr$") ? String(gallery.dropFirst(3)) : gallery
    }

    /// `appURL`에 쿼리를 덧붙입니다. `URLComponents`가 그대로 두는 `+`는 서버가 공백으로 읽지 않게 `%2B`로 바꿉니다.
    private func managementWebURL(_ base: String, items: [(String, String)]) async throws -> URL {
        let url = try await appURL(base)
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DCError.message("잘못된 주소: \(base)")
        }
        var pairs: [String] = []
        if let query = comps.percentEncodedQuery, !query.isEmpty {
            pairs.append(query.replacingOccurrences(of: "+", with: "%2B"))
        }
        for (key, value) in items { pairs.append("\(dcFormEncode(key))=\(dcFormEncode(value))") }
        comps.percentEncodedQuery = pairs.joined(separator: "&")
        guard let result = comps.url else { throw DCError.message("잘못된 주소: \(base)") }
        return result
    }

    /// 서울 시간 `YYYY.MM.DD HH:mm`입니다. 날짜가 없으면 빈 문자열입니다.
    private func managementDate(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy.MM.dd HH:mm"
        return formatter.string(from: date)
    }
}
