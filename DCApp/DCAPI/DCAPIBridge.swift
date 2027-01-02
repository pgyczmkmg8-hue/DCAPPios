import Foundation
import Combine

/// 실제 앱 흐름(글쓰기·댓글·알림)과 테스트 화면이 함께 쓰는 공식 앱 API 다리입니다.
@MainActor
final class DCAPIBridge {
    static let shared = DCAPIBridge()

    let client = DCClient()
    private(set) var logs: [String] = []
    private(set) var lastLoginError: String?
    let logSubject = PassthroughSubject<String, Never>()
    private var bag = Set<AnyCancellable>()
    private var syncRunning = false
    private var syncNeeded = false

    private init() {
        client.onLog = { [weak self] line in self?.append(line) }
        // 기존 앱의 로그인/로그아웃/계정 전환에 맞춰 API 세션도 동기화합니다.
        NotificationCenter.default.publisher(for: DC.credentialsChanged)
            .merge(with: NotificationCenter.default.publisher(for: DC.sessionChanged))
            .sink { [weak self] _ in
                Task { @MainActor in await self?.syncWithWebAccount() }
            }
            .store(in: &bag)
        Task { @MainActor [weak self] in await self?.syncWithWebAccount() }
    }

    /// 기존 앱의 웹 로그인 상태(CredentialStore.currentAccountID)에 맞춰 API 세션을 로그인/로그아웃합니다.
    func syncWithWebAccount() async {
        syncNeeded = true
        if syncRunning { return }
        syncRunning = true
        defer { syncRunning = false }
        while syncNeeded {
            syncNeeded = false
            await performSync()
        }
    }

    private func performSync() async {
        if let id = CredentialStore.currentAccountID {
            guard let cred = CredentialStore.all().first(where: { $0.id == id }) else {
                if client.session != nil {
                    client.logout()
                    log("웹 로그인 계정(\(id))의 저장된 비밀번호가 없어 API 세션을 해제했어요")
                }
                lastLoginError = "저장된 계정 비밀번호가 없어 API 로그인을 할 수 없어요"
                return
            }
            if let s = client.session, s.kind == .login, s.id == cred.id, s.password == cred.password,
               let uid = s.userId, !uid.isEmpty {
                lastLoginError = nil
                return
            }
            if client.session != nil { client.logout() }
            log("웹 로그인 감지 → API 로그인 시도: \(cred.id)")
            do {
                let session = try await client.login(id: cred.id, password: cred.password)
                lastLoginError = nil
                log("API 세션 동기화 완료: \(session.summary)")
            } catch {
                let desc = Self.loginErrorText(error)
                lastLoginError = desc
                log("API 세션 동기화 실패(\(cred.id)): \(desc)")
            }
        } else {
            if client.session != nil {
                client.logout()
                log("웹 로그아웃 감지 → API 세션 해제")
            }
            lastLoginError = nil
        }
    }

    private static func loginErrorText(_ error: Error) -> String {
        if let e = error as? DCError {
            switch e {
            case .otp: return "로그인에 OTP 2차 인증이 필요해요 (설정 → 베타 테스트 → 로그인/유동닉에서 OTP로 로그인)"
            case .captcha(let cause, _): return "로그인 캡챠가 필요해요: \(cause) (로그인/유동닉 화면에서 캡챠로 로그인)"
            default: return (e as? LocalizedError)?.errorDescription ?? "\(e)"
            }
        }
        return error.localizedDescription
    }

    func log(_ line: String) {
        append(line)
    }

    private func append(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamped = "[\(formatter.string(from: Date()))] \(line)"
        logs.append(stamped)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        logSubject.send(stamped)
    }

    func clearLogs() {
        logs.removeAll()
    }

    /// 현재 웹 로그인 계정(CredentialStore)으로 앱 API 로그인 세션을 확보합니다. 실패하면 nil → 호출 쪽은 기존 웹 경로로.
    func ensureLoginSession() async -> DCAPISession? {
        guard let id = CredentialStore.currentAccountID,
              let cred = CredentialStore.all().first(where: { $0.id == id }) else {
            lastLoginError = "베타 앱에서 디시 계정으로 로그인하지 않았어요"
            log("API 로그인 불가: 웹 로그인 계정 없음")
            return nil
        }
        if let s = client.session, s.kind == .login, s.id == cred.id, s.password == cred.password,
           let uid = s.userId, !uid.isEmpty {
            lastLoginError = nil
            return s
        }
        do {
            let s = try await client.login(id: cred.id, password: cred.password)
            lastLoginError = nil
            log("API 로그인 성공: \(cred.id)")
            return s
        } catch {
            let desc = Self.loginErrorText(error)
            lastLoginError = desc
            log("API 로그인 실패(\(cred.id)): \(desc)")
            return nil
        }
    }

    // MARK: - 댓글

