import Foundation

/// 스크랩 대상입니다. `type`은 앱 내부 스크랩 종류 값이며 필요할 때만 넘깁니다.
struct DCUserScrapTarget {
    let id: String
    let no: String
    let type: String?
    /// `scrap_list` JSON에서 글 번호를 숫자로 보낼지 여부입니다(TS의 `number | string` 구분).
    private let numericNo: Int?

    init(id: String, no: Int, type: String? = nil) {
        self.id = id
        self.no = String(no)
        self.type = type
        numericNo = no
    }

    init(id: String, no: String, type: String? = nil) {
        self.id = id
        self.no = no
        self.type = type
        numericNo = nil
    }

    /// 단일 스크랩 요청의 폼 필드입니다.
    var fields: [(String, String)] {
        var out: [(String, String)] = [("id", id), ("no", no)]
        if let type { out.append(("type", type)) }
        return out
    }

    /// `scrap_list`에 넣을 JSON 객체입니다.
    var jsonObject: [String: Any] {
        var out: [String: Any] = ["id": id]
        if let numericNo { out["no"] = numericNo } else { out["no"] = no }
        if let type { out["type"] = type }
        return out
    }
}

/// 스크랩 폴더를 옮길 방향입니다.
enum DCUserScrapDirection: String {
    case next
    case prev
}

/// dcinside.js `UserApi`입니다. 모두 로그인 세션이 필요합니다.
extension DCClient {
    // MARK: - 내 갤러리·즐겨찾기

    /// 내 갤러리와 즐겨찾기입니다. (`POST /api/mygall.php`)
    func userMyGalleries() async throws -> [String: Any] {
        try await userPost("/api/mygall.php")
    }

    /// 즐겨찾기 순서를 바꿉니다. 갤러리 ID를 원하는 순서대로 넘깁니다. (`POST /api/mygall_modify.php`, `mode=favori_gall_sort`)
    func userSortFavorites(_ galleries: [String]) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        for (index, gallery) in galleries.enumerated() { fields.append(("gall_array[\(index)]", gallery)) }
        fields.append(("mode", "favori_gall_sort"))
        return try await userPost("/api/mygall_modify.php", fields: fields)
    }

    /// 즐겨찾기를 모두 지웁니다. (`POST /api/mygall_modify.php`, `mode=favori_all_del`)
    func userClearFavorites() async throws -> [String: Any] {
        try await userPost("/api/mygall_modify.php", fields: [("mode", "favori_all_del")])
    }

    /// 내가 관리하는 갤러리입니다. (`POST /api/mymanageGallChk`)
    func userManagedGalleries() async throws -> [String: Any] {
        try await userPost("/api/mymanageGallChk")
    }

    /// 가입/대기/탈퇴한 미니 갤러리입니다. (`POST /api/myminijoinGallChk`)
    func userJoinedMiniGalleries() async throws -> [String: Any] {
        try await userPost("/api/myminijoinGallChk")
    }

    // MARK: - 힛콘

    /// 힛콘(베스트콘) 사용 여부를 조회/변경합니다. 인자를 생략하면 조회만 합니다. (`POST m.dcinside.com/aside/usehitcon`)
    func userHitcon(use: Bool? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("confirm_id", try requireLogin().userId ?? "")]
        if let use { fields.append(("use_bestcon", use ? "1" : "0")) }
        return try await appPost(DCConst.mobileBase + "/aside/usehitcon", fields: fields).firstObject
    }

    // MARK: - 스크랩 폴더

    /// 스크랩 폴더 목록입니다. (`POST /api/scrap-folder`)
    func userScrapFolders() async throws -> [String: Any] {
        try await userScrapPost("scrap-folder")
    }

    /// 스크랩 폴더를 만들거나(`mode: "add"`) 이름을 바꿉니다(`"modify"`). (`POST /api/edit-scrap-folder`)
    func userEditScrapFolder(mode: String, name: String, folderNo: Int? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("mode", mode), ("f_name", name)]
        if let folderNo { fields.append(("f_no", String(folderNo))) }
        return try await userScrapPost("edit-scrap-folder", fields: fields)
    }

    /// 스크랩 폴더를 지웁니다. `moveTo`가 있으면 안의 스크랩을 그 폴더로 옮깁니다. (`POST /api/delete-scrap-folder`)
    func userDeleteScrapFolder(folderNo: Int, moveTo: Int? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("f_no", String(folderNo))]
        if let moveTo { fields.append(("move_no", String(moveTo))) }
        return try await userScrapPost("delete-scrap-folder", fields: fields)
    }

    /// 스크랩 폴더를 `target` 폴더의 앞(`prev`)이나 뒤(`next`)로 옮깁니다. (`POST /api/sort-scrap-folder`)
    func userSortScrapFolder(folderNo: Int, direction: DCUserScrapDirection, target: Int) async throws -> [String: Any] {
        try await userScrapPost("sort-scrap-folder", fields: [
            ("f_no", String(folderNo)),
            (direction.rawValue, String(target))
        ])
    }

    // MARK: - 스크랩

    /// 스크랩을 다른 폴더로 옮기거나 공개 여부를 바꿉니다. (`POST /api/move-scrap`)
    func userMoveScrap(_ scrap: String, folderNo: Int, visible: Bool) async throws -> [String: Any] {
        try await userScrapPost("move-scrap", fields: [
            ("is_view", visible ? "1" : "0"),
            ("f_no", String(folderNo)),
            ("scrap", scrap)
        ])
    }

    /// 글을 스크랩합니다. (`POST /api/share-scrap`)
    func userAddScrap(_ target: DCUserScrapTarget) async throws -> [String: Any] {
        try await userScrapPost("share-scrap", fields: target.fields)
    }

    /// 여러 글을 한 폴더에 스크랩합니다. (`POST /api/share-scrap-multi`)
    func userAddScraps(folderNo: Int, targets: [DCUserScrapTarget]) async throws -> [String: Any] {
        let objects = targets.map { $0.jsonObject }
        let data = try JSONSerialization.data(withJSONObject: objects, options: [.withoutEscapingSlashes])
        return try await userScrapPost("share-scrap-multi", fields: [
            ("f_no", String(folderNo)),
            ("scrap_list", String(decoding: data, as: UTF8.self))
        ])
    }

    /// 스크랩을 지웁니다. (`POST /api/del-scrap`)
    func userDeleteScrap(_ target: DCUserScrapTarget) async throws -> [String: Any] {
        try await userScrapPost("del-scrap", fields: target.fields)
    }

    // MARK: - 내부 헬퍼

    /// `user_id`를 붙이는 공통 요청입니다. (`POST {path}`)
    private func userPost(_ path: String, fields: [(String, String)] = []) async throws -> [String: Any] {
        var all: [(String, String)] = [("user_id", try requireLogin().userId ?? "")]
        all.append(contentsOf: fields)
        return try await appPost(path, fields: all).firstObject
    }

    /// `confirm_id`를 붙이는 스크랩 공통 요청입니다. (`POST /api/{path}`)
    private func userScrapPost(_ path: String, fields: [(String, String)] = []) async throws -> [String: Any] {
        var all: [(String, String)] = [("confirm_id", try requireLogin().userId ?? "")]
        all.append(contentsOf: fields)
        return try await appPost("/api/" + path, fields: all).firstObject
    }
}
