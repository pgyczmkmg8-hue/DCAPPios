import Foundation

/// 댓글 본문 (문자열 또는 디시콘 목록) — dcinside.js `CommentContent`와 같습니다.
enum DCCommentContent {
    case text(String)
    case dccons([DCCommentDccon])
}

struct DCCommentDccon {
    var tag: String
    var detailIdx: Int
}

/// 댓글 목록 옵션 — dcinside.js `CommentListOptions`.
struct DCCommentListOptions {
    var page: Int = 1
    /// "new" | "reply" (nil이면 앱 기본 style=new)
    var sort: String? = nil
    /// 비밀글/권한글 비밀번호
    var password: String? = nil
    /// 특정 댓글 위치의 페이지
    var commentNo: Int? = nil
}

/// 답글/멘션 대상 댓글 — dcinside.js `ParentComment`.
struct DCCommentParent {
    var commentNo: Int
    var userId: String? = nil
}

/// 댓글의 베스트 관련 정보 — dcinside.js `article` 옵션.
struct DCCommentArticleContext {
    var bestChk: String? = nil
    var bestComid: String? = nil
    var bestComno: Int? = nil
}

/// 댓글 쓰기 옵션 — dcinside.js `CommentWriteOptions`.
struct DCCommentWriteOptions {
    var parent: DCCommentParent? = nil
    var mention: Bool = false
    var commentNo: Int? = nil
    var article: DCCommentArticleContext? = nil
    var captcha: (key: String, code: String)? = nil
    var adultCode: String? = nil
    var useGalleryNickname: Bool = false
    var bigDccon: Bool = false
    var textcon: (background: String, color: String)? = nil
}

/// 보이스 댓글 옵션 — dcinside.js `writeVoice` 옵션.
struct DCVoiceCommentOptions {
    var parent: DCCommentParent? = nil
    var mention: Bool = false
    var commentNo: Int? = nil
    var article: DCCommentArticleContext? = nil
    var captcha: (key: String, code: String)? = nil
    var adultCode: String? = nil
    var useGalleryNickname: Bool = false
    var text: String? = nil
    var downloadable: Bool = false
}

