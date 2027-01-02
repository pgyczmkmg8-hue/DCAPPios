import Foundation

/// 게시글 검색 대상입니다.
enum DCArticleSearchType: String {
    case subjectM = "subject_m"
    case subject
    case memo
    case name
    case comment
    case date
}

/// 게시글 목록 필터입니다.
enum DCGalleryListFilter: String {
    case recommend
    case notice
    case best
}

/// 업로드 제한 확인 대상입니다.
enum DCUploadRestrictionKind: String {
    case img
    case movie
}

/// 게시글 목록 조회 옵션입니다.
struct DCArticleListOptions {
    var page: Int = 1
    var searchKeyword: String?
    var searchType: DCArticleSearchType = .subjectM
    var searchPos: String?
    var headId: Int?
    var filter: DCGalleryListFilter?
    var thumbnail: Bool = false
    var lastHeadNum: String?
    var date: String?
}

/// 확장 글쓰기/수정 옵션입니다. (`ArticleWriteOptions`)
struct DCArticleWriteOptions {
    var articleNo: Int?
    var headText: (no: Int, name: String)?
    var captcha: (key: String, code: String)?
    var adultCode: String?
    var secret: Bool = false
    var secretPassword: String?
    var autoDeleteTime: String?
    var fix: Bool = false
    var useGalleryNickname: Bool = false
    var vote: String?
    var aiVote: String?
    var movies: [String] = []
    var deleteFiles: [String] = []
    var pum: [(String, String)] = []
    var validateOnly: Bool = false
}

/// 투표 생성 옵션입니다.
struct DCPollCreateOptions {
    var title: String
    var items: [String]
    var images: [DCFilePart?] = []
    var multiple: Int?
    var preview: Bool = false
    var endDate: String?
    var permission: String?
}

/// AI 투표 초안 생성 옵션입니다.
struct DCAiPollCreateOptions {
    var subject: String
    var memo: String
    var articleNo: Int?
    var source: (gallery: String, no: Int)?
    var multiple: Bool = false
    var permission: String?
    var endsAt: String?
}

/// AI 투표 초안 수정 옵션입니다.
struct DCAiPollDraftUpdate {
    var title: String?
    var options: [String]?
    var multiple: Bool?
    var permission: String?
    var endsAt: String?
}

extension DCClient {
    // MARK: - Gallery

    /// 검색/말머리/필터/썸네일/날짜 옵션 포함 게시글 목록 조회 (`GET /api/gall_list_new.php`)
    func listGalleryFull(_ gallery: String, options: DCArticleListOptions = DCArticleListOptions()) async throws -> [String: Any] {
        var params: [(String, String)] = [
            ("id", gallery),
            ("page", String(options.page))
        ]
        if let keyword = options.searchKeyword, !keyword.isEmpty {
            params.append(("s_type", options.searchType.rawValue))
            params.append(("serVal", keyword))
            if let pos = options.searchPos, !pos.isEmpty {
                params.append(("ser_pos", pos))
            }
        }
        if let uid = loginUserId {
            params.append(("confirm_id", uid))
        }
        if let headId = options.headId {
            params.append(("headid", String(headId)))
        }
        if let lastHeadNum = options.lastHeadNum, !lastHeadNum.isEmpty {
            params.append(("pageLastHeadnum", lastHeadNum))
        }
        if options.thumbnail {
            params.append(("boardtype", "I"))
        }
        if let date = options.date, !date.isEmpty {
            params.append(("date", date))
        }
        if let filter = options.filter {
            params.append((filter.rawValue, "1"))
        }
        let response = try await appGet("/api/gall_list_new.php", query: params)
        return response.firstObject
    }

