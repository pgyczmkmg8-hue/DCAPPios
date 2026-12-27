import Foundation
import Security

/// 키체인 항목 하나 읽기·쓰기. 지웠다가 다시 쓰지 않고 '고치기 → 없으면 새로 만들기' 순서라,
/// 도중에 기기가 잠기거나 앱이 꺼져도 있던 값이 사라지지 않음
nonisolated enum KeychainItem {
    enum ReadResult { case found(Data), missing, unavailable }      // unavailable = 잠김 등으로 지금 못 읽음 (없는 것과 구분)

    static func read(_ query: [String: Any]) -> ReadResult {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(q as CFDictionary, &item) {
        case errSecSuccess: return (item as? Data).map { .found($0) } ?? .unavailable
        case errSecItemNotFound: return .missing
        default: return .unavailable
        }
    }

    /// data가 nil이면 지움. 저장됐으면 true (실패해도 예전 값은 그대로)
    @discardableResult
    static func write(_ query: [String: Any], _ data: Data?, accessible: CFString) -> Bool {
        guard let data else {
            let s = SecItemDelete(query as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: accessible]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
