import SwiftUI
import UserNotifications
import BackgroundTasks
import WebKit

/// 디시 알림 → iOS 알림
/// 앱이 백그라운드에 있을 때 iOS가 정한 간격으로 깨워주면(BGAppRefreshTask)
/// 웹뷰의 로그인 쿠키로 디시 알림 목록(/alarm/notification)을 받아서 새것만 로컬 알림으로 띄움
enum DCNotify {
    static let refreshTaskID = "MACHU.DCAPPbeta.refresh"          // Info.plist BGTaskSchedulerPermittedIdentifiers 와 같아야 함
    static let enabledKey = "notifyEnabled"
    static let openURL = Notification.Name("DCOpenNotificationURL")
    private static let seenKey = "notifySeenKeys"
    private static let endpoint = URL(string: "https://m.dcinside.com/alarm/notification")!

    /// 알림 기능 전체 스위치 (false면 설정에서 숨김)
    static let featureAvailable = true

    static var enabled: Bool { featureAvailable && Profile.defaults.bool(forKey: enabledKey) }

    /// 확인 간격(분). 앱을 보는 동안은 이 간격마다, 백그라운드에서는 이보다 일찍 깨우지 말라고 iOS에 요청
    static let intervalKey = "notifyIntervalMinutes"
    static let intervals = [5, 15, 60]
    static var intervalMinutes: Int {
        let v = Profile.defaults.integer(forKey: intervalKey)
        return intervals.contains(v) ? v : 15
    }
    /// 로그인한 상태에서만 요청 (로그아웃 상태의 응답은 빈 목록이라 보낼 이유가 없음)
    static var loggedIn: Bool { CredentialStore.currentAccountID != nil }
    /// 앱이 꺼져 있을 때 알림을 눌러 켠 경우, 화면이 뜬 뒤 열 주소
    static var pendingURL: URL?

    struct Item {
        let galleryID: String
        let postNo: Int
        let commentNo: Int?
        let type: String
        let subject: String
        var key: String { "\(galleryID)-\(postNo)-\(commentNo ?? 0)-\(type)" }
        var url: URL {
            DCGalleryID.alarmURL(galleryID, no: postNo, comment: commentNo, type: type)   // 갤로그 알림(G)은 갤로그 주소
        }
    }

    enum NotifyError: LocalizedError {
        case badResponse(String), rejected(String)
        var errorDescription: String? {
            switch self { case .badResponse(let s), .rejected(let s): "응답을 읽지 못했어요: \(s)" }
        }
    }

