import Foundation
import WebKit

/// 글을 떠나거나 분할 화면의 대상이 바뀌어도 다른 글의 댓글을 섞지 않는다.
struct CommentDrawTarget: Identifiable {
    let browser: WebViewModel
    let gallery: Gallery
    let id: String
    let number: String

    init?(_ browser: WebViewModel) {
        guard let url = browser.url, url.scheme == "https", let key = PostKey.from(url),
              let g = Gallery.parse(url), let no = key.split(separator: "/").last else { return nil }
        self.browser = browser
        id = key
        number = String(no)
        gallery = Gallery(galleryID: g.id, name: Gallery.guessName(title: browser.title, url: url, id: g.id), kind: g.kind)
    }
}

nonisolated struct DrawComment: Decodable, Identifiable {
    let id: Int
    let uid, ip, nick, text, time: String
    let fixed, author, deleted: Bool
    var kind: String { uid.isEmpty ? "유동" : (fixed ? "고닉" : "반고닉") }
    var code: String { uid.isEmpty ? ip : uid }
    var identity: String {
        if !uid.isEmpty { return "u:" + uid.lowercased() }
        return ip.isEmpty ? "n:" + nick : "i:" + ip
    }

    /// 올해 댓글은 연도를, 모바일은 초를 생략한다. 서버 표시는 한국 시간.
    func date(now: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let parts = time.split(separator: " ")
        guard parts.count == 2 else { return nil }
        let day = parts[0].split(separator: ".").compactMap { Int($0) }
        let clock = parts[1].split(separator: ":").compactMap { Int($0) }
        guard (2...3).contains(day.count), (2...3).contains(clock.count) else { return nil }
        let year = day.count == 3 ? (day[0] < 100 ? 2000 + day[0] : day[0]) : cal.component(.year, from: now)
        var c = DateComponents(year: year, month: day[day.count-2], day: day.last,
                               hour: clock[0], minute: clock[1], second: clock.count == 3 ? clock[2] : 0)
        if day.count == 2, let d = cal.date(from: c), d.timeIntervalSince(now) > 86400 { c.year = year - 1 }
        return c.isValidDate(in: cal) ? cal.date(from: c) : nil
    }
}

nonisolated struct DrawPage: Decodable {
    let total: Int
    let more: Bool
    let galleryName: String
    let previous: String
    let rows: [DrawComment]
}

nonisolated enum DrawError: Error, LocalizedError {
    case changed, incomplete, timeout, limit, failed, hidden, insufficient, capped, anonymous
    var message: String {
        switch self {
        case .changed: "원래 글을 열고 다시 시도해 주세요."
        case .incomplete: "댓글 수가 바뀌었거나 일부 댓글을 받지 못했어요. 다시 시도해 주세요."
        case .timeout: "댓글 조회 시간이 초과됐어요."
        case .limit: "요청이 제한됐어요. 잠시 뒤 다시 시도해 주세요."
        case .failed: "조회 실패"
        case .hidden: "갤로그 비공개"
        case .insufficient: "활동 수 미달"
        case .capped: "100쪽 이내 미확인"
        case .anonymous: "유동 · 활동 확인 불가"
        }
    }
    var errorDescription: String? { message }
}

@MainActor
private final class DrawPageRequest {
    private var pending: CheckedContinuation<DrawPage, Error>?
    private var timer: Task<Void, Never>?

    private func finish(_ result: Result<DrawPage, Error>) {
        guard let pending else { return }
        self.pending = nil
        timer?.cancel()
        pending.resume(with: result)
    }

