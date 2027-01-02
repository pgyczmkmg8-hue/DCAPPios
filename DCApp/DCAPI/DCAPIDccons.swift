import Foundation

/// 디시콘 하나를 가리키는 값입니다.
struct DCDcconRef {
    let packageIdx: Int
    let detailIdx: Int
    let title: String?

    init(packageIdx: Int, detailIdx: Int, title: String? = nil) {
        self.packageIdx = packageIdx
        self.detailIdx = detailIdx
        self.title = title
    }

    /// `dcconRecent()` 등의 응답 항목으로 만듭니다. 번호가 없으면 nil입니다.
    init?(item: [String: Any]) {
        let package = DCJson.int(item["package_idx"])
        let detail = DCJson.int(item["detail_idx"])
        guard package != 0, detail != 0 else { return nil }
        let name = DCJson.str(item["title"])
        self.init(packageIdx: package, detailIdx: detail, title: name.isEmpty ? nil : name)
    }
}

/// dcinside.js `DCConApi`입니다. 보유 목록/폴더/구매는 로그인이 필요합니다.
extension DCClient {
    // MARK: - 목록·상세

    /// 보유 디시콘 탭과 목록입니다. (`POST /api/dccon.php`, `type=list`)
    func dcconList() async throws -> [String: Any] {
        try await dcconPost([("type", "list")]).firstObject
    }

    /// 최근 사용한 디시콘입니다. (`POST /api/dccon.php`, `type=recent`)
    func dcconRecent() async throws -> [[String: Any]] {
        DCJson.list(try await dcconPost([("type", "recent")]).json)
    }

    /// 패키지 상세(디시콘 목록 포함)입니다. (`POST /api/dccon.php`, `type=package_detail`)
    func dcconDetail(packageIdx: Int) async throws -> [String: Any] {
        try await dcconPost([("package_idx", String(packageIdx)), ("type", "package_detail")]).firstObject
    }

    /// 큰 디시콘 사용 가능 여부입니다. (`POST /api/dccon.php`, `type=chk_bigdccon`)
    func dcconBigDccon() async throws -> [String: Any] {
        try await dcconPost([("type", "chk_bigdccon")]).firstObject
    }

    /// 보유 디시콘을 검색합니다. (`POST /api/dccon/search`)
    func dcconSearch(keyword: String) async throws -> [String: Any] {
        try await dcconRest("search", fields: [("keyword", keyword)])
    }

    /// 별칭 아이콘으로 쓸 수 있는 내 디시콘 목록입니다. (`POST /api/dccon/alias-icon`)
    func dcconAliasIcons(detailIdx: Int) async throws -> [String: Any] {
        try await dcconRest("alias-icon", fields: [("detail_idx", String(detailIdx))])
    }

    /// 탭별 보유 디시콘입니다. (`POST /api/dccon/tab`)
    func dcconTab(packageIdx: Int? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let packageIdx { fields.append(("package_idx", String(packageIdx))) }
        return try await dcconRest("tab", fields: fields)
    }

    /// 탭 안의 디시콘 목록입니다. (`POST /api/dccon/tab-item`)
    func dcconTabItems(packageIdx: Int) async throws -> [String: Any] {
        try await dcconRest("tab-item", fields: [("package_idx", String(packageIdx))])
    }

    // MARK: - 구매·삽입·설정

    /// 패키지를 구매합니다. (`POST /api/dccon.php`, `type=buy_dccon`)
    func dcconBuy(packageIdx: Int) async throws -> [String: Any] {
        try await dcconPost([("package_idx", String(packageIdx)), ("type", "buy_dccon")]).firstObject
    }

    /// 본문/댓글에 넣을 디시콘 태그(`img_tag`)를 받습니다. (`POST /api/dccon.php`, `type=insert`)
    func dcconInsert(_ dccon: DCDcconRef) async throws -> [String: Any] {
        try await dcconPost([
            ("package_idx", String(dccon.packageIdx)),
            ("detail_idx", String(dccon.detailIdx)),
            ("type", "insert")
        ]).firstObject
    }

    /// 탭 정렬/숨김 설정입니다. (`POST /api/dccon.php`, `type=setting`)
    func dcconSettings() async throws -> [String: Any] {
        try await dcconPost([("type", "setting")]).firstObject
    }

