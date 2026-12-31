import Foundation
import SwiftUI   // Array.move(fromOffsets:toOffset:)는 SwiftUI에 들어 있음
import Security
import WebKit

struct LoginCredential: Codable, Equatable, Identifiable {
    var id: String          // 디시 아이디
    var password: String
}

/// 여러 계정을 iOS 키체인에 저장합니다.
/// (암호화되어 저장되며, 이 기기에서 잠금 해제 상태일 때만 읽을 수 있고, 백업/다른 기기로 넘어가지 않습니다)
/// 목록의 맨 앞 계정 = 가장 최근에 쓴 계정(기본 계정)
enum CredentialStore {
    private static let service = "DCApp.dcinside.accounts" + Profile.keychainSuffix
    private static let account = "list"
    private static let legacyService = "DCApp.dcinside.login"   // 예전 버전(계정 1개) 저장 위치
    private static let currentKey = "currentAccountID"

    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// 저장된 모든 계정 (최근 사용 순)
    static func all() -> [LoginCredential] { stored() ?? [] }

    /// 목록 풀기. 일부가 깨졌으면 읽히는 계정만 살리고 broken = true
    private static func decode(_ data: Data) -> (list: [LoginCredential], broken: Bool) {
        if let list = try? JSONDecoder().decode([LoginCredential].self, from: data) { return (list, false) }
        let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
        return (items.compactMap { item in
            guard let d = item as? [String: Any], let id = d["id"] as? String, let pw = d["password"] as? String else { return nil }
            return LoginCredential(id: id, password: pw)
        }, true)
    }

