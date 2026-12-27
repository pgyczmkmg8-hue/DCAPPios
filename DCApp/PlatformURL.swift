import Foundation

/// 정식(모바일 웹)·베타(PC 웹) 앱은 같은 앱 ID라 덮어 설치되고 백업도 서로 복원함.
/// 저장해 둔 글·임시저장 주소를 지금 앱이 쓰는 쪽(모바일/PC) 주소로 바꿈. 그 밖의 주소는 그대로.
nonisolated enum PlatformURL {
    private enum Page { case list, view, write, modify }

    /// (갤러리 종류 앞머리 "", "mini", "person", "mgallery" / 화면 / 갤러리 ID / 글번호)
    private static func read(_ url: URL) -> (section: String, page: Page, id: String, no: String?)? {
        guard let host = url.host?.lowercased() else { return nil }
        let p = url.pathComponents.filter { $0 != "/" }
        if host == "m.dcinside.com" {
            guard p.count >= 2 else { return nil }
            func section(_ s: String) -> String { s == "mini" ? "mini" : (s == "person" ? "person" : "") }
            switch p[0] {
            case "board", "mini", "person":
                if p.count == 2 { return (section(p[0]), .list, p[1], nil) }
                guard p[2].allSatisfy(\.isNumber) else { return nil }
                return (section(p[0]), .view, p[1], p[2])
            case "write", "writemini", "writepr":
                let s = p[0] == "writemini" ? "mini" : (p[0] == "writepr" ? "person" : "")
                if p.count >= 4, p[2] == "modify" { return (s, .modify, p[1], p[3]) }
                return (s, .write, p[1], nil)
            default: return nil
            }
        }
        if host == "gall.dcinside.com" {
            guard let i = p.firstIndex(of: "board"), i + 1 < p.count else { return nil }
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = q.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
            let no = q.first(where: { $0.name == "no" })?.value
            let section = i > 0 ? p[0] : ""
            switch p[i + 1] {
            case "lists": return (section, .list, id, nil)
            case "view": return no.map { (section, .view, id, $0) }
            case "write": return (section, .write, id, nil)
            case "modify": return no.map { (section, .modify, id, $0) }
            default: return nil
            }
        }
        return nil
    }

    /// 새 글쓰기 화면인지 (모바일·PC 모두, 글 수정은 아님)
    static func isNewWrite(_ url: URL) -> Bool { read(url)?.page == .write }

    static func mobile(_ url: URL) -> URL {
        guard url.host?.lowercased() == "gall.dcinside.com", let r = read(url) else { return url }
        let board = r.section == "mini" ? "mini" : (r.section == "person" ? "person" : "board")
        let write = r.section == "mini" ? "writemini" : (r.section == "person" ? "writepr" : "write")
        let path = switch r.page {
        case .list: "\(board)/\(r.id)"
        case .view: "\(board)/\(r.id)/\(r.no ?? "")"
        case .write: "\(write)/\(r.id)"
        case .modify: "\(write)/\(r.id)/modify/\(r.no ?? "")"
        }
        return URL(string: "https://m.dcinside.com/" + path) ?? url
    }

    static func pc(_ url: URL) -> URL {
        guard url.host?.lowercased() == "m.dcinside.com", let r = read(url) else { return url }
        let prefix = r.section.isEmpty ? "" : "/" + r.section
        let page = switch r.page {
        case .list: "lists"
        case .view: "view"
        case .write: "write"
        case .modify: "modify"
        }
        let no = r.no.map { "&no=\($0)" } ?? ""
        return URL(string: "https://gall.dcinside.com\(prefix)/board/\(page)/?id=\(r.id)\(no)") ?? url
    }

    static func current(_ url: URL) -> URL { pc(url) }
}
