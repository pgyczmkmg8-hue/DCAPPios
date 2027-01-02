import Foundation

enum DCError: Error, LocalizedError {
    case api(cause: String, response: Any?)
    case captcha(cause: String, response: Any?)
    case otp(cause: String, otpToken: String?, response: Any?)
    case authExpired(kind: String, cause: String, response: Any?)
    case sessionRequired(String)
    case loginRequired
    case http(status: Int, body: String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .api(let cause, _): return "API 오류: \(cause)"
        case .captcha(let cause, _): return "캡챠 필요: \(cause)"
        case .otp(let cause, _, _): return "OTP 필요: \(cause)"
        case .authExpired(let kind, let cause, _): return "인증 만료(\(kind)): \(cause)"
        case .sessionRequired(let msg): return msg
        case .loginRequired: return "로그인이 필요합니다."
        case .http(let status, let body): return "HTTP \(status): \(body.prefix(120))"
        case .message(let msg): return msg
        }
    }
}

enum DCJson {
    /// 앱의 `Jsons.parse`처럼 배열이면 첫 요소, 숫자 키 객체면 첫 값을 꺼냅니다.
    static func first(_ value: Any?) -> [String: Any] {
        var v = value
        if let arr = v as? [Any] { v = arr.first }
        guard let dict = v as? [String: Any] else { return [:] }
        let keys = dict.keys
        if !keys.isEmpty && keys.allSatisfy({ Int($0) != nil }) {
            if let k = keys.compactMap({ Int($0) }).sorted().first,
               let key = keys.first(where: { Int($0) == k }) {
                return first(dict[key])
            }
        }
        return dict
    }

    /// 배열 또는 객체(배열/숫자 키/일반 딕셔너리)를 객체 배열로 바꿉니다.
    static func list(_ value: Any?) -> [[String: Any]] {
        if value == nil || value is NSNull { return [] }
        if let arr = value as? [Any] {
            return arr.compactMap { item in
                if item is NSNull { return nil }
                let obj = first(item)
                return obj.isEmpty ? nil : obj
            }
        }
        if let dict = value as? [String: Any] {
            if dict.isEmpty { return [] }
            let keys: [String]
            if dict.keys.allSatisfy({ Int($0) != nil }) {
                keys = dict.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
            } else {
                keys = dict.keys.sorted()
            }
            return keys.compactMap { key in
                let obj = first(dict[key])
                return obj.isEmpty ? nil : obj
            }
        }
        return []
    }

    static func str(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return "\(value!)"
        }
    }

    static func int(_ value: Any?) -> Int {
        switch value {
        case nil, is NSNull: return 0
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s) ?? 0
        default: return 0
        }
    }

    static func bool(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: return false
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            return t == "true" || t == "1" || t == "y"
        default: return false
        }
    }

    static func isFailure(_ object: [String: Any]) -> Bool {
        guard let result = object["result"] else { return false }
        if let b = result as? Bool { return !b }
        if let n = result as? NSNumber { return n.doubleValue == 0 }
        if result is NSNull { return true }
        let s = "\(result)"
        return ["false", "0", "fail", "n", "N"].contains(s)
    }

    static func isCaptchaCause(_ cause: String) -> Bool {
        cause.range(of: "captcha|보안\\s?코드|자동\\s?입력|코드가\\s?설정된", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func jsonObject(_ data: Data) -> Any? {
        guard !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("(") && text.hasSuffix(")") {
            text = String(text.dropFirst().dropLast())
        }
        guard let d = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }

    static func pretty(_ value: Any?) -> String {
        guard let value else { return "nil" }
        if let s = value as? String { return s }
        if JSONSerialization.isValidJSONObject(value),
           let d = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return "\(value)"
    }
}

/// 앱의 `javaUrlEncode`(URLEncoder.encode, 공백 `+`)와 같은 인코딩입니다.
func dcFormEncode(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._*")
    return value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? value
}

func dcFormBody(_ pairs: [(String, String)]) -> Data {
    Data(pairs.map { "\(dcFormEncode($0.0))=\(dcFormEncode($0.1))" }.joined(separator: "&").utf8)
}

/// 앱처럼 HTML 특수문자를 이스케이프하고 줄바꿈을 `<br>`로 바꿉니다.
func dcTextToHtml(_ text: String) -> String {
    var out = text
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&#39;")
    out = out.replacingOccurrences(of: "  ", with: " &nbsp;")
    out = out.replacingOccurrences(of: "\t", with: String(repeating: "&nbsp;", count: 4))
    out = out.replacingOccurrences(of: "\r\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
    return out
}

/// 본문 블록을 URL 인코딩하되 줄바꿈(`%0A`)은 그대로 둡니다.
func dcEncodeMemo(_ html: String) -> String {
    dcFormEncode(html).replacingOccurrences(of: "%0A", with: "\n")
}
