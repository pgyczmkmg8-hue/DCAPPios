import Foundation

/// dcinside.js `UploadApi`·`GalleryUploadApi`입니다. 파일의 `field`는 각 메서드가 맞는 이름으로 바꿔 보냅니다.
extension DCClient {
    // MARK: - 이미지·보이스 주소

    /// 이미지를 미리 올립니다(자동짤 등에서 씀). (`POST upload.dcinside.com/upload_img_auto.php`)
    func uploadImages(_ files: [DCFilePart]) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let userId = loginUserId { fields.append(("confirm_id", userId)) }
        fields.append(("client_id", try await clientToken()))
        var parts: [DCFilePart] = []
        for (index, file) in files.enumerated() { parts.append(uploadPart(file, field: "upload[\(index)]")) }
        return try await appPost(DCConst.uploadBase + "/upload_img_auto.php", fields: fields, files: parts).firstObject
    }

    /// 보이스 파일 주소를 받습니다. `vr`은 본문 속 보이스 키입니다. (`POST m.dcinside.com/voice/download`)
    func uploadVoiceDownload(vr: String) async throws -> [String: Any] {
        try await appPost(DCConst.mobileBase + "/voice/download", fields: [("vr", vr)], appId: false).firstObject
    }

    // MARK: - 동영상

    /// 동영상을 올립니다. 결과로 `uploadMovieInfo`를 등록합니다. (`POST m4up4.dcinside.com/movie_upload_v1.php`)
    func uploadMovie(gallery: String, file: DCFilePart) async throws -> [String: Any] {
        try await appPost(
            "https://" + DCConst.movieHost + "/movie_upload_v1.php",
            fields: [("id", gallery), ("thum_count", "1")],
            files: [uploadPart(file, field: "avatar")],
            appId: false
        ).firstObject
    }

    /// 올린 동영상의 정보를 등록합니다. (`POST /movie/insert-mvinfo`)
    func uploadMovieInfo(
        gallery: String,
        thumbnail: String,
        width: Int,
        height: Int,
        allowDownload: Bool = false,
        description: String? = nil,
        tags: String? = nil
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let userId = loginUserId { fields.append(("confirm_id", userId)) }
        fields.append(("id", gallery))
        fields.append(("mv_allow_down", allowDownload ? "1" : "0"))
        fields.append(("mv_thumb", thumbnail))
        fields.append(("mv_width", String(width)))
        fields.append(("mv_height", String(height)))
        if let description { fields.append(("mv_desc", description)) }
        if let tags { fields.append(("mv_tag", tags)) }
        return try await appPost("/movie/insert-mvinfo", fields: fields).firstObject
    }

    /// 등록한 동영상 정보를 고칩니다. (`POST /movie/modify-mvinfo`)
    func uploadModifyMovieInfo(
        gallery: String,
        token: String,
        movieNo: String,
        allowDownload: Bool = false,
        description: String? = nil,
        tags: String? = nil
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = []
        if let userId = loginUserId { fields.append(("confirm_id", userId)) }
        fields.append(("id", gallery))
        fields.append(("mv_token", token))
        fields.append(("mv_no", movieNo))
        fields.append(("mv_allow_down", allowDownload ? "1" : "0"))
        if let description { fields.append(("mv_desc", description)) }
        if let tags { fields.append(("mv_tag", tags)) }
        return try await appPost("/movie/modify-mvinfo", fields: fields).firstObject
    }

    // MARK: - 보이스

    /// 보이스 리플(음성 게시물)을 올립니다. 로그인이 아니면 `name`이 닉네임입니다. (`POST upload.dcinside.com/_app_vr_board.php`)
    func uploadVoice(
        gallery: String,
        file: DCFilePart,
        name: String? = nil,
        downloadable: Bool = false
    ) async throws -> [String: Any] {
        var fields: [(String, String)] = [("gall_id", gallery)]
        if let userId = loginUserId, !userId.isEmpty {
            fields.append(("user_id", userId))
        } else if let name, !name.isEmpty {
            // TS와 같이 값 자체를 한 번 URL 인코딩해 multipart로 보냅니다.
            fields.append(("name", dcFormEncode(name)))
        }
        fields.append(("down_chk", downloadable ? "1" : "0"))
        return try await appPost(
            DCConst.uploadBase + "/_app_vr_board.php",
            fields: fields,
            files: [uploadPart(file, field: "upfile")]
        ).firstObject
    }

    // MARK: - 내부 헬퍼

    /// 파일 내용은 그대로 두고 폼 필드 이름만 바꿉니다.
    private func uploadPart(_ file: DCFilePart, field: String) -> DCFilePart {
        DCFilePart(field: field, filename: file.filename, mimeType: file.mimeType, data: file.data)
    }
}