    /// 탭 설정을 저장합니다. `data`는 앱이 보내는 `setting_data` 값 목록입니다. (`POST /api/dccon.php`, `type=setting_save`)
    func dcconSaveSettings(_ data: [String]) async throws -> [String: Any] {
        var fields: [(String, String)] = [("type", "setting_save")]
        for (index, value) in data.enumerated() { fields.append(("setting_data[\(index)]", value)) }
        return try await dcconPost(fields).firstObject
    }

    /// 보유 패키지를 지웁니다. (`POST /api/dccon/del`)
    func dcconDeletePackages(_ packageIdx: [Int]) async throws -> [String: Any] {
        try await dcconRest("del", fields: [("package_idx_list", try dcconJSON(packageIdx))])
    }

    // MARK: - 폴더

    /// 디시콘 폴더 목록입니다. (`GET /api/dccon/folder`)
    func dcconFolders() async throws -> [String: Any] {
        let userId = try requireLogin().userId ?? ""
        return try await appGet("/api/dccon/folder", query: [("user_id", userId)]).firstObject
    }

    /// 폴더를 만듭니다. (`POST /api/dccon/folder/add`)
    func dcconAddFolder(name: String) async throws -> [String: Any] {
        try await dcconRest("folder/add", fields: [("folder_name", name)])
    }

    /// 폴더를 지웁니다. (`POST /api/dccon/folder/del`)
    func dcconDeleteFolder(name: String) async throws -> [String: Any] {
        try await dcconRest("folder/del", fields: [("folder_name", name)])
    }

    /// 폴더 이름/아이콘을 바꿉니다. `icons`는 앱이 보내는 아이콘 값입니다. (`POST /api/dccon/folder/update`)
    func dcconUpdateFolder(oldName: String, newName: String, icons: String? = nil) async throws -> [String: Any] {
        var fields: [(String, String)] = [("old_folder_name", oldName), ("new_folder_name", newName)]
        if let icons { fields.append(("icons", icons)) }
        return try await dcconRest("folder/update", fields: fields)
    }

    /// 폴더 순서를 저장합니다. `folders`는 JSON으로 바꿀 수 있는 값이어야 합니다. (`POST /api/dccon/folder/update-list`)
    func dcconUpdateFolderList(_ folders: [Any]) async throws -> [String: Any] {
        try await dcconRest("folder/update-list", fields: [("folder_list", try dcconJSON(folders))])
    }

    /// 디시콘을 폴더에 넣습니다. `folderNames`는 앱이 보내는 폴더 이름 값입니다. (`POST /api/dccon/folder-item/add`)
    func dcconAddToFolder(_ dccon: DCDcconRef, folderNames: String) async throws -> [String: Any] {
        try await dcconRest("folder-item/add", fields: dcconItemFields(dccon) + [("folder_names", folderNames)])
    }

    /// 디시콘을 폴더에서 뺍니다. (`POST /api/dccon/folder-item/del`)
    func dcconRemoveFromFolder(_ dccon: DCDcconRef, folderName: String) async throws -> [String: Any] {
        try await dcconRest("folder-item/del", fields: dcconItemFields(dccon) + [("folder_name", folderName)])
    }

    // MARK: - 내부 헬퍼

    /// 폴더 항목 요청에 쓰는 디시콘 필드입니다.
    private func dcconItemFields(_ dccon: DCDcconRef) -> [(String, String)] {
        var fields: [(String, String)] = [
            ("package_idx", String(dccon.packageIdx)),
            ("detail_idx", String(dccon.detailIdx))
        ]
        if let title = dccon.title { fields.append(("title", title)) }
        return fields
    }

    /// `dccon.php` 공통 요청입니다. 로그인했을 때만 `user_id`를 붙입니다. (`POST /api/dccon.php`)
    private func dcconPost(_ fields: [(String, String)]) async throws -> DCHttpResponse {
        var all: [(String, String)] = []
        if let userId = loginUserId { all.append(("user_id", userId)) }
        all.append(contentsOf: fields)
        return try await appPost("/api/dccon.php", fields: all)
    }

    /// 로그인이 필요한 디시콘 요청입니다. (`POST /api/dccon/{path}`)
    private func dcconRest(_ path: String, fields: [(String, String)]) async throws -> [String: Any] {
        var all: [(String, String)] = [("user_id", try requireLogin().userId ?? "")]
        all.append(contentsOf: fields)
        return try await appPost("/api/dccon/" + path, fields: all).firstObject
    }

    /// `JSON.stringify`처럼 배열을 JSON 문자열로 바꿉니다.
    private func dcconJSON(_ value: [Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(value) else { throw DCError.message("JSON으로 바꿀 수 없는 값입니다.") }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