extension DCClient {
    /// 댓글 목록 전체 옵션 — GET app.dcinside.com/api/comment_new.php (dcinside.js `comments.list`)
    func commentList(gallery: String, no: Int, options: DCCommentListOptions = DCCommentListOptions()) async throws -> [String: Any] {
        var query: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("re_page", String(options.page))
        ]
        if let sort = options.sort {
            query.append(("csort", sort))
        } else {
            query.append(("style", "new"))
        }
        if let uid = loginUserId { query.append(("user_id", uid)) }
        if let password = options.password, !password.isEmpty { query.append(("permission_pw", password)) }
        if let commentNo = options.commentNo { query.append(("comment_no", String(commentNo))) }
        let response = try await http.request("GET", DCConst.appBase + "/api/comment_new.php", query: query)
        return response.firstObject
    }

    /// 마지막 페이지까지 댓글 목록을 모두 받아 옵니다 — dcinside.js `comments.pages`
    func allComments(gallery: String, no: Int, options: DCCommentListOptions = DCCommentListOptions()) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        var page = max(1, options.page)
        for _ in 0..<200 {
            var opts = options
            opts.page = page
            let response = try await commentList(gallery: gallery, no: no, options: opts)
            let items = DCJson.list(response["comment_list"])
            if items.isEmpty { break }
            result.append(contentsOf: items)
            let total = DCJson.int(response["total_page"])
            if total > 0 && page >= total { break }
            page += 1
        }
        return result
    }

    /// 이미지에 달린 댓글 목록 — GET app.dcinside.com/api/img_comment_list
    func imageComments(gallery: String, no: Int, fileNo: String, options: DCCommentListOptions = DCCommentListOptions()) async throws -> [String: Any] {
        var query: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("re_page", String(options.page)),
            ("fileno", fileNo)
        ]
        if let uid = loginUserId { query.append(("user_id", uid)) }
        if let password = options.password, !password.isEmpty { query.append(("permission_pw", password)) }
        if let commentNo = options.commentNo { query.append(("comment_no", String(commentNo))) }
        if let sort = options.sort { query.append(("csort", sort)) }
        let response = try await http.request("GET", DCConst.appBase + "/api/img_comment_list", query: query)
        return response.firstObject
    }

    /// 글 안에서 댓글을 검색합니다 — GET app.dcinside.com/api/search_comment
    func searchComments(gallery: String, no: Int, keyword: String? = nil, mine: Bool = false) async throws -> [String: Any] {
        var query: [(String, String)] = [("id", gallery), ("no", String(no))]
        if let keyword, !keyword.isEmpty { query.append(("serval", keyword)) }
        if mine {
            let session = try requireLogin()
            if let uid = session.userId { query.append(("confirm_id", uid)) }
        }
        let response = try await http.request("GET", DCConst.appBase + "/api/search_comment", query: query)
        return response.firstObject
    }

    /// 댓글을 답니다(전체 옵션) — POST app.dcinside.com/api/comment_ok.php (dcinside.js `comments.write`)
    func writeCommentContent(
        gallery: String,
        no: Int,
        content: DCCommentContent,
        options: DCCommentWriteOptions = DCCommentWriteOptions()
    ) async throws -> [String: Any] {
        if case .dccons(let dccons) = content, dccons.isEmpty {
            throw DCError.message("디시콘 배열이 비어 있습니다.")
        }
        let session = try requireSession()
        var fields = commentTargetFields(gallery: gallery, no: no, options: options)
        if session.kind == .anonymous {
            if let adultCode = options.adultCode, !adultCode.isEmpty { fields.append(("adult_code", adultCode)) }
            fields.append(("comment_nick", session.nickname ?? ""))
            fields.append(("comment_pw", session.password))
        } else {
            fields.append(("user_id", session.userId ?? ""))
        }
        fields.append(("client_token", try await clientToken()))
        fields.append(("use_gall_nickname", options.useGalleryNickname ? "1" : "0"))
        if let captcha = options.captcha {
            fields.append(("rand_code", captcha.key))
            fields.append(("captcha_code", captcha.code))
        }
        fields.append(("use_bigdccon", options.bigDccon ? "1" : "0"))
        if let textcon = options.textcon {
            fields.append(("txtcon_bcolor", textcon.background))
            fields.append(("txtcon_fcolor", textcon.color))
        }
        for (key, value) in commentContentFields(content) {
            fields.append((key, value))
        }
        let response = try await http.request("POST", DCConst.appBase + "/api/comment_ok.php", fields: fields)
        return response.firstObject
    }

    /// 답글을 답니다 — dcinside.js `comments.reply`
    func replyComment(
        gallery: String,
        no: Int,
        parent: DCCommentParent,
        content: DCCommentContent,
        options: DCCommentWriteOptions = DCCommentWriteOptions()
    ) async throws -> [String: Any] {
        var opts = options
        opts.parent = parent
        return try await writeCommentContent(gallery: gallery, no: no, content: content, options: opts)
    }

    /// 댓글을 수정합니다 — dcinside.js `comments.modify` (mode=com_modify)
    func modifyComment(
        gallery: String,
        no: Int,
        commentNo: Int,
        content: DCCommentContent,
        options: DCCommentWriteOptions = DCCommentWriteOptions()
    ) async throws -> [String: Any] {
        var opts = options
        opts.commentNo = commentNo
        return try await writeCommentContent(gallery: gallery, no: no, content: content, options: opts)
    }

    /// 댓글 수정 화면 정보 — POST app.dcinside.com/api/comment_modify
    func commentModifyInfo(gallery: String, no: Int, commentNo: Int) async throws -> [String: Any] {
        let session = try requireLogin()
        let response = try await http.request("POST", DCConst.appBase + "/api/comment_modify", fields: [
            ("user_id", session.userId ?? ""),
            ("id", gallery),
            ("no", String(no)),
            ("comment_no", String(commentNo))
        ])
        return response.firstObject
    }

    /// 보이스 댓글(음성 파일 + 텍스트) — POST upload.dcinside.com/_app_upload.php
    func writeVoiceComment(
        gallery: String,
        no: Int,
        file: DCFilePart,
        options: DCVoiceCommentOptions = DCVoiceCommentOptions()
    ) async throws -> [String: Any] {
        let session = try requireSession()
        let targetOptions = DCCommentWriteOptions(
            parent: options.parent,
            mention: options.mention,
            commentNo: options.commentNo,
            article: options.article,
            captcha: options.captcha,
            adultCode: options.adultCode,
            useGalleryNickname: options.useGalleryNickname
        )
        // target()에서 id/no를 뺀 값을 옮깁니다
        let target = commentTargetFields(gallery: gallery, no: no, options: targetOptions)
            .filter { $0.0 != "id" && $0.0 != "no" }
        var fields: [(String, String)] = target
        fields.append(("gall_id", gallery))
        fields.append(("gall_no", String(no)))
        fields.append(("file_name", file.filename))
        if session.kind == .login, let userNo = session.userNo, !userNo.isEmpty {
            fields.append(("user_no", userNo))
        }
        if session.kind == .anonymous {
            if let adultCode = options.adultCode, !adultCode.isEmpty { fields.append(("adult_code", adultCode)) }
            fields.append(("comment_nick", dcFormEncode(session.nickname ?? "")))
            fields.append(("password", session.password))
        } else {
            fields.append(("user_id", session.userId ?? ""))
        }
        fields.append(("client_token", try await clientToken()))
        if let text = options.text, !text.isEmpty { fields.append(("comment_txt", dcFormEncode(text))) }
        if let captcha = options.captcha {
            fields.append(("rand_code", captcha.key))
            fields.append(("captcha_code", captcha.code))
        }
        fields.append(("use_gall_nickname", options.useGalleryNickname ? "1" : "0"))
        fields.append(("down_chk", options.downloadable ? "1" : "0"))
        let upload = DCFilePart(field: "upfile", filename: file.filename, mimeType: file.mimeType, data: file.data)
        let response = try await http.request("POST", DCConst.uploadBase + "/_app_upload.php", fields: fields, files: [upload])
        return response.firstObject
    }

    /// 댓글을 지웁니다 — POST app.dcinside.com/api/comment_del.php
    func deleteComment(gallery: String, no: Int, commentNo: Int, article: DCCommentArticleContext? = nil) async throws -> [String: Any] {
        let session = try requireSession()
        var fields: [(String, String)] = []
        if session.kind == .anonymous {
            fields.append(("comment_pw", session.password))
        } else {
            fields.append(("user_id", session.userId ?? ""))
        }
        fields.append(("client_token", try await clientToken()))
        fields.append(("id", gallery))
        fields.append(("no", String(no)))
        fields.append(("board_id", ""))
        fields.append(("mode", "comment_del"))
        fields.append(("best_chk", article?.bestChk ?? "N"))
        if let comid = article?.bestComid, !comid.isEmpty { fields.append(("best_comid", comid)) }
        fields.append(("best_comno", String(article?.bestComno ?? 0)))
        fields.append(("comment_no", String(commentNo)))
        let response = try await http.request("POST", DCConst.appBase + "/api/comment_del.php", fields: fields)
        return response.firstObject
    }

    // MARK: - private helpers

    private func commentTargetFields(gallery: String, no: Int, options: DCCommentWriteOptions) -> [(String, String)] {
        let mode: String
        if options.commentNo != nil {
            mode = "com_modify"
        } else if options.parent != nil {
            mode = options.mention ? "com_mention" : "com_reple"
        } else {
            mode = "com_write"
        }
        var fields: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("board_id", ""),
            ("best_chk", options.article?.bestChk ?? "N")
        ]
        if let comid = options.article?.bestComid, !comid.isEmpty { fields.append(("best_comid", comid)) }
        fields.append(("best_comno", String(options.article?.bestComno ?? 0)))
        fields.append(("mode", mode))
        if options.commentNo == nil, let parent = options.parent {
            fields.append(("reple_id", parent.userId ?? ""))
        }
        if let targetNo = options.commentNo ?? options.parent?.commentNo {
            fields.append(("comment_no", String(targetNo)))
        }
        return fields
    }

    private func commentContentFields(_ content: DCCommentContent) -> [(String, String)] {
        switch content {
        case .text(let text):
            return [("comment_memo", text)]
        case .dccons(let dccons):
            if dccons.count == 1 {
                return [("comment_memo", dccons[0].tag), ("detail_idx", String(dccons[0].detailIdx))]
            }
            var fields: [(String, String)] = [("comment_memo", dccons.map(\.tag).joined())]
            for (index, dccon) in dccons.enumerated() where index < 2 {
                fields.append(("detail_idx[\(index)]", String(dccon.detailIdx)))
            }
            return fields
        }
    }
}