    /// 깨진 목록을 고쳐 쓰기 전에 원래 값을 키체인의 다른 칸에 남김. 지금 못 읽거나 남기지 못했으면 false → 고쳐 쓰지 않음
    private static func keepBroken() -> Bool {
        switch KeychainItem.read(query(service, account)) {
        case .unavailable: return false
        case .missing: return true
        case .found(let data):
            guard decode(data).broken else { return true }
            print("[CredentialStore] 계정 목록이 깨져 있어 따로 남기고 새로 씀 (\(data.count)바이트)")
            return KeychainItem.write(query(service, account + ".broken"), data, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        }
    }

    /// nil = 지금은 읽을 수 없음 (기기 잠김 등). 이때 목록을 고쳐 쓰면 저장된 계정이 사라지므로 '없음'과 구분
    private static func stored() -> [LoginCredential]? {
        switch KeychainItem.read(query(service, account)) {
        case .unavailable: return nil
        case .found(let data): return decode(data).list
        case .missing: break
        }
        // 예전 버전에서 저장한 계정 1개가 있으면 옮겨오기
        if Profile.isPrimary, case .found(let old) = KeychainItem.read(query(legacyService, "default")),
           let c = try? JSONDecoder().decode(LoginCredential.self, from: old) {
            if saveAll([c], notify: false) { SecItemDelete(query(legacyService, "default") as CFDictionary) }
            return [c]
        }
        return []
    }

    @discardableResult
    private static func saveAll(_ list: [LoginCredential], notify: Bool = true) -> Bool {
        guard keepBroken() else { return false }
        var ok = false
        if list.isEmpty {
            ok = KeychainItem.write(query(service, account), nil, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        } else if let data = try? JSONEncoder().encode(list) {
            ok = KeychainItem.write(query(service, account), data, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        }
        if notify { NotificationCenter.default.post(name: DC.credentialsChanged, object: nil) }
        return ok
    }

    /// 기본 계정 (로그인 화면 자동 입력에 사용)
    static func load() -> LoginCredential? { all().first }

    static func contains(_ c: LoginCredential) -> Bool { all().contains(c) }

    /// 추가 또는 비밀번호 갱신 → 맨 앞(기본 계정)으로
    static func save(_ c: LoginCredential) {
        guard var list = stored() else { return }
        list.removeAll { $0.id == c.id }
        list.insert(c, at: 0)
        saveAll(list)
    }

    static func remove(id: String) {
        guard let list = stored() else { return }
        saveAll(list.filter { $0.id != id })
        Task { @MainActor in AccountStyleStore.shared.remove(id) }
        if currentAccountID == id { currentAccountID = nil }
    }

    static func move(from: IndexSet, to: Int) {
        guard var list = stored() else { return }
        list.move(fromOffsets: from, toOffset: to)
        saveAll(list)
    }

    /// 이 앱에서 마지막으로 로그인한 계정 (표시용)
    static var currentAccountID: String? {
        get { Profile.defaults.string(forKey: currentKey) }
        set {
            Profile.defaults.set(newValue, forKey: currentKey)
            NotificationCenter.default.post(name: DC.credentialsChanged, object: nil)
        }
    }
}

/// 디시 로그인 상태(쿠키 등) 지우기
enum DCSession {
    /// stillWanted: 기다리다 그만둔(시간 초과·취소) 전환이면 false → 아직 안 지웠으면 지우지 않고 끝냄.
    /// 이미 지우는 중이었다면 되돌릴 수 없으므로 표시도 로그아웃에 맞추되, 그 사이 새로 로그인한 것은 건드리지 않음
    @MainActor
    static func clear(notify: Bool, stillWanted: @MainActor () -> Bool = { true }) async {
        let store = Profile.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let before = CredentialStore.currentAccountID
        let records = await store.dataRecords(ofTypes: types)
        guard stillWanted() else { return }
        await store.removeData(ofTypes: types, for: records.filter { $0.displayName.contains("dcinside") })
        if !stillWanted(), CredentialStore.currentAccountID != before { return }
        CredentialStore.currentAccountID = nil
        SessionKeeper.shared.forget()
        DarkMode.restoreCookie()      // 사이트 데이터와 같이 지워진 다크모드 쿠키 복구
        await PCVersionCookie.ensure()
        if notify { NotificationCenter.default.post(name: DC.sessionChanged, object: nil) }
    }
}

/// 유동(비로그인)으로 글·댓글 쓸 때의 닉네임/비밀번호.
/// 디시는 이걸 사이트 저장소에 두는데, 로그인했다 풀면(사이트 데이터 삭제) 같이 지워져서 앱이 따로 기억함.
/// 닉네임은 UserDefaults, 비밀번호는 키체인.
enum AnonStore {
    private static let nickKey = "anonNick"
    private static let galleryNickKey = "anonNickByGallery"
    private static let lastNickKey = "anonLastNickByGallery"
    private static let service = "DCApp.dcinside.anon" + Profile.keychainSuffix
    private static let account = "password"

    private static func query(_ acc: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: acc]
    }

    private static func readKeychain(_ acc: String) -> String {
        guard case .found(let d) = KeychainItem.read(query(acc)) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    private static func writeKeychain(_ acc: String, _ value: String) {
        KeychainItem.write(query(acc), value.isEmpty ? nil : Data(value.utf8), accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }

    // MARK: 모든 갤러리 공통

    static var nick: String {
        get { Profile.defaults.string(forKey: nickKey) ?? "" }
        set { Profile.defaults.set(newValue, forKey: nickKey) }
    }

    static var password: String {
        get { readKeychain(account) }
        set { writeKeychain(account, newValue) }
    }

    // MARK: 갤러리별 (있으면 공통보다 우선)

    private static var galleryNicks: [String: String] {
        get { Profile.defaults.dictionary(forKey: galleryNickKey) as? [String: String] ?? [:] }
        set { Profile.defaults.set(newValue, forKey: galleryNickKey) }
    }

    private static func gid(_ g: String) -> String { DCGalleryID.bare(g) }

    /// 갤러리별 설정이 있는 갤러리 ID들
    static var galleryIDs: [String] { galleryNicks.keys.sorted() }

    static func hasGallery(_ g: String) -> Bool { galleryNicks[gid(g)] != nil }

    static func galleryNick(_ g: String) -> String { galleryNicks[gid(g)] ?? "" }
    static func galleryPassword(_ g: String) -> String { readKeychain("\(account)#\(gid(g))") }

    /// 그 갤러리의 설정을 저장(없으면 새로 만듦)
    static func setGallery(_ g: String, nick n: String, password p: String) {
        var d = galleryNicks
        d[gid(g)] = n
        galleryNicks = d
        writeKeychain("\(account)#\(gid(g))", p)
    }

    static func removeGallery(_ g: String) {
        var d = galleryNicks
        d[gid(g)] = nil
        galleryNicks = d
        writeKeychain("\(account)#\(gid(g))", "")
    }

    // 설정의 기존 ID 규칙은 유지하되, 사용 기록은 일반·미니(mi$)·인물(pr$)을 구분한다.
    static func preferredNick(for gallery: String) -> String? {
        let rule = galleryNick(gallery).trimmingCharacters(in: .whitespacesAndNewlines)
        if !rule.isEmpty { return rule }
        return Profile.defaults.dictionary(forKey: lastNickKey)?[gallery] as? String
    }

    static func rememberNick(_ value: String, for gallery: String) {
        guard !gid(gallery).isEmpty else { return }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // 설정값 자체가 사용 기록으로 남으면 규칙을 삭제해도 같은 이름이 다시 나타난다.
        if !name.isEmpty && !galleryNick(gallery).isEmpty { return }
        var last = Profile.defaults.dictionary(forKey: lastNickKey) as? [String: String] ?? [:]
        let next = name.isEmpty ? nil : name
        guard last[gallery] != next else { return }
        last[gallery] = next
        Profile.defaults.set(last, forKey: lastNickKey)
    }

    static func password(for g: String?) -> String {
        if let g {
            let p = galleryPassword(g)
            if !p.isEmpty { return p }
        }
        return password
    }

    /// 입력 중에는 비밀번호만 갱신한다. 닉네임 설정은 설정 화면에서만 바꾼다.
    static func updatePassword(_ p: String, for g: String?) {
        guard let g, !g.isEmpty else { password = p; return }
        setGallery(g, nick: galleryNick(g), password: p)
    }

    /// 페이지 스크립트에 넘길 갤러리별 값
    static var galleryScriptValue: [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        for g in galleryIDs { out[g] = ["nick": galleryNick(g), "pw": galleryPassword(g)] }
        for (key, name) in Profile.defaults.dictionary(forKey: lastNickKey) as? [String: String] ?? [:] {
            out[key, default: [:]]["lastNick"] = name
        }
        return out
    }
}
