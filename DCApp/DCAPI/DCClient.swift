import Foundation

struct DCAPISession: Codable, Equatable {
    enum Kind: String, Codable {
        case anonymous
        case login
    }

    var kind: Kind
    var nickname: String?
    var id: String?
    var password: String
    var userId: String?
    var name: String?
    var userNo: String? = nil

    var summary: String {
        switch kind {
        case .login:
            return "로그인 \(id ?? "") (\(name ?? ""), user_id \(userId ?? ""))"
        case .anonymous:
            return "유동닉 \(nickname ?? "")"
        }
    }
}

enum DCWriteBlock {
    case text(String)
    case html(String)
    case image(DCFilePart)
    case dccon(tag: String, detailIdx: Int, packageIdx: Int?)
}

enum DCCaptcha {
    static func newKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    static func url(kind: String, key: String, gallery: String = "") -> String {
        var url: String
        switch kind {
        case "login":
            url = DCConst.appBase + "/captcha/code?id=login_botchk&type=L&dccode=" + dcFormEncode(key)
        case "article":
            url = DCConst.appBase + "/code.php?id=\(dcFormEncode(gallery))&dccode=\(dcFormEncode(key))"
        case "comment":
            url = DCConst.appBase + "/code_reple.php?type=C&id=\(dcFormEncode(gallery))&dccode=\(dcFormEncode(key))"
        default:
            url = DCConst.appBase + "/code_reple.php?type=R&id=\(dcFormEncode(gallery))&dccode=\(dcFormEncode(key))"
        }
        return url
    }
}

@MainActor
final class DCClient {
    let http = DCHttp()
    let auth: DCAuth
    private(set) var session: DCAPISession?

    var onLog: ((String) -> Void)?
    var onStateChanged: (() -> Void)?

    init() {
        let creds = DCSecretStore.loadCredentials()
        auth = DCAuth(http: http, credentials: creds)
        session = DCSecretStore.loadSession()

        let httpRef = http
        let authRef = auth
        http.appIdProvider = { try await authRef.appId() }
        http.appIdRefresher = { try await authRef.refreshAppId() }
        http.reloginProvider = { [weak self] in await self?.relogin() ?? false }
        http.writeIdSettle = { [weak auth] in await auth?.waitForWriteSettle() }
        http.logger = { [weak self] line in self?.onLog?(line) }
        auth.onCredentialsChanged = { creds in DCSecretStore.saveCredentials(creds) }
        _ = httpRef
    }

    private func log(_ line: String) {
        onLog?(line)
    }

    private func setSession(_ newValue: DCAPISession?) {
        session = newValue
        DCSecretStore.saveSession(newValue)
        onStateChanged?()
    }

    /// 기기 인증 정보를 지우고 세션도 로그아웃합니다.
    func resetAll() {
        auth.reset()
        setSession(nil)
    }

    // MARK: - 로그인

    func login(
        id: String,
        password: String,
        otp: String? = nil,
        otpToken: String? = nil,
        captchaKey: String? = nil,
        captchaCode: String? = nil,
        mode: String = "login_normal"
    ) async throws -> DCAPISession {
        var fields: [(String, String)] = [
            ("user_id", id),
            ("user_pw", password),
            ("mode", mode),
            ("client_token", try await auth.ensureClientToken())
        ]
        if let captchaKey, !captchaKey.isEmpty { fields.append(("rand_code", captchaKey)) }
        if let captchaCode, !captchaCode.isEmpty { fields.append(("captcha_code", captchaCode)) }
        if let otp, !otp.isEmpty {
            fields.append(("otp_num", otp))
            fields.append(("auth_mode", "otp"))
        }
        if let otpToken, !otpToken.isEmpty { fields.append(("otp_auto", otpToken)) }

        let response = try await http.request(
            "POST",
            DCConst.signBase + "/api/login",
            fields: fields,
            appId: false,
            raw: true
        )
        let object = response.firstObject
        let userId = DCJson.str(object["user_id"])
        if DCJson.bool(object["result"]) && !userId.isEmpty {
            let userNo = DCJson.str(object["user_no"])
            let newSession = DCAPISession(
                kind: .login,
                id: id,
                password: password,
                userId: userId,
                name: DCJson.str(object["name"]),
                userNo: userNo.isEmpty ? nil : userNo
            )
            setSession(newSession)
            return newSession
        }

        let cause = DCJson.str(object["cause"]).isEmpty ? "로그인에 실패했습니다." : DCJson.str(object["cause"])
        if DCJson.str(object["is_otp"]) == "1"
            || cause.range(of: "otp|2차", options: [.regularExpression, .caseInsensitive]) != nil {
            let token = DCJson.str(object["otp_token"])
            throw DCError.otp(cause: cause, otpToken: token.isEmpty ? nil : token, response: response.json)
        }
        if DCJson.isCaptchaCause(cause) {
            throw DCError.captcha(cause: cause, response: response.json)
        }
        throw DCError.api(cause: cause, response: response.json)
    }

