import Foundation

private let dcGallogWebViewUA = "Mozilla/5.0 (Linux; Android 16; SM-S928N Build/BP4A.251205.006; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/144.0.7500.8 Mobile Safari/537.36 dcinside.app"

/// 갤로그 분류입니다.
enum DCGallogCategory: String {
    case all
    case board
    case minor
    case mini
    case person

    var postMenu: String {
        switch self {
        case .all: return "G_all"
        case .board: return "G"
        case .minor: return "E"
        case .mini: return "N"
        case .person: return "P"
        }
    }

    var commentMenu: String {
        switch self {
        case .all: return "R_all"
        case .board: return "R"
        case .minor: return "D"
        case .mini: return "I"
        case .person: return "L"
        }
    }
}

/// 갤로그 글/댓글/스크랩 항목입니다.
struct DCGallogItem {
    let gallCode: String
    let no: Int
    let gallType: String
    let text: String
    let galleryName: String
    let date: String
    let commentCount: Int?
    let badge: String?
    let originalTitle: String?
}

/// 갤로그 목록 결과입니다.
struct DCGallogList {
    let items: [DCGallogItem]
    let counts: [DCGallogCategory: Int]
    let isPublic: Bool
    let page: Int
    let nextPage: Int?
}

/// 갤로그 방명록 항목입니다.
struct DCGuestbookEntry {
    let nickname: String
    let userId: String?
    let text: String
    let date: String
    let secret: Bool
}

/// 갤로그 홈 요약 정보입니다.
struct DCGallogHome {
    let userId: String
    let nickname: String
    let todayVisitors: Int?
    let totalVisitors: Int?
    let profileImage: String
    let postCount: Int?
    let commentCount: Int?
}

extension DCClient {
    /// 앱이 여는 갤로그 웹뷰 URL 생성 (`m.dcinside.com/gallog/{userId}`)
    func gallogURL(userId: String) async throws -> URL {
        let encoded = dcGallogEncodePathSegment(userId)
        return try await appURL(DCConst.mobileBase + "/gallog/" + encoded)
    }