    // MARK: - 권한 / 예약

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// 다음 백그라운드 확인 예약 (끄면 예약 취소)
    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshTaskID)
        guard enabled else { return }
        let req = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(intervalMinutes * 60))   // 이 시간 뒤부터 (실제 시각은 iOS가 정함)
        try? BGTaskScheduler.shared.submit(req)
    }

    /// iOS가 백그라운드에서 깨웠을 때
    static func backgroundRefresh() async {
        schedule()                 // 다음 것도 미리 예약
        guard enabled else { return }
        _ = await check()
    }

    // MARK: - 확인

    /// 알림 목록을 받아 새것만 띄움. 결과를 글로 돌려줌 (설정의 '지금 확인'에 표시)
    static func check() async -> String {
        if !loggedIn { return "로그인해야 확인할 수 있어요" }
        if DCRateLimit.active { return "요청 제한(429) 중이라 잠시 쉬어요" }      // 제한 중에 요청을 더 보내면 제한이 길어짐
        do {
            let items = try await fetchRaw().compactMap(item)
            let defaults = Profile.defaults
            let firstRun = defaults.object(forKey: seenKey) == nil
            let new = remember(items)
            // 앱 안 알림에 이미 있는 것(PC 화면에서 받아 본 것)은 다시 띄우지 않음
            let unknown = new.filter { !AlarmStore.shared.has(galleryID: $0.galleryID, postNo: $0.postNo, commentNo: $0.commentNo) }
            if !firstRun {
                for it in unknown.prefix(5) { await show(it) }
            }

            var lines = ["받은 알림 \(items.count)개, 새 알림 \(unknown.count)개" + (firstRun ? " (처음이라 띄우지 않고 기록만 함)" : "")]
            lines += items.prefix(3).map { "· [\($0.type)] \($0.subject)" }
            return lines.joined(separator: "\n")
        } catch {
            return "확인 실패: \(error.localizedDescription)"
        }
    }

    // MARK: 앱을 보는 동안의 확인

    private static var nextForeground = Date.distantPast
    private static var failures = 0

    /// 지금 모바일 웹에서 받을 차례인지. 차례면 다음 시각을 먼저 잡음 (창이 여러 개여도 한 번만)
    static func foregroundDue() -> Bool {
        guard enabled, loggedIn, !DCRateLimit.active else { return false }
        let interval = TimeInterval(intervalMinutes * 60)
        // 간격을 줄였으면 예전에 잡은 먼 시각을 당김 (실패로 늘린 간격은 그대로)
        if failures == 0, nextForeground > Date().addingTimeInterval(interval) { nextForeground = Date().addingTimeInterval(interval) }
        guard Date() >= nextForeground else { return false }
        nextForeground = Date().addingTimeInterval(interval)
        return true
    }

    /// 받은 목록(앱 알림 창 모양). 실패하면 nil이고 다음 간격을 두 배씩(최대 1시간) 늘림
    static func foregroundList() async -> [[String: Any]]? {
        do {
            let list = try await fetchRaw()
            failures = 0
            _ = remember(list.compactMap(item))      // 화면에서 본 것은 백그라운드에서 다시 알리지 않음
            return list
        } catch {
            failures += 1
            let wait = min(TimeInterval(intervalMinutes * 60) * pow(2, Double(failures)), 3600)
            nextForeground = Date().addingTimeInterval(max(wait, TimeInterval(intervalMinutes * 60)))
            return nil
        }
    }

    /// 설정에서 켜거나 간격을 바꿨을 때: 다음 확인 시각과 백그라운드 예약을 새로 잡음
    static func settingsChanged() {
        nextForeground = .distantPast
        failures = 0
        schedule()
    }

    /// 새로 본 알림을 기록하고 그것만 돌려줌
    private static func remember(_ items: [Item]) -> [Item] {
        var seen = Profile.defaults.stringArray(forKey: seenKey) ?? []
        let known = Set(seen)
        let new = items.filter { !known.contains($0.key) }
        seen.append(contentsOf: new.map(\.key))
        if seen.count > 500 { seen.removeFirst(seen.count - 500) }
        Profile.defaults.set(seen, forKey: seenKey)
        return new
    }

    // MARK: 요청

    private static var csrfCache: String?

    /// 보통 요청 1번. 거절당했을 때만 첫 화면에서 토큰을 읽어 한 번 더 (요청 제한 429·서버 오류에는 다시 보내지 않음)
    private static func fetchRaw() async throws -> [[String: Any]] {
        // 'PC버전' 쿠키를 실으면 모바일 주소가 PC로 돌려보내짐
        let cookies = await Profile.websiteDataStore.httpCookieStore.allCookies()
            .filter { $0.domain.hasSuffix("dcinside.com") && $0.name != "m_dcinside_web" }
        do {
            return try await request(cookies: cookies, csrf: csrfCache)
        } catch NotifyError.rejected {
            csrfCache = await csrfToken(cookies: cookies)
            guard let token = csrfCache else { throw NotifyError.badResponse("토큰을 읽지 못했어요") }
            return try await request(cookies: cookies, csrf: token)
        }
    }

    /// 앱 VPN을 쓰는 중이면 웹 화면과 같은 길로 (로그인한 세션이 다른 IP로 보이지 않게)
    private static var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        if #available(iOS 17.0, *) { c.proxyConfigurations = Profile.websiteDataStore.proxyConfigurations }
        return URLSession(configuration: c)
    }

    private static func baseRequest(_ url: URL, cookies: [HTTPCookie]) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpShouldHandleCookies = false
        for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("https://m.dcinside.com/", forHTTPHeaderField: "Referer")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    private static var userAgent: String {
        let v = UIDevice.current.systemVersion.replacingOccurrences(of: ".", with: "_")
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(v) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    }

    private static func request(cookies: [HTTPCookie], csrf: String?) async throws -> [[String: Any]] {
        var req = baseRequest(endpoint, cookies: cookies)
        req.httpMethod = "POST"
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("https://m.dcinside.com", forHTTPHeaderField: "Origin")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        if let csrf { req.setValue(csrf, forHTTPHeaderField: "X-CSRF-TOKEN") }
        req.httpBody = Data()
        let session = self.session
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 {
            let after = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
            DCRateLimit.cooldown(seconds: max(after, 300))
            throw NotifyError.badResponse("요청 제한(429)")
        }
        if status >= 500 { throw NotifyError.badResponse("서버 오류 \(status)") }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["result"] as? Bool) == true else {
            throw NotifyError.rejected(String(decoding: data.prefix(120), as: UTF8.self))
        }
        return (obj["data"] as? [[String: Any]] ?? []).map { d in
            var out = d
            if let t = intValue(d["time"]) { out["time"] = t }      // 문자열로 올 때도 지난 알림을 시각으로 거를 수 있게
            return out
        }
    }

    private static func item(_ d: [String: Any]) -> Item? {
        guard let gid = d["gallery_id"] as? String, let no = intValue(d["gallery_no"]) else { return nil }
        let rawCno = intValue(d["comment_no"]) ?? intValue(d["fcno"]) ?? intValue(d["c_no"]) ?? intValue(d["cno"]) ?? intValue(d["reply_no"])
        let cno = rawCno.flatMap { $0 > 0 ? $0 : nil }
        return Item(galleryID: gid, postNo: no, commentNo: cno,
                    type: d["type"] as? String ?? "", subject: decodeEntities(d["subject"] as? String ?? ""))
    }

    private static func csrfToken(cookies: [HTTPCookie]) async -> String? {
        let req = baseRequest(URL(string: "https://m.dcinside.com/")!, cookies: cookies)
        let session = self.session
        defer { session.finishTasksAndInvalidate() }
        guard let res = try? await session.data(for: req), (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let html = String(decoding: res.0, as: UTF8.self)
        guard let r = html.range(of: #"name="csrf-token"\s+content="([^"]+)""#, options: .regularExpression) else { return nil }
        let m = String(html[r])
        guard let q = m.range(of: #"content=""#) else { return nil }
        return String(m[q.upperBound...].dropLast())
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func show(_ it: Item) async {
        let c = UNMutableNotificationContent()
        c.title = ["R", "C"].contains(it.type) ? "새 댓글" : "디시 알림"
        c.body = it.subject
        c.sound = .default
        c.threadIdentifier = it.galleryID
        c.userInfo = ["url": it.url.absoluteString]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: it.key, content: c, trigger: nil))
    }

    /// 알림을 눌렀을 때
    static func open(_ string: String?) {
        guard let string, let url = URL(string: string) else { return }
        pendingURL = url
        NotificationCenter.default.post(name: openURL, object: url)
    }
}

/// 알림 표시·탭 처리
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        VerticalBarPin.install()      // 듀오 상태바 가로: 시트·전체 화면이 뜰 때 세로로 갔다 오지 않게
        UNUserNotificationCenter.current().delegate = self
        BackgroundAudio.applyStored()     // 배경 음악 유지 설정이 켜져 있으면 시작할 때 오디오 세션 맞춤
        return true
    }

    // 거꾸로 세로를 포함해 네 방향 모두 허용 (듀오 내부 디스플레이)
    nonisolated func application(_ application: UIApplication,
                                 supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .all
    }

    // 앱을 보고 있을 때도 배너로 표시
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let url = response.notification.request.content.userInfo["url"] as? String
        await MainActor.run { DCNotify.open(url) }
    }
}