    /// 저장된 아이디/비밀번호로 앱처럼 `login_quick` 재로그인하고, 실패하면 `login_normal`로 한 번 더 시도합니다.
    private func relogin() async -> Bool {
        guard let current = session, current.kind == .login, let id = current.id else { return false }
        if let quick = try? await login(id: id, password: current.password, mode: "login_quick") {
            log("↻ login_quick 재로그인 성공")
            return quick.kind == .login
        }
        if let normal = try? await login(id: id, password: current.password) {
            log("↻ login_normal 재로그인 성공")
            return normal.kind == .login
        }
        return false
    }

    func useAnonymous(nickname: String, password: String) {
        setSession(DCAPISession(kind: .anonymous, nickname: nickname, password: password, userId: nil, name: nil))
    }

    func logout() {
        setSession(nil)
    }

    var loginUserId: String? {
        session?.kind == .login ? session?.userId : nil
    }

    func requireSession() throws -> DCAPISession {
        guard let session else { throw DCError.sessionRequired("세션이 필요합니다. 로그인하거나 유동닉을 설정하세요.") }
        return session
    }

    func requireLogin() throws -> DCAPISession {
        guard let session, session.kind == .login, let uid = session.userId, !uid.isEmpty else {
            throw DCError.loginRequired
        }
        return session
    }

    func clientToken() async throws -> String {
        try await auth.ensureClientToken()
    }

