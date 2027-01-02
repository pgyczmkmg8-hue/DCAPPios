import Foundation
import CryptoKit

/// 기기 인증(`client_token`, `app_id`)을 담당합니다.
/// 흐름: Google checkin → Firebase Installation → GCM register3 → app_check 날짜 토큰 → mobile_app_verification(`app_id`).
@MainActor
final class DCAuth {
    private let http: DCHttp
    private(set) var credentials: DCCredentials

    private var pendingClientToken: Task<String, Error>?
    private var pendingAppId: Task<String, Error>?

    var onCredentialsChanged: ((DCCredentials) -> Void)?

    init(http: DCHttp, credentials: DCCredentials) {
        self.http = http
        self.credentials = credentials
    }

    private func save() {
        onCredentialsChanged?(credentials)
    }

    /// `app_id`를 돌려줍니다. 없거나 11시간이 지났으면 새로 발급합니다.
    func appId() async throws -> String {
        if let value = credentials.appId, let issuedAt = credentials.appIdIssuedAt,
           Date().timeIntervalSince(issuedAt) < DCConst.appIdTTL {
            return value
        }
        if let pending = pendingAppId { return try await pending.value }
        let task = Task { try await self.issueAppId() }
        pendingAppId = task
        defer { pendingAppId = nil }
        return try await task.value
    }

    /// 캐시된 `app_id`를 버리고 다시 발급합니다. 갓 발급한 것이면 반영될 때까지 기다렸다가 그대로 돌려줍니다.
    func refreshAppId() async throws -> String {
        let age = credentials.appIdIssuedAt.map { Date().timeIntervalSince($0) } ?? .infinity
        if let value = credentials.appId, age < DCConst.appIdSettle {
            let wait = DCConst.appIdSettle - age
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            return value
        }
        credentials.appId = nil
        credentials.appIdIssuedAt = nil
        save()
        return try await appId()
    }

    /// 디버그용 강제 재발급입니다.
    func forceNewAppId() async throws -> String {
        credentials.appId = nil
        credentials.appIdIssuedAt = nil
        save()
        return try await appId()
    }

    /// checkin → Firebase → GCM으로 `client_token`을 발급하거나 캐시를 돌려줍니다.
    func ensureClientToken() async throws -> String {
        if !credentials.clientToken.isEmpty { return credentials.clientToken }
        if let pending = pendingClientToken { return try await pending.value }
        let task = Task { try await self.issueClientToken() }
        pendingClientToken = task
        defer { pendingClientToken = nil }
        return try await task.value
    }

    func reset() {
        credentials = DCCredentials()
        save()
    }

    /// 새 `app_id`가 글쓰기 호스트에 반영될 때까지 잠깐 기다립니다.
    func waitForWriteSettle() async {
        guard let issued = credentials.appIdIssuedAt else { return }
        let remaining = DCConst.appIdSettle - Date().timeIntervalSince(issued)
        if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
    }

    // MARK: - app_id

    private func issueAppId() async throws -> String {
        async let token = ensureClientToken()
        async let valueToken = valueToken()
        let (clientToken, value) = try await (token, valueToken)
        let response = try await http.request(
            "POST",
            DCConst.signBase + "/auth/mobile_app_verification",
            fields: [
                ("value_token", value),
                ("signature", DCConst.signature),
                ("pkg", DCConst.pkg),
                ("vCode", DCConst.vCode),
                ("vName", DCConst.vName),
                ("client_token", clientToken)
            ],
            appId: false,
            raw: true
        )
        let appId = DCJson.str(response.firstObject["app_id"])
        guard !appId.isEmpty else {
            throw DCError.message("app_id 발급 실패: \(DCJson.pretty(response.json))")
        }
        credentials.appId = appId
        credentials.appIdIssuedAt = Date()
        save()
        return appId
    }

