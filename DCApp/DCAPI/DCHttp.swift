import Foundation

/// dcinside.js `DeviceCredentials`와 같은 저장용 기기 인증 정보입니다.
struct DCCredentials: Codable, Equatable {
    var androidId: String = ""
    var securityToken: String = ""
    var fid: String = ""
    var refreshToken: String = ""
    var clientToken: String = ""
    var appId: String?
    var appIdIssuedAt: Date?
}

struct DCFilePart {
    let field: String
    let filename: String
    let mimeType: String
    let data: Data
}

struct DCHttpResponse {
    let status: Int
    let text: String
    let json: Any?

    /// 매개변수가 필요 없는 응답 확인용입니다.
    var firstObject: [String: Any] { DCJson.first(json) }
}

@MainActor
final class DCHttp {
    var appIdProvider: (() async throws -> String)?
    var appIdRefresher: (() async throws -> String)?
    var reloginProvider: (() async -> Bool)?
    var writeIdSettle: (() async -> Void)?
    var logger: ((String) -> Void)?

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        session = URLSession(configuration: config)
    }

    /// dcinside.js `Http.fetch`와 같습니다(기본 헤더만 붙이고 인증 주입·재시도는 하지 않음).
    func fetch(_ url: String, method: String = "GET", headers: [(String, String)] = [], body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        guard let parsed = URL(string: url) else { throw DCError.message("잘못된 주소: \(url)") }
        var request = URLRequest(url: parsed)
        request.httpMethod = method
        request.setValue(DCConst.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(DCConst.referer, forHTTPHeaderField: "Referer")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw DCError.message("HTTP 응답이 아닙니다.")
            }
            return (data, http)
        } catch let error as DCError {
            throw error
        } catch {
            throw DCError.message("네트워크 오류: \(error.localizedDescription)")
        }
    }

    /// dcinside.js `Http.send`와 같습니다: app_id 주입, 폼/multipart 인코딩, 만료 재시도, 실패 판정.
    func request(
        _ method: String,
        _ url: String,
        query: [(String, String)] = [],
        fields: [(String, String)] = [],
        files: [DCFilePart] = [],
        headers: [(String, String)] = [],
        appId: Bool? = nil,
        raw: Bool = false,
        retried: Bool = false
    ) async throws -> DCHttpResponse {
        let isGet = method == "GET"
        guard let target = URL(string: url) else { throw DCError.message("잘못된 주소: \(url)") }
        let injectAppId = appId ?? DCConst.appIdHosts.contains(target.host ?? "")
        var allFields = fields
        var allQuery = query
        if injectAppId, let provider = appIdProvider {
            if isGet {
                if !query.contains(where: { $0.0 == "app_id" }) { allQuery.append(("app_id", try await provider())) }
            } else {
                if !fields.contains(where: { $0.0 == "app_id" }) {
                    allFields.append(("app_id", try await provider()))
                }
                if target.host == DCConst.uploadHost || target.path == "/api/comment_ok.php" {
                    await writeIdSettle?()
                }
            }
        }

        let requestURL = url
        var body: Data?
        var requestHeaders = headers
        let response: (Data, HTTPURLResponse)
        if isGet {
            let base = buildGetURL(target: target, params: allQuery)
            response = try await fetch(base, method: "GET", headers: requestHeaders)
        } else {
            let hasFiles = !files.isEmpty || target.host == DCConst.uploadHost
            if hasFiles {
                let boundary = "----DCAppBeta\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                body = buildMultipart(boundary: boundary, fields: allFields, files: files)
                requestHeaders.append(("Content-Type", "multipart/form-data; boundary=\(boundary)"))
            } else {
                body = dcFormBody(allFields)
                requestHeaders.append(("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8"))
            }
            response = try await fetch(requestURL, method: "POST", headers: requestHeaders, body: body)
        }

        let (data, http) = response
        let text = String(decoding: data, as: UTF8.self)
        let parsed = DCJson.jsonObject(data)
        if parsed == nil {
            if !(200..<300).contains(http.statusCode) {
                log("⚠️ \(http.statusCode) \(method) \(shortURL(url)) \(shorten(text))")
                throw DCError.http(status: http.statusCode, body: text)
            }
            return DCHttpResponse(status: http.statusCode, text: text, json: nil)
        }

        let first = DCJson.first(parsed)
        let cause = DCJson.str(first["cause"])
        let refreshJoin = DCJson.bool(first["refresh_join"])
        let expired: String? = (cause == "certification" || refreshJoin) ? "appId"
            : (cause == "certification_login" ? "login" : nil)
        if let expired {
            if retried {
                log("⚠️ 인증 만료(\(expired)): \(cause) \(shorten(text))")
                throw DCError.authExpired(kind: expired, cause: cause, response: parsed)
            }
            if expired == "appId" {
                _ = try await appIdRefresher?()
            } else if !(await reloginProvider?() ?? false) {
                throw DCError.authExpired(kind: "login", cause: cause, response: parsed)
            }
            log("↻ \(expired) 만료 → 재시도 \(url)")
            return try await request(method, url, query: query, fields: fields, files: files, headers: headers, appId: appId, raw: raw, retried: true)
        }

        if !raw && DCJson.isFailure(first) {
            let message = cause.isEmpty ? DCJson.str(first["msg"]) : cause
            log("⚠️ \(http.statusCode) \(method) \(shortURL(requestURL)) \(shorten(text))")
            if DCJson.isCaptchaCause(message) {
                throw DCError.captcha(cause: message, response: parsed)
            }
            throw DCError.api(cause: message.isEmpty ? "요청에 실패했습니다." : message, response: parsed)
        }
        if !(200..<300).contains(http.statusCode) {
            log("⚠️ \(http.statusCode) \(method) \(shortURL(requestURL)) \(shorten(text))")
            throw DCError.http(status: http.statusCode, body: text)
        }
        log("\(http.statusCode) \(method) \(shortURL(requestURL)) \(shorten(text))")
        return DCHttpResponse(status: http.statusCode, text: text, json: parsed)
    }

    private func buildGetURL(target: URL, params: [(String, String)]) -> String {
        var url = target.absoluteString
        if !params.isEmpty {
            url += "?" + params.map { "\(dcFormEncode($0.0))=\(dcFormEncode($0.1))" }.joined(separator: "&")
        }
        guard target.host == DCConst.appHost, DCConst.redirectedPaths.contains(target.path) else {
            return url
        }
        let hash = Data(url.utf8).base64EncodedString()
        return DCConst.appBase + "/api/redirect.php?hash=" + dcFormEncode(hash)
    }

    private func buildMultipart(boundary: String, fields: [(String, String)], files: [DCFilePart]) -> Data {
        var body = Data()
        func append(_ string: String) {
            body.append(contentsOf: Array(string.utf8))
        }
        for (key, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n")
            append("\(value)\r\n")
        }
        for file in files {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(file.field)\"; filename=\"\(file.filename)\"\r\n")
            append("Content-Type: \(file.mimeType)\r\n\r\n")
            body.append(file.data)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        return body
    }

    private func shortURL(_ url: String) -> String {
        url.replacingOccurrences(of: "https://", with: "")
    }

    private func shorten(_ text: String) -> String {
        text.count > 400 ? String(text.prefix(400)) + "…" : text
    }

    private func log(_ line: String) {
        logger?(line)
    }
}
