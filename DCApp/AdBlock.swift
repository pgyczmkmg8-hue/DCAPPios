import Foundation
import WebKit

/// 앱 자체 광고 차단
/// 1) 네트워크: 광고 서버 주소로 가는 요청 자체를 막음 (WKContentRuleList)
/// 2) 화면: 광고 자리(빈 칸)를 숨김 — content.js의 adBlockCSS (cfg.adBlock)
/// 차단할 광고 서버를 늘리려면 아래 domains 목록에 추가
@MainActor
enum AdBlock {
    static let key = "adBlock"
    static var enabled: Bool { Profile.defaults.object(forKey: key) as? Bool ?? true }

    /// 댓글 등록하는 동안 잠시 끔 (설정값은 그대로, 앱을 다시 켜면 풀림)
    private(set) static var paused = false
    private static var active: Bool { enabled && !paused }

    /// 잠시 끄기 / 다시 켜기 — 지금 열린 페이지의 다음 요청부터 적용
    static func setPaused(_ p: Bool, controller: WKUserContentController) {
        guard paused != p else { return }
        paused = p
        apply(to: controller)
    }

    /// 막을 광고 서버 (도메인과 그 하위 주소 모두)
    static let domains = [
        // 구글 광고
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com",
        "adservice.google.com", "adservice.google.co.kr",
        // 해외 광고 네트워크
        "amazon-adsystem.com", "adnxs.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
        "rubiconproject.com", "pubmatic.com", "openx.net", "casalemedia.com", "smartadserver.com",
        // 국내 광고 네트워크
        "dable.io", "mobon.net", "realclick.co.kr", "tenping.kr", "adpnut.com", "adop.cc",
        "display.ad.daum.net", "adcr.naver.com", "siape.veta.naver.com", "ad.about.co.kr",
        // 나무위키 등에서 실제로 나오는 광고 네트워크 (헤더 입찰·광고 동기화 포함)
        "hb.vntsm.com", "vntsm.com", "affec.tv", "ccgateway.net", "3lift.com", "adsrvr.org",
        "fastclick.net", "liadm.com", "id5-sync.com",
        // 네이버 검색 광고(파워링크) 서버
        "ad.search.naver.com", "searchad.naver.com",
        // 디시 자체 광고 서버
        "addc.dcinside.com", "ads.dcinside.com", "ad.dcinside.com",
    ]
    /// 도메인 단위가 아니라 주소 일부로 막을 것
    static let urlPatterns = [
        "^https?://t1\\.daumcdn\\.net/kas/",     // 카카오 애드핏
    ]

    private static let identifier = "DCAppAdBlock-v2"
    private static var compiled: WKContentRuleList?

    private static var rulesJSON: String {
        var rules: [[String: Any]] = []
        for d in domains {
            let escaped = d.replacingOccurrences(of: ".", with: "\\.")
            rules.append(["trigger": ["url-filter": "^https?://([^/]*\\.)?" + escaped + "[:/]"],
                          "action": ["type": "block"]])
        }
        for p in urlPatterns + YouTubeAds.urlPatterns {
            rules.append(["trigger": ["url-filter": p], "action": ["type": "block"]])
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // 나무위키는 디시 댓글 전송 중의 일시 정지와 무관하다. 첫 요청 전에 컴파일까지 기다린다.
    static func prepareNamu(_ controller: WKUserContentController) async {
        guard enabled else { return }
        if compiled == nil {
            do {
                compiled = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: identifier, encodedContentRuleList: rulesJSON)
            } catch {
                print("[AdBlock] 나무위키 규칙 준비 실패: \(error)")
            }
        }
        guard enabled else { return }
        for list in AdFilterStore.shared.ruleLists { controller.add(list) }
        if let compiled { controller.add(compiled) }
    }

    /// 웹뷰에 차단 규칙 적용 (끄면 빼기). 처음 한 번은 규칙을 컴파일함
    static func apply(to controller: WKUserContentController) {
        controller.removeAllContentRuleLists()
        DeferredImages.attach(to: controller)      // 본문 이미지 숨기기(눌러서 불러오기)는 광고 차단과 따로 켜짐
        guard active else { return }
        // 원격 필터(애드가드 디시 필터)의 차단 목록: 캐시가 있고 컴파일이 끝난 조각만 붙임 (기본 규칙과 함께 동작)
        for list in AdFilterStore.shared.ruleLists {
            controller.add(list)
        }
        if let compiled {
            controller.add(compiled)
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier,
                                                                encodedContentRuleList: rulesJSON) { list, error in
            Task { @MainActor in
                if let list {
                    compiled = list
                    if active { controller.add(list) }
                } else if let error {
                    print("[AdBlock] 규칙 컴파일 실패: \(error)")
                }
            }
        }
    }
}
