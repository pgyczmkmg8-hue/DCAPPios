import Foundation

private let dcJsonBase = "https://json.dcinside.com"

/// 랭킹/흥한 갤러리 종류입니다.
enum DCGalleryKind: String {
    case main
    case minor
    case mini
    case person

    var rankingPath: String {
        switch self {
        case .main: return "json1/ranking_gallery.php"
        case .minor: return "json1/mgallmain/mgallery_ranking.php"
        case .mini: return "json1/migallmain/migallery_ranking.php"
        case .person: return "json1/prgallmain/prgallery_ranking.php"
        }
    }

    var hotURL: String {
        switch self {
        case .main: return dcJsonBase + "/json0/gallmain/gallery_hot_day.php"
        case .minor: return DCConst.json2Base + "/json0/mgallmain/mgallery_hot.php"
        case .mini: return dcJsonBase + "/json0/mgallmain/migallery_hot.php"
        case .person: return dcJsonBase + "/json0/mgallmain/prgallery_hot.php"
        }
    }
}

extension DCClient {
    /// 갤로그 글/댓글 수 조회 (`GET app.dcinside.com/api/usergallogcnt`)
    func gallogCount(userId: String) async throws -> [String: Any] {
        let response = try await appGet("/api/usergallogcnt", query: [("g_id", userId)])
        return response.firstObject
    }

    /// 여러 갤러리의 현재 순위 조회 (`GET app.dcinside.com/api/gallery_rank`)
    func galleryRank(galleries: [String]) async throws -> [String: Any] {
        let response = try await appGet("/api/gallery_rank", query: [("id", galleries.joined(separator: ","))])
        return response.firstObject
    }

    /// 갤러리 랭킹 조회 (`GET json2.dcinside.com/json1/...`)
    func galleryRanking(kind: DCGalleryKind) async throws -> [[String: Any]] {
        let url = DCConst.json2Base + "/" + kind.rankingPath
        let response = try await http.request("GET", url)
        return DCJson.list(response.json)
    }

    /// 흥한 갤러리 목록 조회 (`GET json/json2.dcinside.com/json0/...`)
    func hotGalleries(kind: DCGalleryKind) async throws -> [[String: Any]] {
        let response = try await http.request("GET", kind.hotURL)
        return DCJson.list(response.json)
    }

    /// 카테고리별 추천 글 목록 조회 (`GET json2.dcinside.com/json1/recommend/recommend_{key}.php`)
    func recommendedArticles(key: String) async throws -> [[String: Any]] {
        let url = DCConst.json2Base + "/json1/recommend/recommend_\(key).php"
        let response = try await http.request("GET", url)
        return DCJson.list(response.json)
    }

    /// 앱 메인 화면 구성(힛갤/이슈 등) 조회 (`GET json2.dcinside.com/json3/main_content.php`)
    func mainContent() async throws -> [String: Any] {
        let response = try await http.request("GET", DCConst.json2Base + "/json3/main_content.php")
        return response.firstObject
    }

    /// 실시간 베스트 조회 (`GET app.dcinside.com/bestcontent/livebest`)
    func liveBest() async throws -> [[String: Any]] {
        let response = try await appGet("/bestcontent/livebest")
        return DCJson.list(response.json)
    }

    /// 갤러리 카테고리 목록 조회 (`GET json2.dcinside.com/json3/category_name.php`)
    func galleryCategories() async throws -> [[String: Any]] {
        let response = try await http.request("GET", DCConst.json2Base + "/json3/category_name.php")
        return DCJson.list(response.json)
    }

    /// 전체 갤러리 이름 목록 조회 (`GET json2.dcinside.com/json3/gall_name.php`)
    func galleryNames() async throws -> [[String: Any]] {
        let response = try await http.request("GET", DCConst.json2Base + "/json3/gall_name.php")
        return DCJson.list(response.json)
    }
}
