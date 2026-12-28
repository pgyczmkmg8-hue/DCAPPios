import WebKit

/// 디시 로그인 쿠키는 만료일 없는 '세션 쿠키'라 앱을 완전히 끄면 웹뷰가 버림 → 다시 켜면 로그아웃돼 있음.
/// 디시의 세션 쿠키만 키체인에 두었다가, 켤 때 첫 페이지를 열기 전에 되살림. 로그아웃하면 함께 지워짐
@MainActor
final class SessionKeeper: NSObject, WKHTTPCookieStoreObserver {
    static let shared = SessionKeeper()
    nonisolated static var service: String { "DCApp.dcinside.session" + Profile.keychainSuffix }

    /// 되살리기가 끝났는지. 그 전에는 저장하지 않음 (빈 저장소로 덮어쓰지 않게)
    private(set) var ready = false
    /// 네트워크 프로세스를 다시 띄우며 쿠키를 옮겨 담는 동안은 저장하지 않음 (끝나면 다시 저장)
    var paused = false { didSet { if oldValue, !paused { scheduleSave() } } }
    private var restoring: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// 켤 때 읽은 저장분 (그 뒤 페이지가 새 쿠키를 주면 키체인은 덮어써지므로 따로 들고 있음)
    private var atLaunch: [HTTPCookie] = []
    private var store: WKHTTPCookieStore { Profile.websiteDataStore.httpCookieStore }

    /// 처음 부르면 저장해 둔 쿠키를 웹뷰에 넣고 지켜보기 시작. 여러 화면이 함께 불러도 한 번만
    func restore() async {
        if let restoring { return await restoring.value }
        let task = Task { @MainActor in
            await readStored()
            ready = true
            store.add(self)
        }
        restoring = task
        await task.value
    }

    /// 키체인을 못 읽었으면(재시동 뒤 첫 잠금 해제 전 등) 저장분이 남아 있을 수 있음 → 읽을 수 있을 때까지 덮어쓰지 않음
    private var unread = true

    private func readStored() async {
        switch KeychainItem.read(Self.query) {
        case .unavailable: return
        case .missing: unread = false; return
        case .found(let data): unread = false; atLaunch = Self.decode(data)
        }
        let present = await store.allCookies()
        for cookie in atLaunch where !present.contains(where: {
            $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
        }) {
            await store.setCookie(cookie)
        }
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.scheduleSave() }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await save() }
        }
    }

    /// 지금 웹뷰에 있는 디시 세션 쿠키를 저장 (없으면 저장한 것도 지움). 앱이 뒤로 갈 때도 부름
    func save() async {
        guard ready, !paused else { return }
        if unread { await readStored() }
        guard !unread else { return }
        let cookies = await store.allCookies().filter { Self.isDCSessionCookie($0) }
        guard !paused else { return }      // 읽는 사이에 비워졌을 수 있음
        Self.write(cookies.isEmpty ? nil : Self.encode(cookies))
    }

    /// 켤 때 읽은 로그인 쿠키를 다시 넣음. 넣을 것이 있었으면 true
    func reapply() async -> Bool {
        for cookie in atLaunch { await store.setCookie(cookie) }
        return !atLaunch.isEmpty
    }

    func forget() {
        saveTask?.cancel()
        atLaunch = []
        unread = false
        Self.write(nil)
    }

    nonisolated static func isDCSessionCookie(_ c: HTTPCookie) -> Bool {
        let d = c.domain.lowercased()
        return c.expiresDate == nil && (d == "dcinside.com" || d.hasSuffix(".dcinside.com"))
    }

    nonisolated static func encode(_ cookies: [HTTPCookie]) -> Data? {
        let list: [[String: Any]] = cookies.compactMap { c in
            guard let p = c.properties else { return nil }
            var out: [String: Any] = [:]
            for (k, v) in p {
                if let u = v as? URL { out[k.rawValue] = u.absoluteString }
                else if v is String || v is NSNumber || v is Date { out[k.rawValue] = v }
            }
            return out
        }
        return try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
    }

    nonisolated static func decode(_ data: Data?) -> [HTTPCookie] {
        guard let data,
              let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            HTTPCookie(properties: Dictionary(uniqueKeysWithValues: item.map { (HTTPCookiePropertyKey($0.key), $0.value) }))
        }
    }

    // MARK: 키체인

    private nonisolated static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "cookies"]
    }

    private nonisolated static func write(_ data: Data?) {
        KeychainItem.write(query, data, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }
}
