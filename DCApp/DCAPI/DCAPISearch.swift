import Foundation

/// 통합 검색 종류입니다.
enum DCSearchType: String {
    case searchMain = "search_main"
    case gallName = "gall_name"
    case wiki
    case gallContent = "gall_content"
    case movie
    case pumGall = "pum_gall"
    /// 자동완성
    case `default`
}

/// 게시글 검색(`gall_content`) 정렬입니다.
enum DCSearchSort: String {
    case rankup
    case recency
}

/// 통합 검색 옵션입니다.
struct DCSearchOptions {
    var type: DCSearchType = .searchMain
    var page: Int?
    var sort: DCSearchSort?
}

extension DCClient {
    /// 통합 검색 (`POST app.dcinside.com/api/_total_search_new.php`)
    func search(_ keyword: String, options: DCSearchOptions = DCSearchOptions()) async throws -> [String: Any] {
        var fields: [(String, String)] = [("keyword", keyword)]
        if let page = options.page {
            fields.append(("page", String(page)))
        }
        if let uid = loginUserId {
            fields.append(("confirm_id", uid))
        }
        fields.append(("search_type", options.type.rawValue))
        if let sort = options.sort {
            fields.append(("content_sort", sort.rawValue))
        }
        let response = try await appPost("/api/_total_search_new.php", fields: fields)
        return response.firstObject
    }
}
