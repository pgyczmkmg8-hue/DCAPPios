import Foundation
import Security

/// Keychain에 기기 인증 정보와 세션(아이디/비밀번호)을 저장합니다.
enum DCSecretStore {
    private static let service = "MACHU.DCAPPbeta.dcapi"

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func save(_ data: Data, account: String) {
        delete(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess { print("DCSecretStore: save 실패 \(status)") }
    }

    private static func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func loadCredentials() -> DCCredentials {
        guard let data = load(account: "device"),
              let creds = try? JSONDecoder().decode(DCCredentials.self, from: data) else {
            return DCCredentials()
        }
        return creds
    }

    static func saveCredentials(_ creds: DCCredentials) {
        if let data = try? JSONEncoder().encode(creds) { save(data, account: "device") }
    }

    static func loadSession() -> DCAPISession? {
        guard let data = load(account: "session") else { return nil }
        return try? JSONDecoder().decode(DCAPISession.self, from: data)
    }

    static func saveSession(_ session: DCAPISession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            save(data, account: "session")
        } else {
            delete(account: "session")
        }
    }

    static func clear() {
        delete(account: "device")
        delete(account: "session")
    }
}