    /// 빈 페이지나 같은 페이지가 나올 때까지 목록을 페이지 단위로 순회 (`GET /api/gall_list_new.php`)
    func galleryPages(_ gallery: String, options: DCArticleListOptions = DCArticleListOptions()) -> AsyncThrowingStream<[String: Any], Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                var previous: Int?
                var page = options.page
                do {
                    while !Task.isCancelled {
                        var pageOptions = options
                        pageOptions.page = page
                        let result = try await self.listGalleryFull(gallery, options: pageOptions)
                        let items = DCJson.list(result["gall_list"])
                        guard let firstItem = items.first, firstItem["no"] != nil else {
                            break
                        }
                        let firstNo = DCJson.int(firstItem["no"])
                        if firstNo == previous {
                            break
                        }
                        previous = firstNo
                        continuation.yield(result)
                        page += 1
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// 모든 옵션을 지원하는 글 작성/수정/검증 (`POST upload.dcinside.com/_app_write_api.php`)
    func writeArticleFull(
        gallery: String,
        subject: String,
        blocks: [DCWriteBlock],
        options: DCArticleWriteOptions = DCArticleWriteOptions(),
        sessionOverride: DCAPISession? = nil
    ) async throws -> [String: Any] {
        let activeSession: DCAPISession
        if let sessionOverride {
            activeSession = sessionOverride
        } else {
            activeSession = try requireSession()
        }
        let mode = options.validateOnly ? "validate" : (options.articleNo != nil ? "modify" : "write")
        var fields: [(String, String)] = [
            ("id", gallery),
            ("mode", mode),
            ("client_token", try await clientToken())
        ]
        if let articleNo = options.articleNo, !options.validateOnly {
            fields.append(("no", String(articleNo)))
        }
        if let head = options.headText {
            fields.append(("head_name", head.name))
            fields.append(("head_no", String(head.no)))
        }
        fields.append(("subject", dcFormEncode(subject)))
        if activeSession.kind == .anonymous {
            if let adultCode = options.adultCode, !adultCode.isEmpty {
                fields.append(("adult_code", adultCode))
            }
            fields.append(("name", dcFormEncode(activeSession.nickname ?? "")))
            fields.append(("password", activeSession.password))
        } else {
            fields.append(("user_id", activeSession.userId ?? ""))
        }
        for (index, fileId) in options.deleteFiles.enumerated() {
            fields.append(("file_del_img[\(index)]", fileId))
        }
        if let captcha = options.captcha {
            fields.append(("code", captcha.key))
            fields.append(("dcblock", captcha.code))
        }
        fields.append(("fix", options.fix ? "true" : ""))
        let useSecret = options.secret || !(options.secretPassword?.isEmpty ?? true)
        fields.append(("secret_use", useSecret ? "1" : "0"))
        if let secretPassword = options.secretPassword, !secretPassword.isEmpty {
            fields.append(("secret_password", secretPassword))
        }
        if let vote = options.vote, !vote.isEmpty {
            fields.append(("vote", vote))
        }
        if let aiVote = options.aiVote, !aiVote.isEmpty {
            fields.append(("aivote", aiVote))
        }
        if let autoDeleteTime = options.autoDeleteTime, !autoDeleteTime.isEmpty {
            fields.append(("auto_del_time", autoDeleteTime))
        }
        for (index, movie) in options.movies.enumerated() {
            fields.append(("movie_data[\(index)]", movie))
        }
        fields.append(("is_quick", "0"))
        fields.append(("use_gall_nickname", options.useGalleryNickname ? "1" : "0"))
        fields.append(contentsOf: options.pum)
        fields.append(("not_allowed_pum", "0"))
        if !options.validateOnly && options.articleNo == nil {
            fields.append(("write_movie", options.movies.isEmpty ? "0" : "1"))
        }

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

    /// 연관 갤러리/디시콘 정보 조회 (`POST /api/relation_list.php`)
    func relatedGalleryArticles(gallery: String) async throws -> [String: Any] {
        let response = try await appPost("/api/relation_list.php", fields: [
            ("id", gallery),
            ("client_token", try await clientToken())
        ])
        return response.firstObject
    }

    /// 투표 생성 (`POST upload.dcinside.com/_app_vote_upload.php`)
    func createPoll(gallery: String, options: DCPollCreateOptions) async throws -> [String: Any] {
        var fields: [(String, String)] = [
            ("id", gallery),
            ("client_token", try await clientToken())
        ]
        if let uid = loginUserId {
            fields.append(("user_id", uid))
        }
        fields.append(("title", options.title))
        let hasMultiple = (options.multiple ?? 0) != 0
        fields.append(("multi", hasMultiple ? "1" : "0"))
        if let multiple = options.multiple, multiple != 0 {
            fields.append(("multi_cnt", String(format: "%02d", multiple)))
        }
        fields.append(("preview", options.preview ? "01" : "00"))
        if let endDate = options.endDate, !endDate.isEmpty {
            fields.append(("end_date_set", "1"))
            fields.append(("end_date", endDate))
        } else {
            fields.append(("end_date_set", "0"))
        }
        if let permission = options.permission, !permission.isEmpty {
            fields.append(("permission", permission))
        }
        for (index, item) in options.items.enumerated() {
            fields.append(("voteItem[\(index)]", item))
        }
        var files: [DCFilePart] = []
        for (index, image) in options.images.enumerated() {
            if let image {
                files.append(DCFilePart(field: "vote_img[\(index)]", filename: image.filename, mimeType: image.mimeType, data: image.data))
            }
        }
        let response = try await http.request(
            "POST",
            DCConst.uploadBase + "/_app_vote_upload.php",
            fields: fields,
            files: files
        )
        return response.firstObject
    }

    /// AI 투표 초안 생성 (`POST /api/aivote/create`)
    func createAiPoll(gallery: String, options: DCAiPollCreateOptions) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        fields.append(("id", gallery))
        fields.append(("subject", options.subject))
        fields.append(("memo", options.memo))
        if let articleNo = options.articleNo { fields.append(("no", String(articleNo))) }
        if let source = options.source {
            fields.append(("src_gall_id", source.gallery))
            fields.append(("src_no", String(source.no)))
        }
        fields.append(("multi", options.multiple ? "1" : "0"))
        if let permission = options.permission, !permission.isEmpty { fields.append(("permission", permission)) }
        if let endsAt = options.endsAt, !endsAt.isEmpty { fields.append(("ends_at", endsAt)) }
        let response = try await appPost("/api/aivote/create", fields: fields)
        return response.firstObject
    }

    /// AI 투표 초안 조회 (`POST /api/aivote/draft`)
    func aiPollDraft(gallery: String, key: String) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        fields.append(("id", gallery))
        fields.append(("key", key))
        let response = try await appPost("/api/aivote/draft", fields: fields)
        return response.firstObject
    }

    /// AI 투표 초안 저장 (`POST /api/aivote/draft_save`)
    func saveAiPollDraft(gallery: String, key: String, draft: DCAiPollDraftUpdate) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        fields.append(("id", gallery))
        fields.append(("key", key))
        if let title = draft.title { fields.append(("title", title)) }
        if let options = draft.options {
            for (index, option) in options.enumerated() {
                fields.append(("options[\(index)]", option))
            }
        }
        if let multiple = draft.multiple { fields.append(("multi", multiple ? "1" : "0")) }
        if let permission = draft.permission { fields.append(("permission", permission)) }
        if let endsAt = draft.endsAt { fields.append(("ends_at", endsAt)) }
        let response = try await appPost("/api/aivote/draft_save", fields: fields)
        return response.firstObject
    }