    private func commentFailure(_ cause: String) -> CommentSendResult {
        let object: [String: Any] = ["result": false, "cause": cause]
        let text = (try? JSONSerialization.data(withJSONObject: object))
            .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"result":false}"#
        return CommentSendResult(status: 200, text: text, contentType: "application/json")
    }

    /// 웹 댓글 양식 본문(application/x-www-form-urlencoded)을 공식 앱 API로 보냅니다. (베타: API 전용)
    func commentResult(page: URL, payload: String) async -> CommentSendResult {
        guard let postKey = PostKey.from(page),
              let slash = postKey.firstIndex(of: "/"),
              let no = Int(postKey[postKey.index(after: slash)...]) else {
            return commentFailure("댓글 API: 글 주소를 읽지 못했어요")
        }
        let gallery = String(postKey[..<slash])
        let web = Self.parseForm(payload)
        let mode = (web["mode"]?.isEmpty == false) ? web["mode"]! : "com_write"
        let memo = web["comment_memo"] ?? ""
        let hasDccon = web.keys.contains { $0 == "detail_idx" || $0.hasPrefix("detail_idx[") }
        guard !memo.isEmpty || hasDccon else { return commentFailure("댓글 API: 댓글 내용이 비어 있어요") }
        let nick = web["comment_nick"] ?? ""
        let pw = web["comment_pw"] ?? ""
        let isAnon = !nick.isEmpty || !pw.isEmpty

        var fields: [(String, String)] = [
            ("id", gallery),
            ("no", String(no)),
            ("board_id", ""),
            ("best_chk", web["best_chk"]?.isEmpty == false ? web["best_chk"]! : "N"),
            ("best_comno", web["best_comno"]?.isEmpty == false ? web["best_comno"]! : "0"),
            ("mode", mode)
        ]
        if let v = web["best_comid"], !v.isEmpty { fields.append(("best_comid", v)) }
        if mode != "com_modify" { fields.append(("reple_id", web["reple_id"] ?? "")) }
        if let v = web["comment_no"], !v.isEmpty { fields.append(("comment_no", v)) }

        if isAnon {
            fields.append(("comment_nick", nick))
            fields.append(("comment_pw", pw))
        } else {
            guard let session = await ensureLoginSession(), let uid = session.userId, !uid.isEmpty else {
                return commentFailure("댓글 API 로그인 실패: \(lastLoginError ?? "베타 앱에서 계정으로 로그인하세요")")
            }
            fields.append(("user_id", uid))
        }

        do {
            let token = try await client.auth.ensureClientToken()
            fields.append(("client_token", token))
            fields.append(("use_gall_nickname", web["use_gall_nickname"] ?? "0"))
            fields.append(("use_bigdccon", web["use_bigdccon"] ?? "0"))
            for key in ["txtcon_bcolor", "txtcon_fcolor", "adult_code"] {
                if let v = web[key], !v.isEmpty { fields.append((key, v)) }
            }
            fields.append(("comment_memo", memo))
            for (key, value) in web where key == "detail_idx" || key.hasPrefix("detail_idx[") {
                fields.append((key, value))
            }
            let response = try await client.http.request("POST", DCConst.appBase + "/api/comment_ok.php", fields: fields)
            var object = response.firstObject
            if object["result"] == nil { object["result"] = true }
            let text = (try? JSONSerialization.data(withJSONObject: object))
                .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"result":true}"#
            log("댓글 API 성공 \(gallery)/\(no) mode=\(mode)")
            return CommentSendResult(status: 200, text: text, contentType: "application/json")
        } catch let error as DCError {
            let desc = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            log("댓글 API 실패 \(gallery)/\(no): \(desc)")
            switch error {
            case .api(let cause, _), .captcha(let cause, _):
                return commentFailure(cause)
            case .otp(let cause, _, _):
                return commentFailure("로그인 OTP 필요: \(cause)")
            default:
                return commentFailure("댓글 API 오류: \(desc)")
            }
        } catch {
            log("댓글 API 오류: \(error.localizedDescription)")
            return commentFailure("댓글 API 오류: \(error.localizedDescription)")
        }
    }

    // MARK: - 알림

    func fetchAlarmMessages(type: String) async -> [[String: Any]]? {
        guard await ensureLoginSession() != nil else { return nil }
        do {
            let items = try await client.alarmMessages(type: type, page: 1)
            log("알림 API \(type): \(items.count)개")
            return items
        } catch {
            log("알림 API 실패: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
            return nil
        }
    }

    static func parseForm(_ body: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in body.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(parts[0]).replacingOccurrences(of: "+", with: " ")
            let rawValue = parts.count > 1 ? String(parts[1]).replacingOccurrences(of: "+", with: " ") : ""
            guard let key = rawKey.removingPercentEncoding, let value = rawValue.removingPercentEncoding else { continue }
            out[key] = value
        }
        return out
    }
}