    /// `SHA-256("dcArdchk_" + app_check.date)`입니다.
    private func valueToken() async throws -> String {
        let response = try await http.request(
            "GET",
            DCConst.json2Base + "/json0/app_check_A_rina_new.php",
            appId: false,
            raw: true
        )
        let check = DCJson.first(response.json)
        let date = DCJson.str(check["date"])
        guard !date.isEmpty else { throw DCError.message("app_check 응답에 date가 없습니다.") }
        let digest = SHA256.hash(data: Data("dcArdchk_\(date)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - client_token

    private func issueClientToken() async throws -> String {
        async let checkinTask = androidCheckin()
        async let firebaseTask = firebaseInstallation()
        let checkin = try await checkinTask
        let firebase = try await firebaseTask
        credentials.androidId = String(checkin.androidId)
        credentials.securityToken = String(checkin.securityToken)
        credentials.fid = firebase.fid
        credentials.refreshToken = firebase.refreshToken
        save()

        let token = try await register(
            installationAuthToken: firebase.authToken,
            extra: [
                ("X-subtype", DCConst.fbSender),
                ("sender", DCConst.fbSender),
                ("X-scope", "*")
            ]
        )
        credentials.clientToken = token
        save()

        // 앱이 구독하는 토픽입니다. 토큰 사용과는 무관하므로 기다리지 않고 실패는 무시합니다.
        for topic in ["/topics/DcRefreshRemoteConfig", "/topics/DcShowNoticeMessage"] {
            Task {
                _ = try? await self.register(
                    installationAuthToken: firebase.authToken,
                    extra: [
                        ("X-gcm.topic", topic),
                        ("X-subtype", token),
                        ("sender", token),
                        ("X-scope", topic)
                    ]
                )
            }
        }
        return token
    }

    private func androidCheckin() async throws -> DCCheckin.Credentials {
        let (data, http) = try await http.fetch(
            "https://android.clients.google.com/checkin",
            method: "POST",
            headers: [("Content-Type", "application/x-protobuf")],
            body: DCCheckin.createRequest()
        )
        guard (200..<300).contains(http.statusCode) else {
            throw DCError.http(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        return try DCCheckin.parseResponse(data)
    }

    private func firebaseInstallation() async throws -> (fid: String, refreshToken: String, authToken: String) {
        var payload: [String: Any] = [
            "appId": DCConst.fbAppId,
            "authVersion": "FIS_v2",
            "sdkVersion": DCConst.fbInstallationsSdk
        ]
        if !credentials.fid.isEmpty { payload["fid"] = credentials.fid }
        if !credentials.refreshToken.isEmpty { payload["refreshToken"] = credentials.refreshToken }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let (data, http) = try await http.fetch(
            "https://firebaseinstallations.googleapis.com/v1/projects/\(DCConst.fbProject)/installations",
            method: "POST",
            headers: [
                ("Content-Type", "application/json"),
                ("X-Android-Package", DCConst.pkg),
                ("X-Android-Cert", DCConst.fbCert),
                ("x-firebase-client", DCConst.fbClient),
                ("x-goog-api-key", DCConst.fbApiKey),
                ("User-Agent", DCConst.dalvikUA)
            ],
            body: body
        )
        guard (200..<300).contains(http.statusCode) else {
            throw DCError.http(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fid = json["fid"] as? String,
              let refreshToken = json["refreshToken"] as? String,
              let auth = json["authToken"] as? [String: Any],
              let token = auth["token"] as? String else {
            throw DCError.message("Firebase Installation 실패: \(String(decoding: data, as: UTF8.self))")
        }
        return (fid, refreshToken, token)
    }

    private func register(installationAuthToken: String, extra: [(String, String)]) async throws -> String {
        guard let androidId = UInt64(credentials.androidId), let securityToken = UInt64(credentials.securityToken) else {
            throw DCError.message("checkin 정보가 없습니다.")
        }
        let standard: [(String, String)] = [
            ("X-app_ver", DCConst.vCode),
            ("X-osv", DCConst.fbOsVersion),
            ("X-cliv", "fcm-24.0.2"),
            ("X-gmsv", DCConst.gmsVersion),
            ("X-appid", credentials.fid),
            ("X-Goog-Firebase-Installations-Auth", installationAuthToken),
            ("X-gmp_app_id", DCConst.fbAppId),
            ("X-firebase-app-name-hash", DCConst.fbAppNameHash),
            ("X-app_ver_name", DCConst.vName),
            ("app", DCConst.pkg),
            ("device", String(androidId)),
            ("app_ver", DCConst.vCode),
            ("info", DCConst.fbInfo),
            ("gcm_ver", DCConst.gmsVersion),
            ("plat", "0"),
            ("cert", DCConst.fbCert),
            ("target_ver", DCConst.fbTargetSdk)
        ]
        let extraKeys = Set(extra.map(\.0))
        let pairs = extra + standard.filter { !extraKeys.contains($0.0) }
        let (data, http) = try await http.fetch(
            "https://android.apis.google.com/c2dm/register3",
            method: "POST",
            headers: [
                ("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8"),
                ("Authorization", "AidLogin \(androidId):\(securityToken)"),
                ("app", DCConst.pkg),
                ("gcm_ver", DCConst.gmsVersion),
                ("app_ver", DCConst.vCode),
                ("User-Agent", DCConst.gmsUA)
            ],
            body: dcFormBody(pairs)
        )
        let text = String(decoding: data, as: UTF8.self)
        let token = text.split(separator: "&").compactMap { part -> String? in
            let pieces = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2, pieces[0] == "token" else { return nil }
            return String(pieces[1])
        }.first
        guard let token, !token.isEmpty, (200..<300).contains(http.statusCode) else {
            throw DCError.message("GCM 등록 실패: \(text.prefix(200))")
        }
        return token
    }
}
