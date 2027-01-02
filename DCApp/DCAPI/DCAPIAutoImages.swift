import Foundation

/// dcinside.js `AutoImageApi`(자동짤)입니다. 로그인이 필요합니다.
/// 갤러리를 생략하면 앱의 "전체 기본 자동짤"(`X`)입니다. 이미지는 먼저 `uploadImages`로 올리고 받은 주소를 넘깁니다.
extension DCClient {
    // MARK: - 조회

    /// 갤러리의 자동짤 목록과 설정입니다. (`GET /api/autozzal/list`)
    func autoImageList(gallery: String = "X") async throws -> [String: Any] {
        try await autoImageGet("list", query: [("id", gallery)])
    }

    /// 자동짤을 설정한 갤러리 목록입니다. (`GET /api/autozzal/my_list`, `mode=gallery`)
    func autoImageGalleries() async throws -> [String: Any] {
        try await autoImageGet("my_list", query: [("mode", "gallery")])
    }

    /// 내가 올린 자동짤 이미지 전체입니다. (`GET /api/autozzal/my_list`, `mode=all`)
    func autoImageMyImages() async throws -> [String: Any] {
        try await autoImageGet("my_list", query: [("mode", "all")])
    }

    // MARK: - 변경

    /// 자동짤 사용/랜덤 여부를 바꿉니다. `random: true`면 랜덤, 아니면 사용 여부입니다. (`POST /api/autozzal/setting`)
    func autoImageSetting(enabled: Bool, random: Bool = false, gallery: String = "X") async throws -> [String: Any] {
        try await autoImagePost("setting", fields: [
            ("mode", random ? "random" : "use"),
            ("use", enabled ? "1" : "0"),
            ("id", gallery)
        ])
    }

    /// 대표 자동짤을 정합니다. (`POST /api/autozzal/main_image`)
    func autoImageSetMain(image: String, gallery: String = "X") async throws -> [String: Any] {
        try await autoImagePost("main_image", fields: [("id", gallery), ("img", image)])
    }

    /// 자동짤을 추가합니다. (`POST /api/autozzal/insert`)
    func autoImageAdd(images: [String], gallery: String = "X") async throws -> [String: Any] {
        try await autoImagePost("insert", fields: [("id", gallery)] + autoImageFields(images))
    }

    /// 갤러리에서 자동짤을 뺍니다. (`POST /api/autozzal/delete`)
    func autoImageRemove(images: [String], gallery: String = "X") async throws -> [String: Any] {
        try await autoImagePost("delete", fields: [("id", gallery)] + autoImageFields(images))
    }

    /// 내 자동짤 이미지를 완전히 지웁니다. (`POST /api/autozzal/my_delete`)
    func autoImageRemoveMine(images: [String]) async throws -> [String: Any] {
        try await autoImagePost("my_delete", fields: autoImageFields(images))
    }

    // MARK: - 내부 헬퍼

    /// 이미지 주소를 `img[0]`, `img[1]`… 필드로 펼칩니다.
    private func autoImageFields(_ images: [String]) -> [(String, String)] {
        var fields: [(String, String)] = []
        for (index, image) in images.enumerated() { fields.append(("img[\(index)]", image)) }
        return fields
    }

    /// 자동짤 공통 인증 필드(`confirm_id`, `client_id`)입니다.
    private func autoImageAuthFields() async throws -> [(String, String)] {
        let userId = try requireLogin().userId ?? ""
        let token = try await clientToken()
        return [("confirm_id", userId), ("client_id", token)]
    }

    /// 자동짤 조회 공통 요청입니다. (`GET /api/autozzal/{path}`)
    private func autoImageGet(_ path: String, query: [(String, String)]) async throws -> [String: Any] {
        let authFields = try await autoImageAuthFields()
        return try await appGet("/api/autozzal/" + path, query: authFields + query).firstObject
    }

    /// 자동짤 변경 공통 요청입니다. (`POST /api/autozzal/{path}`)
    private func autoImagePost(_ path: String, fields: [(String, String)]) async throws -> [String: Any] {
        let authFields = try await autoImageAuthFields()
        return try await appPost("/api/autozzal/" + path, fields: authFields + fields).firstObject
    }
}