    /// 갤로그 홈(닉네임, 방문자, 글/댓글 수) 조회 (`GET m.dcinside.com/gallog/{userId}`)
    func gallogHome(userId: String) async throws -> DCGallogHome {
        let html = try await fetchGallogPage(userId: userId, query: [])
        let visit = dcRegexFirst(#"today-visit[\s\S]*?class="ct">([\d,]+)</span>\s*/\s*([\d,]+)"#, in: html)
        let nicknameRaw = dcRegexFirst(#"<span class="tit">([\s\S]*?)의 갤로그</span>"#, in: html)?[1]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let postCountRaw = dcRegexFirst(#"menu=G_all">게시물<span class="ct2">\(([\d,]+)\)"#, in: html)?[1]
        let commentCountRaw = dcRegexFirst(#"menu=R_all">댓글<span class="ct2">\(([\d,]+)\)"#, in: html)?[1]
        let encoded = dcGallogEncodePathSegment(userId)
        return DCGallogHome(
            userId: userId,
            nickname: dcDecodeHTML(nicknameRaw),
            todayVisitors: dcGallogNumber(visit?[1]),
            totalVisitors: dcGallogNumber(visit?[2]),
            profileImage: "https://dcimg2.dcinside.co.kr/gallog_upimg.php?mode=profile&gid=\(encoded)",
            postCount: dcGallogNumber(postCountRaw),
            commentCount: dcGallogNumber(commentCountRaw)
        )
    }

    /// 갤로그 작성 글 목록 조회 (`GET m.dcinside.com/gallog/{userId}?menu=G*`)
    func gallogPosts(userId: String, category: DCGallogCategory = .all, page: Int = 1) async throws -> DCGallogList {
        try await fetchGallogList(userId: userId, menu: category.postMenu, page: page)
    }

    /// 갤로그 작성 댓글 목록 조회 (`GET m.dcinside.com/gallog/{userId}?menu=R*`)
    func gallogComments(userId: String, category: DCGallogCategory = .all, page: Int = 1) async throws -> DCGallogList {
        try await fetchGallogList(userId: userId, menu: category.commentMenu, page: page)
    }

    /// 갤로그 스크랩 목록 조회 (`GET m.dcinside.com/gallog/{userId}?menu=B`)
    func gallogScraps(userId: String, page: Int = 1) async throws -> DCGallogList {
        try await fetchGallogList(userId: userId, menu: "B", page: page)
    }

    /// 갤로그 방명록 목록 조회 (`GET m.dcinside.com/gallog/{userId}?menu=U`)
    func gallogGuestbook(userId: String, page: Int = 1) async throws -> [DCGuestbookEntry] {
        let html = try await fetchGallogPage(userId: userId, query: [("menu", "U"), ("page", String(page))])
        let matches = dcRegexAll(#"<li class="comment"([^>]*)>([\s\S]*?)</li>"#, in: html)
        return matches.map { groups in
            let attrs = groups[1] ?? ""
            let body = groups[2] ?? ""
            let nickWithId = dcRegexFirst(#"<a href="[^"]*\/gallog\/([^"\s]+)\s*"[^>]*class="nick">([\s\S]*?)</a>"#, in: body)
            let userIdMatch: String?
            let nicknameRaw: String
            if let nickWithId {
                userIdMatch = nickWithId[1]
                nicknameRaw = nickWithId[2] ?? ""
            } else {
                let nickOnly = dcRegexFirst(#"class="nick"[^>]*>([\s\S]*?)</(?:a|span)>"#, in: body)
                userIdMatch = nil
                nicknameRaw = nickOnly?[1] ?? ""
            }
            let textRaw = dcRegexFirst(#"<p class="txt">([\s\S]*?)</p>"#, in: body)?[1] ?? ""
            let dateRaw = dcRegexFirst(#"<span class="date">([\s\S]*?)</span>"#, in: body)?[1] ?? ""
            return DCGuestbookEntry(
                nickname: dcCleanGallogHTML(nicknameRaw),
                userId: userIdMatch,
                text: dcCleanGallogHTML(textRaw),
                date: dcCleanGallogHTML(dateRaw),
                secret: attrs.contains(#"secret="1""#)
            )
        }
    }

    /// 갤로그 항목의 내부 코드를 앱 API 갤러리 ID(`mi$`/`pr$` 포함)로 변환 (`POST m.dcinside.com/gallog/list-direct`)
    func resolveGallogGallery(gallCode: String, gallType: String) async throws -> String {
        let response = try await http.request(
            "POST",
            DCConst.mobileBase + "/gallog/list-direct",
            fields: [("gall_code", gallCode), ("gall_type", gallType)],
            headers: [("User-Agent", dcGallogWebViewUA)],
            appId: false,
            raw: true
        )
        let gallId = DCJson.str(response.firstObject["gall_id"])
        guard !gallId.isEmpty else {
            throw DCError.message("갤러리를 찾을 수 없습니다: \(gallCode)")
        }
        if "NISX".contains(gallType) { return "mi$\(gallId)" }
        if "PLQ".contains(gallType) { return "pr$\(gallId)" }
        return gallId
    }

    /// 갤로그 항목으로부터 앱 API 갤러리 ID 변환 (`POST m.dcinside.com/gallog/list-direct`)
    func resolveGallogGallery(_ item: DCGallogItem) async throws -> String {
        try await resolveGallogGallery(gallCode: item.gallCode, gallType: item.gallType)
    }

    // MARK: - Private

    private func fetchGallogList(userId: String, menu: String, page: Int) async throws -> DCGallogList {
        let html = try await fetchGallogPage(userId: userId, query: [("menu", menu), ("page", String(page))])
        var counts: [DCGallogCategory: Int] = [:]
        let keys: [DCGallogCategory] = [.all, .board, .minor, .mini, .person]
        let countMatches = dcRegexAll(#"<span class="tab-txt">[^<]*</span><span class="ct"(?: id="total_cnt(\d)")?>([\d,]+)"#, in: html)
        for groups in countMatches {
            let index: Int
            if let numStr = groups[1], let num = Int(numStr) {
                index = num - 1
            } else {
                index = 4
            }
            if index >= 0 && index < keys.count, let value = dcGallogNumber(groups[2]) {
                counts[keys[index]] = value
            }
        }

        let itemMatches = dcRegexAll(#"<li class="[^"]*" gall_code="(\d+)" gall_no="(\d+)" gall_type="(\w+)"[^>]*>([\s\S]*?)<!-- //\.gallog-lnktb -->"#, in: html)
        let items: [DCGallogItem] = itemMatches.compactMap { groups in
            guard let gallCode = groups[1],
                  let noStr = groups[2],
                  let no = Int(noStr),
                  let gallType = groups[3],
                  let body = groups[4] else {
                return nil
            }
            return dcParseGallogItem(gallCode: gallCode, no: no, gallType: gallType, body: body)
        }

        let escapedMenu = NSRegularExpression.escapedPattern(for: menu)
        let nextPage: Int?
        if let nextMatch = dcRegexFirst("menu=\(escapedMenu)&amp;page=(\\d+)\" class=\"next\"", in: html)?[1],
           let parsed = Int(nextMatch) {
            nextPage = parsed
        } else if html.contains("menu=\(menu)&amp;page=\(page + 1)\"") {
            nextPage = page + 1
        } else {
            nextPage = nil
        }

        let isPublic = !html.contains(#"class="btn-mline ntc-line-ingray">비공개"#)
        return DCGallogList(items: items, counts: counts, isPublic: isPublic, page: page, nextPage: nextPage)
    }

    private func fetchGallogPage(userId: String, query: [(String, String)]) async throws -> String {
        var params = query
        if let uid = loginUserId {
            params.append(("confirm_id", uid))
        }
        let encoded = dcGallogEncodePathSegment(userId)
        let response = try await http.request(
            "GET",
            DCConst.mobileBase + "/gallog/" + encoded,
            query: params,
            headers: [("User-Agent", dcGallogWebViewUA)],
            appId: loginUserId != nil,
            raw: true
        )
        return response.text
    }
}

private func dcParseGallogItem(gallCode: String, no: Int, gallType: String, body: String) -> DCGallogItem {
    let textRaw = dcRegexFirst(#"<span class="txt">([\s\S]*?)</span>"#, in: body)?[1]
        ?? dcRegexFirst(#"<span class="fxo-txt">([\s\S]*?)</span>"#, in: body)?[1]
        ?? ""
    let ginfoBlock = dcRegexFirst(#"<ul class="ginfo">([\s\S]*?)</ul>"#, in: body)?[1] ?? ""
    let info = dcRegexAll(#"<li>([\s\S]*?)</li>"#, in: ginfoBlock).map { dcCleanGallogHTML($0[1] ?? "") }
    let fullDate = dcRegexFirst(#"<span class="date">([^<]*)</span>"#, in: body)?[1]
    let commentCount = dcRegexFirst(#"<span class="num">\[(\d+)\]</span>"#, in: body)?[1].flatMap(Int.init)
    let badgeRaw = dcRegexFirst(#"<span class="badge">([\s\S]*?)</span>"#, in: body)?[1]
    let originalRaw = dcRegexFirst(#"<span class="original-tit">([\s\S]*?)</span>"#, in: body)?[1]

    return DCGallogItem(
        gallCode: gallCode,
        no: no,
        gallType: gallType,
        text: dcCleanGallogHTML(textRaw),
        galleryName: info.first ?? "",
        date: dcCleanGallogHTML(fullDate ?? (info.count > 1 ? info[1] : "")),
        commentCount: commentCount,
        badge: badgeRaw.map(dcCleanGallogHTML),
        originalTitle: originalRaw.map(dcCleanGallogHTML)
    )
}

private func dcCleanGallogHTML(_ html: String) -> String {
    var s = html.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
    s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    s = dcDecodeHTML(s)
    s = s.replacingOccurrences(of: #"[ \t\r]*\n[ \t\r]*"#, with: "\n", options: .regularExpression)
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func dcDecodeHTML(_ value: String) -> String {
    let named: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": " "
    ]
    guard let regex = try? NSRegularExpression(pattern: #"&(#x[\da-fA-F]+|#\d+|\w+);"#) else {
        return value
    }
    let ns = value as NSString
    let matches = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return value }
    var result = value
    for match in matches.reversed() {
        let fullRange = match.range
        let bodyRange = match.range(at: 1)
        let body = ns.substring(with: bodyRange)
        let replacement: String?
        if body.hasPrefix("#") {
            let code: UInt32?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                code = UInt32(body.dropFirst(2), radix: 16)
            } else {
                code = UInt32(body.dropFirst(1), radix: 10)
            }
            if let code, let scalar = Unicode.Scalar(code) {
                replacement = String(scalar)
            } else {
                replacement = nil
            }
        } else {
            replacement = named[body.lowercased()]
        }
        if let replacement, let swiftRange = Range(fullRange, in: result) {
            result.replaceSubrange(swiftRange, with: replacement)
        }
    }
    return result
}

private func dcGallogNumber(_ value: String?) -> Int? {
    guard let value, !value.isEmpty else { return nil }
    return Int(value.replacingOccurrences(of: ",", with: ""))
}

private func dcGallogEncodePathSegment(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

private func dcRegexFirst(_ pattern: String, in text: String) -> [Int: String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    var groups: [Int: String] = [:]
    for i in 0..<match.numberOfRanges {
        let range = match.range(at: i)
        if range.location != NSNotFound {
            groups[i] = ns.substring(with: range)
        }
    }
    return groups
}

private func dcRegexAll(_ pattern: String, in text: String) -> [[Int: String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let ns = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
    return matches.map { match in
        var groups: [Int: String] = [:]
        for i in 0..<match.numberOfRanges {
            let range = match.range(at: i)
            if range.location != NSNotFound {
                groups[i] = ns.substring(with: range)
            }
        }
        return groups
    }
}
