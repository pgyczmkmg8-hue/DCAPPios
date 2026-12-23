import WebKit

/// 디시 로그인 쿠키는 만료일 없는 '세션 쿠키'라 앱을 완전히 끄면 웹뷰가 버림 → 다시 켜면 로그아웃돼 있음.
/// 디시의 세션 쿠키만 키체인에 두었다가, 켤 때 첫 페이지를 열기 전에 되살림. 로그아웃하면 함께 지워짐
@MainActor
final class SessionKeeper: NSObject, WKHTTPCookieStoreObserver {
    static let shared = SessionKeeper()
    nonisolated static var service: String { "DCApp.dcinside.session" + Profile.keychainSuffix }

    /// 되살리기가 끝났는지. 그 전에는 저장하지 않음 (빈 저장소로 덮어쓰지 않게)
    private(set) var ready = false
    private var restoring: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var store: WKHTTPCookieStore { Profile.websiteDataStore.httpCookieStore }

    /// 처음 부르면 저장해 둔 쿠키를 웹뷰에 넣고 지켜보기 시작. 여러 화면이 함께 불러도 한 번만
    func restore() async {
        if let restoring { return await restoring.value }
        let task = Task { @MainActor in
            let present = await store.allCookies()
            for cookie in Self.decode(Self.read()) where !present.contains(where: {
                $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
            }) {
                await store.setCookie(cookie)
            }
            ready = true
            store.add(self)
        }
        restoring = task
        await task.value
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
        guard ready else { return }
        let cookies = await store.allCookies().filter { Self.isDCSessionCookie($0) }
        Self.write(cookies.isEmpty ? nil : Self.encode(cookies))
    }

    func forget() {
        saveTask?.cancel()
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

    private nonisolated static func read() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
    }

    private nonisolated static func write(_ data: Data?) {
        SecItemDelete(query as CFDictionary)
        guard let data else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
