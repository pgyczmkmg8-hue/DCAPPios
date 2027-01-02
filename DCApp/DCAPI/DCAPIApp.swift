import Foundation

/// dcinside.js `AppApi`(점검/업데이트/공지)입니다. 인증 없이 호출합니다.
extension DCClient {
    /// 서버 점검 여부와 `app_id` 발급용 날짜 토큰입니다. (`GET json2.dcinside.com/json0/app_check_A_rina_one_new.php`)
    func appCheck() async throws -> [String: Any] {
        try await appGet(DCConst.json2Base + "/json0/app_check_A_rina_one_new.php", appId: false).firstObject
    }

    /// 업데이트 안내입니다. (`GET json2.dcinside.com/json0/update_notice_A_rina_one_new.php`)
    func appUpdateNotice() async throws -> [String: Any] {
        try await appGet(DCConst.json2Base + "/json0/update_notice_A_rina_one_new.php", appId: false).firstObject
    }

    /// 앱 공지입니다. (`GET json2.dcinside.com/json0/app_dc_notice_one_new.php`)
    func appNotice() async throws -> [String: Any] {
        try await appGet(DCConst.json2Base + "/json0/app_dc_notice_one_new.php", appId: false).firstObject
    }
}