    func read(_ target: CommentDrawTarget, page: Int, previous: String) async throws -> DrawPage {
        let web = target.browser.webView
        guard web.url.flatMap(PostKey.from) == target.id else { throw DrawError.changed }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(18)) } catch { return }
                    self?.finish(.failure(DrawError.timeout))
                }
                web.callAsyncJavaScript(Self.script, arguments: ["page": page, "previous": previous,
                    "gid": target.gallery.galleryID, "number": target.number], in: nil, in: .page) { [weak self] result in
                    guard let self, pending != nil else { return }
                    guard web.url.flatMap(PostKey.from) == target.id else { finish(.failure(DrawError.changed)); return }
                    guard case .success(let value) = result, let json = value as? String else {
                        finish(.failure(DrawError.incomplete)); return
                    }
                    if json == "429" { finish(.failure(DrawError.limit)); return }
                    guard let output = try? JSONDecoder().decode(DrawPage.self, from: Data(json.utf8)) else {
                        finish(.failure(DrawError.incomplete)); return
                    }
                    finish(.success(output))
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    // 현재 문서의 목록 조회 API만 호출한다. 숨긴 댓글, 접힌 답글, 정렬·광고에 따라 달라지는 화면 DOM은 집계하지 않는다.
    static let script = #"""
    const pc = location.hostname === 'gall.dcinside.com';
    const value = id => document.getElementById(id)?.value || '';
    if (location.protocol !== 'https:' || (!pc && location.hostname !== 'm.dcinside.com')
        || value('id') !== gid || value('no') !== number) return '';
    const get = (el, sel) => el?.querySelector(sel);
    const text = el => (el?.textContent || '').trim();
    const fragment = html => {
      const t = document.createElement('template');
      t.innerHTML = html || '';
      return t.content;
    };
    const bodyText = el => {
      if (!el) return '';
      el.querySelectorAll('br').forEach(b => b.replaceWith('\n'));
      el.querySelectorAll('img').forEach(i => i.replaceWith(i.alt || '[디시콘]'));
      return text(el);
    };
    const headers = {'X-Requested-With':'XMLHttpRequest'};
    let params;
    if (pc) {
      const data = window.jQuery?.(document).data() || {};
      params = {id:gid, no:number, cmt_id:data.comment_id || gid, cmt_no:data.comment_no || number,
        focus_cno:'', focus_pno:'', e_s_n_o:value('e_s_n_o'), cvt:value('cvt'), comment_page:page,
        sort:'D', prevCnt:previous, _GALLTYPE_:value('_GALLTYPE_'), secret_article_key:value('secret_article_key'),
        clean:'', nptest:''};
    } else {
      headers['X-CSRF-TOKEN'] = get(document,'meta[name="csrf-token"]')?.content || '';
      params = {id:gid, no:number, cpage:page, managerskill:value('managerskill'), csort:'', permission_pw:value('secret_pw')};
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 15000);
    try {
      const response = await fetch(pc ? '/board/comment/' : '/ajax/response-comment', {
        method:'POST', body:new URLSearchParams(params), headers, signal:controller.signal, mode:'same-origin', redirect:'error'
      });
      if (response.status === 429) return '429';
      if (!response.ok) return '';
      let total, more, prev = '', rows = [];
      if (pc) {
        const res = await response.json();
        total = Number(String(res.total_cnt).replace(/,/g,''));
        const paging = fragment(res.pagination);
        const current = text(get(paging,'em'));
        if (current && Number(current) !== page) return '';
        more = [...paging.querySelectorAll('a')].some(a => Number((a.href.match(/viewComments\((\d+)/)||[])[1] || text(a)) > page);
        prev = String(res.comment_cnt ?? '');
        const owner = get(document,'.gallview_head .gall_writer')?.dataset.uid || '';
        for (const c of res.comments || []) {
          if (c.nicktype === 'COMMENT_BOY' || !Number(c.no)) continue;
          const w = fragment(c.gallog_icon);
          const uid = String(c.user_id || '');
          const author = uid ? uid === owner : text(get(w,'.nickname em > span.font_grey')) === '글쓴'
             || /^글쓴\s/.test(text(get(w,'.nickname.an')));
          const fixed = !!get(w,'img[src*="/fix_"]') || String(c.nicktype) === '20';
          rows.push({id:Number(c.no),uid,ip:String(c.ip||''),nick:String(c.name || text(get(w,'.nickname.an'))),
            author,fixed,text:bodyText(fragment(c.memo)) || (c.voice ? '[보이스리플]' : ''),time:String(c.reg_date||''),
            deleted:c.del_yn === 'Y' || String(c.is_delete) === '1'});
        }
      } else {
        const box = fragment(await response.text());
        total = Number(get(box,'#reple_totalCnt')?.value);
        if (Number(get(box,'#cpage')?.value) !== page) return '';
        more = !!get(box,'a[href*="comment_list(2)"],[onclick*="comment_list(2)"]');
        const owner = get(document,'.gallview-tit-box a[href*="/gallog/"]')?.getAttribute('href')?.split('/').pop();
        for (const li of box.querySelectorAll('li[no][id^="comment_cnt_"]')) {
          const info = get(li,'.ginfo-area'), uid = get(info,'.blockCommentId')?.dataset.info || '';
          const nick = text(get(info,'.nick'));
          rows.push({id:Number(li.getAttribute('no')),uid,nick,ip:text(get(info,'.ip')).replace(/[()]/g,''),
            author:uid ? uid === owner : li.classList.contains('on') || !!get(info,'.writer'),
            fixed:!!get(info,'.gonick,.m-gonick,.sub-gonick'),time:text(get(li,'.date')),
            text:bodyText(get(li,'.txt')) || bodyText(get(li,'.dccon-view-box')),deleted:!info});
        }
      }
      const galleryName = pc ? value('gallery_name') : text(get(document,'#viewtop .gall-tit-lnk'));
      return JSON.stringify({total,more,previous:prev,rows,galleryName});
    } finally {clearTimeout(timer)}
    """#
}

extension CommentDrawTarget {
    func comments(progress: (String) -> Void) async throws -> ([DrawComment], String) {
        var seen = Set<Int>(), rows = [DrawComment]()
        var total: Int?, previous = ""
        for page in 1...500 {
            try Task.checkCancellation()
            progress("댓글 \(page)쪽 · \(rows.count)개 확인")
            let result = try await DrawPageRequest().read(self, page: page, previous: previous)
            if let total, total != result.total { throw DrawError.incomplete }
            total = result.total
            previous = result.previous
            for row in result.rows where row.id > 0 && seen.insert(row.id).inserted { rows.append(row) }
            if !result.more {
                guard rows.count == result.total else { throw DrawError.incomplete }
                return (rows, result.galleryName)
            }
            guard !result.rows.isEmpty else { throw DrawError.incomplete }
            try await Task.sleep(for: .milliseconds(450))
        }
        throw DrawError.incomplete
    }
}

// MARK: - 비로그인 공개 갤로그

nonisolated struct DrawCount {
    let count: Int
    var lowerBound = false
    var display: String { "\(count)" + (lowerBound ? "+" : "") }
}

nonisolated struct DrawActivity {
    var posts: DrawCount?
    var comments: DrawCount?
    var display: String {
        "글 \(posts?.display ?? "미조회") · 댓글 \(comments?.display ?? "미조회")"
    }
}

nonisolated enum DrawLog {
    static func matches(_ pattern: String, in html: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).map { result in
            (1..<result.numberOfRanges).map { i in
                Range(result.range(at: i), in: html).map { String(html[$0]) } ?? ""
            }
        }
    }

    // 비공개 항목에도 총수는 표시된다. 반드시 같은 헤더의 공개 표시까지 확인한다.
    static func summary(_ html: String, posting: Bool) throws -> Int {
        let label = posting ? "게시물" : "댓글"
        let pattern = #"<h2[^>]*>\s*"# + label + #"\s*<span class="num">\(([\d,]+)\)</span>\s*</h2>\s*<span class="(?:blue|grey)box">\s*(공개|비공개)\s*</span>"#
        guard let row = matches(pattern, in: html).first,
              let n = Int(row[0].replacingOccurrences(of: ",", with: "")) else { throw DrawError.failed }
        guard row[1] == "공개" else { throw DrawError.hidden }
        return n
    }

    static func category(_ html: String, name: String) -> Int? {
        guard !name.isEmpty else { return nil }
        let options = matches(#"<li data-value="(\d+)"[^>]*>\s*([^<]+)</li>"#, in: html)
        let found = options.filter { $0[1].replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines) == name }
        return found.count == 1 ? Int(found[0][0]) : nil
    }

    static func filteredCount(_ html: String) -> Int? {
        // 위쪽 '전체' 탭의 숫자가 아니라 필터 옆의 합계.
        let n = matches(#"<span class="num">\(([\d,]+)\)</span>\s*<span class="bluebox">공개</span>"#, in: html).first?.first
        return n.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
    }

    struct ListPage {
        let ids: Set<String>
        let allMatch: Bool
        let more: Bool
    }

    static func list(_ html: String, page: Int, gallery: Gallery?) throws -> ListPage {
        if html.contains(#"class="greybox">비공개"#) { throw DrawError.hidden }
        guard html.contains(#"class="bluebox">공개"#), html.contains("cont_listbox") else { throw DrawError.failed }
        let rows = matches(#"<li[^>]* data-no="(\d+)"[^>]*>(.*?)</li>"#, in: html)
        guard !rows.isEmpty else { throw DrawError.failed }
        var ids = Set<String>()
        for row in rows {
            if let gallery {
                guard let link = matches(#"<a[^>]+href="(https://gall\.dcinside\.com/[^"]+)"#, in: row[1]).first?.first,
                      let u = URL(string: link.replacingOccurrences(of: "&amp;", with: "&")),
                      let g = Gallery.parse(u) else { throw DrawError.failed }
                if g.id != gallery.galleryID || g.kind != gallery.kind { continue }
            }
            ids.insert(row[0])
        }
        let paging = matches(#"class="bottom_paging_box[^"]*">(.*?)</div>"#, in: html).first?.first ?? ""
        let current = matches(#"<em>(\d+)</em>"#, in: paging).first?.first.flatMap(Int.init) ?? 1
        guard current == page else { throw DrawError.failed }
        let more = matches(#"[?;]p=(\d+)"#, in: paging).contains { (Int($0[0]) ?? 0) > page }
        return ListPage(ids: ids, allMatch: rows.count == ids.count, more: more)
    }
}

/// 추첨 한 번의 조회 범위. ID별 검증 결과와 반고닉용 목록 스캔을 공유한다.
@MainActor
final class DrawActivityReader {
    let gallery: Gallery
    let name: String
    let options: DrawOptions
    let progress: (String) -> Void
    private let session: URLSession
    private var scanned: [String: Set<Int>] = [:]
    private var scannedPages = 0
    private var scanFinished = false
    private var scanFailed = false

    init(gallery: Gallery, name: String, options: DrawOptions, progress: @escaping (String) -> Void) {
        self.gallery = gallery
        self.name = name
        self.options = options
        self.progress = progress
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    func close() { session.invalidateAndCancel() }

    private func get(_ address: String) async throws -> String {
        try Task.checkCancellation()
        guard !DCRateLimit.active else { throw DrawError.limit }
        try await Task.sleep(for: .milliseconds(450))
        guard let url = URL(string: address) else { throw DrawError.failed }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw DrawError.failed }
        let html = String(decoding: data, as: UTF8.self)
        if http.statusCode == 429 || html.contains("너무 많은 요청으로") {
            DCRateLimit.cooldown(seconds: 30)
            throw DrawError.limit
        }
        guard http.statusCode == 200, http.url?.host == url.host, http.url?.path == url.path else { throw DrawError.failed }
        return html
    }

    private func scanPosts(_ uid: String) async throws -> DrawCount {
        let section = gallery.kind == .mini ? "mini" : (gallery.kind == .person ? "person" : "board")
        while !scanFinished && scannedPages < 100 && scanned[uid, default: []].count < options.posts {
            guard !scanFailed else { throw DrawError.failed }
            let page = scannedPages + 1
            progress("반고닉 작성글 · 공통 목록 \(page)/100쪽")
            do {
                let html = try await get("https://m.dcinside.com/\(section)/\(gallery.galleryID)?page=\(page)")
                let rows = IdPostSearcher.parse(html, gallery: gallery)
                if rows.isEmpty {
                    guard html.contains("gall-detail-lst"), !html.contains("gall-detail-lnktb") else { throw DrawError.failed }
                    scanFinished = true
                }
                for row in rows where !row.info.isEmpty { scanned[row.info.lowercased(), default: []].insert(row.no) }
                scannedPages = page
            } catch {
                scanFailed = true
                throw error
            }
        }
        let n = scanned[uid]?.count ?? 0
        if !scanFinished && n < options.posts { throw DrawError.capped }
        return DrawCount(count: n, lowerBound: !scanFinished)
    }

    private func count(_ base: String, minimum: Int, total: Int) async throws -> DrawCount {
        if (!options.direct && !options.local) || total == 0 { return DrawCount(count: total) }
        var html = try await get(base)
        var path = base
        if options.local, let cno = DrawLog.category(html, name: name) {
            let filtered = base + "/index?cno=\(cno)"
            let data = try await get(filtered)
            // 동명 갤러리 오인 방지. 이름은 검색 힌트로만 쓰고 실제 글 URL의 갤러리 ID와 종류를 대조한다.
            if try DrawLog.list(data, page: 1, gallery: gallery).allMatch {
                if !options.direct, let n = DrawLog.filteredCount(data) { return DrawCount(count: n) }
                html = data
                path = filtered
            }
        }
        var seen = Set<String>()
        for page in 1...100 {
            progress("\(base.hasSuffix("/posting") ? "글" : "댓글") 목록 · \(page)/100쪽")
            if page > 1 { html = try await get(path + (path == base ? "?" : "&") + "p=\(page)") }
            let list = try DrawLog.list(html, page: page, gallery: options.local ? gallery : nil)
            seen.formUnion(list.ids)
            if !list.more { return DrawCount(count: seen.count) }
            if seen.count >= minimum { return DrawCount(count: seen.count, lowerBound: true) }
        }
        throw DrawError.capped
    }

    private func homeURL(_ c: DrawComment) throws -> String {
        guard !c.uid.isEmpty else { throw DrawError.anonymous }
        guard c.uid.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { throw DrawError.failed }
        return "https://gallog.dcinside.com/" + c.uid
    }

    func publicCounts(_ c: DrawComment) async throws -> String {
        let home = try await get(homeURL(c))
        func label(_ posting: Bool) -> String {
            do { return String(try DrawLog.summary(home, posting: posting)) }
            catch { return (error as? DrawError)?.message ?? "조회 실패" }
        }
        return "글 \(label(true)) · 댓글 \(label(false))"
    }

    func activity(_ c: DrawComment) async throws -> DrawActivity {
        let base = try homeURL(c)
        let home = try await get(base)
        let posts = options.posts > 0 ? try DrawLog.summary(home, posting: true) : nil
        let comments = options.comments > 0 ? try DrawLog.summary(home, posting: false) : nil
        var activity = DrawActivity()
        // 전체 집계에서는 이미 받은 공개 항목을 추가 요청 없이 함께 보여 준다.
        if !options.local {
            if posts == nil, let n = try? DrawLog.summary(home, posting: true) { activity.posts = DrawCount(count: n) }
            if comments == nil, let n = try? DrawLog.summary(home, posting: false) { activity.comments = DrawCount(count: n) }
        }
        if let posts {
            let n: DrawCount
            if options.direct && options.local && !c.fixed {
                n = try await scanPosts(c.uid.lowercased())
            } else {
                n = try await count(base + "/posting", minimum: options.posts, total: posts)
            }
            guard n.count >= options.posts else { throw DrawError.insufficient }
            activity.posts = n
        }
        if let comments {
            let n = try await count(base + "/comment", minimum: options.comments, total: comments)
            guard n.count >= options.comments else { throw DrawError.insufficient }
            activity.comments = n
        }
        return activity
    }
}
