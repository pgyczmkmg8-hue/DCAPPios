import Foundation

/// 알림 설정 변경 값 (nil 항목은 그대로 둠) — dcinside.js `AlarmSettingUpdate`와 같은 키.
struct DCAlarmSettingUpdate {
    var useYn: Int? = nil
    var keyword: Int? = nil
    var attention: Int? = nil
    var recomm: Int? = nil
    var activity: Int? = nil
    var notify: Int? = nil
    var user: Int? = nil
    var recommArticle: Int? = nil
    var pum: Int? = nil
    var guestbook: Int? = nil
    var imgComment: Int? = nil
}

extension DCClient {
    // MARK: - 알림함

    /// 빈 페이지가 나올 때까지 알림함을 순회해 모두 모읍니다 — dcinside.js `messagePages`
    func alarmAllMessages(type: String = "I", startPage: Int = 1) async throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var previous: String?
        var page = max(1, startPage)
        for _ in 0..<200 {
            let pageItems = try await alarmMessages(type: type, page: page)
            let firstIdx = DCJson.str(pageItems.first?["idx"])
            if pageItems.isEmpty || (firstIdx.isEmpty == false && firstIdx == previous) { break }
            previous = firstIdx
            items.append(contentsOf: pageItems)
            page += 1
        }
        return items
    }

    /// 알림을 지웁니다 — dcinside.js `deleteMessages` (POST api/alarm/del_message, del_message[i])
    func alarmDeleteMessages(_ idx: [String]) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        for (index, value) in idx.enumerated() {
            fields.append(("del_message[\(index)]", value))
        }
        return try await alarmExtraPost("del_message", fields: fields)
    }

    /// 지운 알림을 되살립니다 — dcinside.js `restoreMessages` (POST api/alarm/restore)
    func alarmRestoreMessages(data: Any) async throws -> [String: Any] {
        let text: String
        if let s = data as? String {
            text = s
        } else if let d = try? JSONSerialization.data(withJSONObject: data, options: [.fragmentsAllowed]),
                  let s = String(data: d, encoding: .utf8) {
            text = s
        } else {
            text = "\(data)"
        }
        return try await alarmExtraPost("restore", fields: [
            ("restore_type", "del_restore"),
            ("restore_data", text)
        ])
    }

    /// 알림 설정을 바꿉니다(타입 있는 값) — POST api/alarm/setting
    func updateAlarmSettingsValues(_ update: DCAlarmSettingUpdate) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let v = update.useYn { fields.append(("use_yn", String(v))) }
        if let v = update.keyword { fields.append(("keyword", String(v))) }
        if let v = update.attention { fields.append(("attention", String(v))) }
        if let v = update.recomm { fields.append(("recomm", String(v))) }
        if let v = update.activity { fields.append(("activity", String(v))) }
        if let v = update.notify { fields.append(("notify", String(v))) }
        if let v = update.user { fields.append(("user", String(v))) }
        if let v = update.recommArticle { fields.append(("recomm_article", String(v))) }
        if let v = update.pum { fields.append(("pum", String(v))) }
        if let v = update.guestbook { fields.append(("guestbook", String(v))) }
        if let v = update.imgComment { fields.append(("img_comment", String(v))) }
        return try await updateAlarmSettings(fields)
    }

    // MARK: - 구독 (갤러리 없이)

    /// 구독 중인 글 목록 — GET api/alarm/article (type은 I/U)
    func notificationsArticles(type: String? = nil) async throws -> [String: Any] {
        var extra: [(String, String)] = []
        if let type, !type.isEmpty { extra.append(("type", type)) }
        let response = try await alarmExtraGet("article", extra: extra)
        return response.firstObject
    }

    /// 개념글 알림 갤러리 목록 — GET api/alarm/recomm
    func notificationsRecommends() async throws -> [String: Any] {
        let response = try await alarmExtraGet("recomm")
        return response.firstObject
    }

    /// 공지 알림 갤러리 목록 — GET api/alarm/notify
    func notificationsNotices() async throws -> [String: Any] {
        let response = try await alarmExtraGet("notify")
        return response.firstObject
    }

    // MARK: - 구독 (갤러리별)

    /// 갤러리의 구독 중인 글 목록 — GET api/alarm/article?id=&type=
    func galleryAlarmArticles(gallery: String, type: String? = nil) async throws -> [String: Any] {
        var extra: [(String, String)] = [("id", gallery)]
        if let type, !type.isEmpty { extra.append(("type", type)) }
        let response = try await alarmExtraGet("article", extra: extra)
        return response.firstObject
    }

    /// 글 알림을 구독합니다(메타데이터 직접 지정) — POST api/alarm/article
    func subscribeArticleExplicit(
        gallery: String,
        no: Int,
        galleryName: String,
        nickname: String,
        subject: String,
        writeTime: String? = nil
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("ko_name", galleryName),
            ("nickname", nickname),
            ("subject", subject)
        ]
        if let writeTime, !writeTime.isEmpty { fields.append(("write_time", writeTime)) }
        return try await alarmExtraPost("article", fields: fields)
    }

    /// 갤러리의 구독 중인 이용자 목록 — GET api/alarm/user?id=
    func galleryAlarmUsers(gallery: String) async throws -> [String: Any] {
        let response = try await alarmExtraGet("user", extra: [("id", gallery)])
        return response.firstObject
    }

    /// 이용자 새 글 알림을 구독합니다 — POST api/alarm/user
    func subscribeUser(gallery: String, userId: String, galleryName: String? = nil, nickname: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery), ("user_id", userId)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        if let nickname, !nickname.isEmpty { fields.append(("nickname", nickname)) }
        return try await alarmExtraPost("user", fields: fields)
    }

    /// 이용자 알림 구독을 끊습니다 — POST api/alarm/del_user
    func unsubscribeUser(gallery: String, userId: String) async throws -> [String: Any] {
        try await alarmExtraPost("del_user", fields: [("id", gallery), ("user_id", userId)])
    }

    /// 갤러리의 키워드 알림 목록 — GET api/alarm/keyword?id=
    func galleryAlarmKeywords(gallery: String) async throws -> [String: Any] {
        let response = try await alarmExtraGet("keyword", extra: [("id", gallery)])
        return response.firstObject
    }

    /// 갤러리의 키워드 알림을 모두 끊습니다 — POST api/alarm/del_keyword_all
    func unsubscribeAllKeywords(gallery: String) async throws -> [String: Any] {
        try await alarmExtraPost("del_keyword_all", fields: [("id", gallery)])
    }

    /// 개념글 알림 구독 — POST api/alarm/recomm
    func subscribeRecommend(gallery: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmExtraPost("recomm", fields: fields)
    }

    /// 개념글 알림 해제 — POST api/alarm/del_recomm
    func unsubscribeRecommend(gallery: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmExtraPost("del_recomm", fields: fields)
    }

    /// 공지 알림 구독 — POST api/alarm/notify
    func subscribeNotice(gallery: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmExtraPost("notify", fields: fields)
    }

    /// 공지 알림 해제 — POST api/alarm/del_notify
    func unsubscribeNotice(gallery: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmExtraPost("del_notify", fields: fields)
    }

    /// 댓글 알림을 켭니다 — POST api/comment_del.php (mode=comment_noti)
    func subscribeCommentAlert(gallery: String, no: Int, commentNo: Int) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        fields.append(("client_token", try await clientToken()))
        fields.append(("id", gallery))
        fields.append(("no", String(no)))
        fields.append(("board_id", ""))
        fields.append(("mode", "comment_noti"))
        fields.append(("best_chk", "N"))
        fields.append(("best_comno", "0"))
        fields.append(("comment_no", String(commentNo)))
        let response = try await http.request("POST", DCConst.appBase + "/api/comment_del.php", fields: fields)
        return response.firstObject
    }

    /// 글의 알림 구독 상태 — GET api/alarm/get_article_config
    func articleAlarmConfig(gallery: String, no: Int, user: String? = nil) async throws -> [String: Any] {
        var extra: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let user, !user.isEmpty { extra.append(("user", user)) }
        let response = try await alarmExtraGet("get_article_config", extra: extra)
        return response.firstObject
    }

    /// 마이너 갤러리 매니저 알림 — POST api/alarm/minor-notification (로그인 필요)
    func minorNotification(gallery: String) async throws -> [String: Any] {
        let session = try requireLogin()
        let response = try await http.request("POST", DCConst.appBase + "/api/alarm/minor-notification", fields: [
            ("id", gallery),
            ("confirm_id", session.userId ?? "")
        ])
        return response.firstObject
    }

    /// 마이너 갤러리 매니저 알림 확인 — POST api/alarm/minor-notificationconfirm (로그인 필요)
    func confirmMinorNotification(gallery: String, no: Int) async throws -> [String: Any] {
        let session = try requireLogin()
        let response = try await http.request("POST", DCConst.appBase + "/api/alarm/minor-notificationconfirm", fields: [
            ("id", gallery),
            ("confirm_id", session.userId ?? ""),
            ("no", String(no))
        ])
        return response.firstObject
    }

    // MARK: - private helpers

    private func alarmExtraGet(_ path: String, extra: [(String, String)] = []) async throws -> DCHttpResponse {
        let token = try await clientToken()
        return try await http.request("GET", DCConst.appBase + "/api/alarm/\(path)", query: [("client_id", token)] + extra)
    }

    private func alarmExtraPost(_ path: String, fields: [(String, String)] = []) async throws -> [String: Any] {
        let token = try await clientToken()
        let response = try await http.request("POST", DCConst.appBase + "/api/alarm/\(path)", fields: [("client_id", token)] + fields)
        return response.firstObject
    }
}