    /// 갤러리 소개/매니저/미니갤 정보 조회 (`POST /api/minor_info` 또는 `/api/gall_info`)
    func galleryInfo(gallery: String, main: Bool = false) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        let path = main ? "/api/gall_info" : "/api/minor_info"
        let response = try await appPost(path, fields: fields)
        return response.firstObject
    }

    /// 인물 갤러리 프로필 조회 (`GET /api/person_profile`)
    func personGalleryProfile(gallery: String) async throws -> [String: Any] {
        let response = try await appGet("/api/person_profile", query: [("id", gallery)])
        return response.firstObject
    }

    /// 펌 갤러리 정보 조회 (`GET /api/pum/gall_info`)
    func pumGalleryInfo(gallery: String) async throws -> [String: Any] {
        var query: [(String, String)] = [("id", gallery)]
        if let uid = loginUserId { query.append(("confirm_id", uid)) }
        let response = try await appGet("/api/pum/gall_info", query: query)
        return response.firstObject
    }

    /// 이미지/동영상 업로드 제한 여부 확인 (`GET /api/chk_upload_restriction`)
    func uploadRestriction(gallery: String, kind: DCUploadRestrictionKind) async throws -> [String: Any] {
        let response = try await appGet("/api/chk_upload_restriction", query: [
            ("id", gallery),
            ("mode", kind.rawValue)
        ])
        return response.firstObject
    }

    /// 즐겨찾기 갤러리 추가 (`POST /api/mygall_modify.php`, `mode=favori_gall`)
    func addFavoriteGallery(gallery: String, name: String) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/mygall_modify.php", fields: [
            ("user_id", login.userId ?? ""),
            ("gall_id", gallery),
            ("gall_nm", name),
            ("mode", "favori_gall")
        ])
        return response.firstObject
    }

    /// 미니 갤러리 가입 시작 (`POST /api/memberjoin`)
    func joinMiniGallery(gallery: String) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/memberjoin", fields: [
            ("user_id", login.userId ?? ""),
            ("id", gallery)
        ])
        return response.firstObject
    }

    /// 미니 갤러리 가입 신청 확인 (`POST /api/memberjoin_ok`)
    func confirmMiniJoin(gallery: String, answer: String? = nil) async throws -> [String: Any] {
        let login = try requireLogin()
        var fields: [(String, String)] = [
            ("user_id", login.userId ?? ""),
            ("id", gallery)
        ]
        if let answer { fields.append(("question_memo", answer)) }
        let response = try await appPost("/api/memberjoin_ok", fields: fields)
        return response.firstObject
    }

    /// 미니 갤러리 가입 신청 취소 (`POST /api/memberjoincancel`)
    func cancelMiniJoin(gallery: String) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/memberjoincancel", fields: [
            ("user_id", login.userId ?? ""),
            ("id", gallery)
        ])
        return response.firstObject
    }

    /// 미니 갤러리 탈퇴 (`POST /api/memberout_ok`)
    func quitMiniGallery(gallery: String) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/memberout_ok", fields: [
            ("user_id", login.userId ?? ""),
            ("id", gallery)
        ])
        return response.firstObject
    }

    // MARK: - Article

    /// 비밀번호/말머리 옵션 포함 게시글 본문 조회 (`GET /api/gall_view_new.php`)
    func readArticleFull(gallery: String, no: Int, password: String? = nil, headId: Int? = nil) async throws -> [String: Any] {
        var params: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("client_id", try await clientToken())
        ]
        if let uid = loginUserId { params.append(("confirm_id", uid)) }
        if let password, !password.isEmpty { params.append(("permission_pw", password)) }
        if let headId { params.append(("headid", String(headId))) }
        let response = try await appGet("/api/gall_view_new.php", query: params)
        return response.firstObject
    }

    /// 본문 이미지 원본 주소 목록 조회 (`GET /api/view_img.php`)
    func articleImages(gallery: String, no: Int) async throws -> [[String: Any]] {
        var params: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let uid = loginUserId { params.append(("confirm_id", uid)) }
        let response = try await appGet("/api/view_img.php", query: params)
        return DCJson.list(response.json)
    }

    /// 수정 화면용 기존 제목/본문/첨부 조회 (`POST /api/gall_modify.php`)
    func articleModifyInfo(gallery: String, no: Int) async throws -> [String: Any] {
        let activeSession = try requireSession()
        var fields: [(String, String)] = [("id", gallery), ("no", String(no))]
        if activeSession.kind == .anonymous {
            fields.append(("password", activeSession.password))
        } else {
            fields.append(("user_id", activeSession.userId ?? ""))
        }
        let response = try await appPost("/api/gall_modify.php", fields: fields)
        return response.firstObject
    }

    /// 게시글 삭제 (`POST /api/gall_del.php`, `mode=board_del2`)
    func articleDelete(gallery: String, no: Int, checkLimit: Bool = false) async throws -> [String: Any] {
        let activeSession = try requireSession()
        var fields: [(String, String)] = []
        if activeSession.kind == .anonymous {
            fields.append(("write_pw", activeSession.password))
        } else {
            fields.append(("user_id", activeSession.userId ?? ""))
        }
        fields.append(("client_token", try await clientToken()))
        fields.append(("id", gallery))
        fields.append(("no", String(no)))
        fields.append(("mode", "board_del2"))
        if checkLimit {
            fields.append(("del_limit_chk", "1"))
        }
        let response = try await appPost("/api/gall_del.php", fields: fields)
        return response.firstObject
    }

    /// 게시글 추천 (`POST /api/_recommend_up.php`)
    func upvoteArticle(gallery: String, no: Int, captcha: (key: String, code: String)? = nil) async throws -> [String: Any] {
        try await voteArticle(path: "_recommend_up.php", gallery: gallery, no: no, captcha: captcha)
    }

    /// 게시글 비추천 (`POST /api/_recommend_down.php`)
    func downvoteArticle(gallery: String, no: Int, captcha: (key: String, code: String)? = nil) async throws -> [String: Any] {
        try await voteArticle(path: "_recommend_down.php", gallery: gallery, no: no, captcha: captcha)
    }

    /// 실베 추천(힛추) 전송 — 앱 5.3.40에서 제거됨 (`POST /api/hit_recommend`)
    @available(*, deprecated, message: "앱 5.3.40이 이 엔드포인트를 제거했습니다.")
    func hitRecommendArticle(gallery: String, no: Int) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let uid = loginUserId { fields.append(("confirm_id", uid)) }
        let response = try await appPost("/api/hit_recommend", fields: fields)
        return response.firstObject
    }

    /// 베스트 콘텐츠 추천 전송 (`POST /bestcontent/recommend`)
    func bestRecommendArticle(gallery: String, no: Int) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let uid = loginUserId { fields.append(("confirm_id", uid)) }
        let response = try await appPost("/bestcontent/recommend", fields: fields)
        return response.firstObject
    }

    /// 게시글 신고 웹페이지 주소 생성 (`m.dcinside.com/api/report.php`)
    func articleReportURL(gallery: String, no: Int) async throws -> URL {
        let baseURL = try await appURL(DCConst.mobileBase + "/api/report.php")
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw DCError.message("잘못된 신고 URL: \(baseURL.absoluteString)")
        }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "id", value: gallery))
        items.append(URLQueryItem(name: "no", value: String(no)))
        comps.queryItems = items
        guard let url = comps.url else {
            throw DCError.message("신고 URL을 구성하지 못했습니다.")
        }
        return url
    }

    /// 투표 마감일 수정 (`POST /api/votemodify`)
    func modifyArticlePoll(gallery: String, no: Int, voteConfirm: String, endDate: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let uid = loginUserId { fields.append(("user_id", uid)) }
        fields.append(("id", gallery))
        fields.append(("no", String(no)))
        fields.append(("vote_confirm", voteConfirm))
        if let endDate, !endDate.isEmpty {
            fields.append(("end_date_set", "1"))
            fields.append(("end_date", endDate))
        } else {
            fields.append(("end_date_set", "0"))
        }
        let response = try await appPost("/api/votemodify", fields: fields)
        return response.firstObject
    }

    /// 글의 펌 이력 조회 (`GET /api/pum/history`)
    func articlePumHistory(gallery: String, no: Int) async throws -> [String: Any] {
        let response = try await appGet("/api/pum/history", query: [
            ("id", gallery),
            ("no", String(no))
        ])
        return response.firstObject
    }

    // MARK: - ArticleApi (갤러리 비종속)

    /// 링크 미리보기(OG 태그) 조회 (`POST /api/oglink`)
    func linkPreview(url: String) async throws -> [String: Any] {
        let response = try await appPost("/api/oglink", fields: [("url", url)])
        return response.firstObject
    }

    /// 내 글 이전(갤러리 이동) 정보 조회 (`POST /api/my_transfer`)
    func articleTransferInfo(no: Int) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/my_transfer", fields: [
            ("confirm_id", login.userId ?? ""),
            ("no", String(no))
        ])
        return response.firstObject
    }

    /// 내 글 이전 취소 (`POST /api/cancel_transfer`)
    func cancelArticleTransfer(no: Int) async throws -> [String: Any] {
        let login = try requireLogin()
        let response = try await appPost("/api/cancel_transfer", fields: [
            ("confirm_id", login.userId ?? ""),
            ("no", String(no))
        ])
        return response.firstObject
    }

    /// 투표 종료 (`POST m.dcinside.com/poll/finish`, `appId=false`)
    func finishPoll(conKey: String, poll: String, password: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [
            ("con_key", conKey),
            ("poll", poll)
        ]
        if let password, !password.isEmpty {
            fields.append(("pw", password))
        }
        let response = try await http.request(
            "POST",
            DCConst.mobileBase + "/poll/finish",
            fields: fields,
            appId: false
        )
        return response.firstObject
    }

    // MARK: - Private

    private func voteArticle(
        path: String,
        gallery: String,
        no: Int,
        captcha: (key: String, code: String)?
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = [("id", gallery)]
        if let uid = loginUserId { fields.append(("confirm_id", uid)) }
        fields.append(("no", String(no)))
        if let captcha {
            fields.append(("rand_code", captcha.key))
            fields.append(("captcha_code", captcha.code))
        }
        let response = try await appPost("/api/\(path)", fields: fields)
        return response.firstObject
    }
}