    /// app_id와 로그인 confirm_id를 붙인 앱 웹뷰 URL입니다.
    func appURL(_ base: String) async throws -> URL {
        guard var comps = URLComponents(string: base) else { throw DCError.message("잘못된 주소: \(base)") }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "app_id", value: try await auth.appId()))
        if let uid = loginUserId { items.append(URLQueryItem(name: "confirm_id", value: uid)) }
        comps.queryItems = items
        guard let url = comps.url else { throw DCError.message("잘못된 주소: \(base)") }
        return url
    }

    /// app.dcinside.com API GET (긴 주소도 그대로 받습니다. app_id는 http가 붙입니다)
    func appGet(_ pathOrURL: String, query: [(String, String)] = [], appId: Bool? = nil, raw: Bool = false) async throws -> DCHttpResponse {
        let url = pathOrURL.hasPrefix("http") ? pathOrURL : DCConst.appBase + pathOrURL
        return try await http.request("GET", url, query: query, appId: appId, raw: raw)
    }

    /// app.dcinside.com API POST
    func appPost(_ pathOrURL: String, fields: [(String, String)] = [], files: [DCFilePart] = [], appId: Bool? = nil, raw: Bool = false) async throws -> DCHttpResponse {
        let url = pathOrURL.hasPrefix("http") ? pathOrURL : DCConst.appBase + pathOrURL
        return try await http.request("POST", url, fields: fields, files: files, appId: appId, raw: raw)
    }

    // MARK: - 글

    func listGallery(_ gallery: String, page: Int = 1) async throws -> [String: Any] {
        var params: [(String, String)] = [("id", gallery), ("page", String(page))]
        if let uid = loginUserId { params.append(("confirm_id", uid)) }
        let response = try await http.request("GET", DCConst.appBase + "/api/gall_list_new.php", query: params)
        return response.firstObject
    }

    func readArticle(gallery: String, no: Int) async throws -> [String: Any] {
        var params: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("client_id", try await auth.ensureClientToken())
        ]
        if let uid = loginUserId { params.append(("confirm_id", uid)) }
        let response = try await http.request("GET", DCConst.appBase + "/api/gall_view_new.php", query: params)
        return response.firstObject
    }

    func write(
        gallery: String,
        subject: String,
        blocks: [DCWriteBlock],
        head: (no: Int, name: String)? = nil,
        secret: Bool = false,
        secretPassword: String? = nil,
        articleNo: Int? = nil,
        useGalleryNickname: Bool = false,
        captcha: (key: String, code: String)? = nil,
        validateOnly: Bool = false,
        sessionOverride: DCAPISession? = nil
    ) async throws -> [String: Any] {
        let session: DCAPISession
        if let sessionOverride { session = sessionOverride } else { session = try requireSession() }
        var fields: [(String, String)] = [
            ("id", gallery),
            ("mode", validateOnly ? "validate" : (articleNo != nil ? "modify" : "write")),
            ("client_token", try await auth.ensureClientToken())
        ]
        if let articleNo, !validateOnly { fields.append(("no", String(articleNo))) }
        if let head {
            fields.append(("head_name", head.name))
            fields.append(("head_no", String(head.no)))
        }
        fields.append(("subject", dcFormEncode(subject)))
        if session.kind == .anonymous {
            fields.append(("name", dcFormEncode(session.nickname ?? "")))
            fields.append(("password", session.password))
        } else {
            fields.append(("user_id", session.userId ?? ""))
        }
        if let captcha {
            fields.append(("code", captcha.key))
            fields.append(("dcblock", captcha.code))
        }
        fields.append(("fix", ""))
        fields.append(("secret_use", secret ? "1" : "0"))
        if let secretPassword, !secretPassword.isEmpty { fields.append(("secret_password", secretPassword)) }
        fields.append(("is_quick", "0"))
        fields.append(("use_gall_nickname", useGalleryNickname ? "1" : "0"))
        fields.append(("not_allowed_pum", "0"))
        if !validateOnly && articleNo == nil { fields.append(("write_movie", "0")) }

        var files: [DCFilePart] = []
        var images = 0
        for (index, block) in blocks.enumerated() {
            let key = "memo_block[\(index)]"
            switch block {
            case .text(let text):
                fields.append((key, dcEncodeMemo("<div>\(dcTextToHtml(text))</div>")))
            case .html(let html):
                fields.append((key, dcEncodeMemo(html)))
            case .image(let file):
                fields.append((key, "Dc_App_Img_\(images)"))
                files.append(DCFilePart(field: "upload[\(images)]", filename: file.filename, mimeType: file.mimeType, data: file.data))
                images += 1
            case .dccon(let tag, let detailIdx, let packageIdx):
                fields.append((key, dcEncodeMemo(tag)))
                if let packageIdx {
                    fields.append(("detail_idx[\(index)]", "\(packageIdx)|dccon|\(detailIdx)"))
                } else {
                    fields.append(("detail_idx[\(index)]", String(detailIdx)))
                }
            }
        }

        let response = try await http.request(
            "POST",
            DCConst.uploadBase + "/_app_write_api.php",
            fields: fields,
            files: files
        )
        return response.firstObject
    }

    // MARK: - 댓글

    func listComments(gallery: String, no: Int, page: Int = 1, sort: String? = nil) async throws -> [String: Any] {
        var params: [(String, String)] = [("id", gallery), ("no", String(no)), ("re_page", String(page))]
        if let sort {
            params.append(("csort", sort))
        } else {
            params.append(("style", "new"))
        }
        if let uid = loginUserId { params.append(("user_id", uid)) }
        let response = try await http.request("GET", DCConst.appBase + "/api/comment_new.php", query: params)
        return response.firstObject
    }

    func writeComment(
        gallery: String,
        no: Int,
        content: String,
        parent: (commentNo: Int, userId: String)? = nil,
        mention: Bool = false,
        commentNo: Int? = nil,
        best: (bestChk: String, bestComid: String?, bestComno: Int)? = nil,
        useGalleryNickname: Bool = false,
        bigDccon: Bool = false,
        captcha: (key: String, code: String)? = nil
    ) async throws -> [String: Any] {
        let session = try requireSession()
        let mode: String
        if commentNo != nil { mode = "com_modify" }
        else if parent != nil { mode = mention ? "com_mention" : "com_reple" }
        else { mode = "com_write" }

        var fields: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("board_id", ""),
            ("best_chk", best?.bestChk ?? "N")
        ]
        if let bestComid = best?.bestComid, !bestComid.isEmpty { fields.append(("best_comid", bestComid)) }
        fields.append(("best_comno", String(best?.bestComno ?? 0)))
        fields.append(("mode", mode))
        if commentNo == nil {
            fields.append(("reple_id", parent?.userId ?? ""))
        }
        if let targetNo = commentNo ?? parent?.commentNo {
            fields.append(("comment_no", String(targetNo)))
        }
        if session.kind == .anonymous {
            fields.append(("comment_nick", session.nickname ?? ""))
            fields.append(("comment_pw", session.password))
        } else {
            fields.append(("user_id", session.userId ?? ""))
        }
        fields.append(("client_token", try await auth.ensureClientToken()))
        fields.append(("use_gall_nickname", useGalleryNickname ? "1" : "0"))
        if let captcha {
            fields.append(("rand_code", captcha.key))
            fields.append(("captcha_code", captcha.code))
        }
        fields.append(("use_bigdccon", bigDccon ? "1" : "0"))
        fields.append(("comment_memo", content))

        let response = try await http.request("POST", DCConst.appBase + "/api/comment_ok.php", fields: fields)
        return response.firstObject
    }

    // MARK: - 알림

    private func alarmGet(_ path: String, extra: [(String, String)] = []) async throws -> [String: Any] {
        let token = try await auth.ensureClientToken()
        var params: [(String, String)] = [("client_id", token)]
        params.append(contentsOf: extra)
        let response = try await http.request("GET", DCConst.appBase + "/api/alarm/\(path)", query: params)
        return response.firstObject
    }

    private func alarmPost(_ path: String, fields: [(String, String)] = []) async throws -> [String: Any] {
        let token = try await auth.ensureClientToken()
        var all: [(String, String)] = [("client_id", token)]
        all.append(contentsOf: fields)
        let response = try await http.request("POST", DCConst.appBase + "/api/alarm/\(path)", fields: all)
        return response.firstObject
    }

    func alarmMessages(type: String, page: Int = 1) async throws -> [[String: Any]] {
        let result = try await alarmGet("message", extra: [("type", type), ("page", String(page))])
        return DCJson.list(result["lists"])
    }

    func alarmDeleteAll() async throws -> [String: Any] {
        try await alarmPost("del_all_message")
    }

    func alarmSettings() async throws -> [String: Any] {
        try await alarmGet("setting")
    }

    func updateAlarmSettings(_ fields: [(String, String)]) async throws -> [String: Any] {
        try await alarmPost("setting", fields: fields)
    }

    func alarmSubscriptions(kind: String, gallery: String? = nil, type: String? = nil) async throws -> [String: Any] {
        var extra: [(String, String)] = []
        if let gallery, !gallery.isEmpty { extra.append(("id", gallery)) }
        if let type, !type.isEmpty { extra.append(("type", type)) }
        return try await alarmGet(kind, extra: extra)
    }

    func alarmSubscribableList(kind: String, gallery: String? = nil) async throws -> [[String: Any]] {
        let result = try await alarmSubscriptions(kind: kind, gallery: gallery)
        return DCJson.list(result["lists"])
    }

    func subscribeKeyword(gallery: String, keyword: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("keyword", keyword), ("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmPost("keyword", fields: fields)
    }

    func unsubscribeKeyword(gallery: String, keyword: String, galleryName: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("keyword", keyword), ("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmPost("del_keyword", fields: fields)
    }

    func subscribeGalleryTopic(gallery: String, kind: String, galleryName: String? = nil, enabled: Bool) async throws -> [String: Any] {
        // kind: recom → recomm/del_recomm, notify → notify/del_notify
        let path: String
        switch (kind, enabled) {
        case ("recom", true): path = "recomm"
        case ("recom", false): path = "del_recomm"
        case ("notify", true): path = "notify"
        default: path = "del_notify"
        }
        var fields: [(String, String)] = [("id", gallery)]
        if let galleryName, !galleryName.isEmpty { fields.append(("ko_name", galleryName)) }
        return try await alarmPost(path, fields: fields)
    }

    func subscribeArticle(gallery: String, no: Int) async throws -> [String: Any] {
        let view = try await readArticle(gallery: gallery, no: no)
        let info = DCJson.first(view["view_info"])
        let subject = DCJson.str(info["subject"])
        let nickname = DCJson.str(info["name"])
        var galleryName = gallery
        if let list = try? await listGallery(gallery, page: 1),
           let firstInfo = DCJson.list(list["gall_info"]).first {
            let title = DCJson.str(firstInfo["gall_title"])
            if !title.isEmpty { galleryName = title }
        }
        return try await alarmPost("article", fields: [
            ("id", gallery),
            ("no", String(no)),
            ("ko_name", galleryName),
            ("nickname", nickname),
            ("subject", subject)
        ])
    }

    func unsubscribeArticle(gallery: String, no: Int) async throws -> [String: Any] {
        try await alarmPost("del_article", fields: [
            ("article_type", "A"),
            ("type", "U"),
            ("id", gallery),
            ("no", String(no))
        ])
    }

    func setReceive(gallery: String, no: Int, receive: Bool) async throws -> [String: Any] {
        try await alarmPost("receive", fields: [("id", gallery), ("no", String(no)), ("receive", receive ? "1" : "0")])
    }

    // MARK: - 캡챠

    func fetchCaptchaImage(kind: String, key: String, gallery: String = "") async -> Data? {
        let url = DCCaptcha.url(kind: kind, key: key, gallery: gallery)
        guard let (data, response) = try? await http.fetch(url), (response.statusCode == 200) else { return nil }
        return data
    }
}
