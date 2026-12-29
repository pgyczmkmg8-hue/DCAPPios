import SwiftUI
import WebKit
import Combine

// MARK: - 나무위키 시트 (WKWebView)
//
// 나무위키 검색 결과를 앱 안의 WKWebView 시트로 연다 (SFSafariViewController는 스크립트를 넣을 수 없어서 쓰지 않음).
// 광고차단이 켜져 있으면 기존 차단 규칙(AdBlock + 원격 필터)을 붙이고, NamuLink 스크립트를 페이지 시작 전에 주입한다.
// 완료를 누르면 시트만 닫히고 보던 디시 화면은 그대로 남는다.

/// NamuLink 유저스크립트 준비: 로컬 캐시를 먼저 쓰고, 캐시가 없을 때만 짧게 받아 본다 (백그라운드 갱신은 AdFilterUpdater가 함)
nonisolated enum NamuLinkScript {
    /// 캐시가 유효하면 주입용 소스
    static func cachedSource() -> String? {
        guard let url = AdRemote.cacheFile("NamuLink.user.js"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              AdRemote.isValidNamuLink(text) else { return nil }
        return wrap(text)
    }

    /// 캐시가 없으면 4초 안에 받아 보고 저장. 실패하면 nil (나무위키는 스크립트 없이 열림)
    static func fetchIfNeeded() async -> String? {
        if let source = cachedSource() { return source }
        guard let data = await AdRemoteFetch.get(AdRemote.namuLinkURL, timeout: 4),
              let text = String(data: data, encoding: .utf8),
              AdRemote.isValidNamuLink(text) else { return nil }
        if let url = AdRemote.cacheFile("NamuLink.user.js") { try? data.write(to: url, options: .atomic) }
        return wrap(text)
    }

    /// 나무위키 페이지(namu.wiki)에서만 실행되게 감싸고, 유저스크립트의 unsafeWindow를 페이지 window로 맞춤
    static func wrap(_ body: String) -> String {
        // NamuLink 21.1.2 (MPL-2.0): 판정 결과마다 1초 반복 타이머를 만드는 두 곳만
        // 즉시 적용으로 바꾼다. 캐시·사이트 전역 타이머는 수정하지 않는다.
        let timer = #"[a-zA-Z_$][\w$]*\.setInterval\(\(\)=>\{([\w$]+)\.forEach\(([\w$]+)=>\2\.style\.setProperty\(\"display\",\"none\"\)\)\},1e3\)"#
        var script = body
        if body.range(of: #"@version\s+21\.1\.2\s"#, options: .regularExpression) != nil,
           let pattern = try? NSRegularExpression(pattern: timer) {
            let range = NSRange(body.startIndex..., in: body)
            if pattern.numberOfMatches(in: body, range: range) == 2 {
                script = pattern.stringByReplacingMatches(in: body, range: range, withTemplate: "$1.forEach(dcappHidePowerLink)")
                // DOMContentLoaded 전에 이미 그려진 광고도 다음 변경을 기다리지 않고 검사한다.
                script = script.replacingOccurrences(
                    of: ##"new MutationObserver(n=>se($,e)).observe(document.querySelector("#app"),"##,
                    with: ##"se($,e);new MutationObserver(n=>se($,e)).observe(document.querySelector("#app")||document.body,"##)
            }
        }
        return #"""
(function () {
  if (location.hostname !== 'namu.wiki') return;
  var unsafeWindow = window;
  function dcappHidePowerLink(el) {
    if (!el || !el.isConnected || el.matches('html,body,#app,#root,main,article')) return;
    var keep = 'nav,header,footer,form,search,[role="search"],[role="navigation"],[role="searchbox"],[role="listbox"],[contenteditable],#toc,.wiki-macro-toc,.wiki-heading,.wiki-paragraph,.wiki-table';
    var content = 'main,article,h1,h2,h3,h4,h5,h6,input,textarea,select,button,video,picture,table,img:not([src]),img[src*="namu.wiki"],img[data-src*="namu.wiki"]';
    if (el.closest(keep) || el.matches(content + ',img,iframe') || el.querySelector(keep + ',' + content)) return;
    if (!el.hasAttribute('data-dcapp-powerlink')) el.setAttribute('data-dcapp-powerlink', '');
  }
"""# + "\n" + script + "\n})();\n"
    }
}

/// 나무위키 화면 광고 숨기기 (네트워크 차단 뒤에 남는 광고 칸·광고 프레임을 가림).
/// 광고 주소나 전용 슬롯이 확인될 때만 접는다. SPA에서 같은 칸을 재사용하면 다시 표시한다.
@MainActor
enum NamuAdCosmetic {
    static let source = #"""
(function () {
  if (!/(^|\.)namu\.wiki$/.test(location.hostname)) return;
  var hosts = new Set('__DCAPP_AD_DOMAINS__'.split(' '));
  var slot = 'ins.adsbygoogle,[id^="google_ads_"],[id^="aswift_"],[id^="div-gpt-ad"],[data-google-query-id],[data-ad-slot],[data-ad-client],ins.kakao_ad_area';
  var named = '.ad,.ads,.adslot,.ad-slot,.ad-container,.advertisement,[id^="ad-slot"],[id^="ad_banner"],[id^="ad-container"],[id^="adslot"]';
  var protectedUI = 'main,article,nav,header,footer,form,search,[role="search"],[role="navigation"],[role="searchbox"],[role="listbox"],[contenteditable],h1,h2,h3,h4,h5,h6,#toc,.wiki-macro-toc,.wiki-heading,.wiki-paragraph,.wiki-table';
  // 슬롯은 HTML 파싱과 동시에 숨긴다. 나중에 일반 콘텐츠가 채워지면 선택자가 자동 해제된다.
  var keep = protectedUI + ',input,textarea,select,button,video,picture,table,img:not([src]),img[src*="namu.wiki"],img[data-src*="namu.wiki"]';
  var css = document.createElement('style');
  css.textContent = ':is(' + slot + ',[data-dcapp-powerlink]):not(:is(' + keep + ')):not(:has(' + keep + ')),'
    + ':is(div,section,aside,ins):is(' + named + '):empty:not(:is(' + protectedUI + ',[role],[data-src],[style*="background" i]))'
    + '{display:none!important}';
  function installStyle() {
    if (document.documentElement && !css.isConnected) (document.head || document.documentElement).appendChild(css);
  }
  installStyle();
  var hidden = new Map();
  function adURL(src) {
    if (!src) return false;
    try {
      var host = new URL(src, location.href).hostname;
      while (host) {
        if (hosts.has(host)) return true;
        var dot = host.indexOf('.');
        if (dot < 0) break;
        host = host.slice(dot + 1);
      }
    } catch (_) {}
    return false;
  }
  function sweep() {
    if (!document.body) return;
    var next = new Set();
    // 백그라운드 그림·빈 링크·지연 로딩 이미지·검색 UI도 일반 콘텐츠로 취급한다.
    function vacant(box) {
      if (box.matches(protectedUI) || box.matches('[role],[style*="background" i],[data-src]')) return false;
      for (var n = box.firstChild; n; n = n.nextSibling) {
        if (n.nodeType === 3 && n.nodeValue.trim()) return false;
        if (n.nodeType === 1 && !next.has(n) && !n.matches('script,style,template,noscript')) return false;
      }
      return true;
    }
    document.querySelectorAll(slot + ',[data-dcapp-powerlink],iframe,img[src],img[data-src],a[href*="adcr.naver.com"]').forEach(function (el) {
      if (el.matches(slot) || el.hasAttribute('data-dcapp-powerlink')) {
        if (el.matches(keep) || el.querySelector(keep)) {
          el.removeAttribute('data-dcapp-powerlink');
          return;
        }
      } else if (el.tagName === 'A') {
        if (!adURL(el.getAttribute('href')) || el.closest(protectedUI + ',table')) return;
      } else if (!adURL(el.getAttribute('src')) && !adURL(el.getAttribute('data-src'))) return;
      next.add(el);
    });
    document.querySelectorAll(named).forEach(function (box) {
      if (box.matches('div,aside,section,ins') && vacant(box)) next.add(box);
    });
    // 아래에서 위로 광고만 남은 래퍼를 접는다. 문구만 같은 본문이나 표는 유지한다.
    next.forEach(function (el) {
      var p = el.parentElement;
      if (!p || !p.matches('div,aside,section,ins,span') || p.matches(protectedUI) || p.id === 'app' || p.id === 'root') return;
      var label = Array.from(p.children).find(function (c) {
        return c.matches('span,b,strong,em,small,p,div,label') && !c.children.length &&
          /^\s*(파워링크|power\s?link|광고|advertisement)\s*$/i.test(c.textContent);
      });
      if (label && !next.has(label)) {
        next.add(label);
        if (!vacant(p)) next.delete(label);
      }
      if (vacant(p)) next.add(p);
    });
    // 인라인 스타일 전체를 덮어쓰지 않고 직접 변경한 display만 복구한다.
    hidden.forEach(function (old, el) {
      if (next.has(el)) return;
      if (el.style.display === 'none' && el.style.getPropertyPriority('display') === 'important')
        el.style.setProperty('display', old.value, old.priority);
      hidden.delete(el);
    });
    next.forEach(function (el) {
      if (hidden.has(el) && el.style.display === 'none' && el.style.getPropertyPriority('display') === 'important') return;
      hidden.set(el, { value: el.style.display, priority: el.style.getPropertyPriority('display') });
      el.style.setProperty('display', 'none', 'important');
    });
  }
  var queued = false;
  function queueSweep() {
    if (queued) return;
    installStyle();
    queued = true;
    // 같은 프레임의 변경을 모으되 다음 페인트 전에 처리한다.
    requestAnimationFrame(function () { queued = false; sweep(); });
  }
  new MutationObserver(function (changes) {
    if (changes.some(function (c) {
      return c.attributeName !== 'style' || (hidden.has(c.target) && c.target.style.display !== 'none');
    })) queueSweep();
  }).observe(document, {
    childList: true, subtree: true, characterData: true, attributes: true,
    attributeFilter: ['style','src','data-src','href','id','class','data-ad-slot','data-ad-client','data-google-query-id','data-dcapp-powerlink']
  });
  document.addEventListener('DOMContentLoaded', sweep);
  window.addEventListener('pageshow', queueSweep);
  sweep();
})();
"""#.replacingOccurrences(of: "__DCAPP_AD_DOMAINS__", with: AdBlock.domains.joined(separator: " "))
}

/// 나무위키 시트 하나를 담는 모델 (웹뷰·탐색 상태). 시트를 열 때마다 새로 만듦
@MainActor
final class NamuWebModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    let startURL: URL
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var title = "나무위키"
    @Published private(set) var isLoading = true
    private var started = false
    private var cancellables = Set<AnyCancellable>()

    init(url: URL) {
        startURL = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.publisher(for: \.canGoBack).receive(on: DispatchQueue.main).assign(to: &$canGoBack)
        webView.publisher(for: \.canGoForward).receive(on: DispatchQueue.main).assign(to: &$canGoForward)
        webView.publisher(for: \.title)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                guard let t, !t.isEmpty else { return }
                self?.title = t
            }
            .store(in: &cancellables)
    }

    /// 광고차단이 켜져 있으면 차단 규칙과 NamuLink를 붙인 뒤 페이지를 연다 (스크립트는 페이지가 시작되기 전에 붙어 있어야 함)
    func start() {
        guard !started else { return }
        started = true
        guard AdBlock.enabled else {
            webView.load(URLRequest(url: startURL))
            return
        }
        let controller = webView.configuration.userContentController
        YouTubeAds.install(to: controller)      // 문서 안의 유튜브 영상
        controller.addUserScript(WKUserScript(source: NamuAdCosmetic.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        Task { @MainActor in
            async let link = NamuLinkScript.fetchIfNeeded()
            await AdBlock.prepareNamu(controller)
            if let source = await link {
                controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            self.webView.load(URLRequest(url: self.startURL))
        }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    /// 지금 보던 주소를 기본 브라우저(Safari)로
    func openInSafari() {
        UIApplication.shared.open(webView.url ?? startURL)
    }

    static func isNamuHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "namu.wiki" || host.hasSuffix(".namu.wiki")
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // 안쪽 프레임(광고 칸 등)은 그대로 둠
        if navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            if Self.isNamuHost(url) {
                decisionHandler(.allow)
            } else {
                UIApplication.shared.open(url)      // 나무위키 밖 주소는 기본 브라우저로
                decisionHandler(.cancel)
            }
        } else if ["about", "blob", "data", "javascript"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            UIApplication.shared.open(url)          // mailto: 등 앱 주소는 기본 앱으로
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // 새 창(target=_blank)은 따로 만들지 않고 같은 화면에서 열거나, 나무위키 밖이면 기본 브라우저로
        if let url = navigationAction.request.url {
            if Self.isNamuHost(url) {
                webView.load(navigationAction.request)
            } else {
                UIApplication.shared.open(url)
            }
        }
        return nil
    }
}

/// 웹뷰를 SwiftUI에 올리는 얇은 래퍼
private struct NamuWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 나무위키 시트: 완료(닫기), 뒤로·앞으로, Safari로 열기
struct NamuWebSheet: View {
    @ObservedObject var model: NamuWebModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NamuWebViewRepresentable(webView: model.webView)
                .overlay {
                    if model.isLoading {
                        ProgressView()
                    }
                }
                .navigationTitle(model.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button { model.goBack() } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!model.canGoBack)
                        .accessibilityLabel("뒤로")

                        Button { model.goForward() } label: {
                            Image(systemName: "chevron.forward")
                        }
                        .disabled(!model.canGoForward)
                        .accessibilityLabel("앞으로")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { model.openInSafari() } label: {
                            Image(systemName: "safari")
                        }
                        .accessibilityLabel("Safari로 열기")

                        Button("완료") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
        }
        .presentationBackgroundCompat(Color(uiColor: .systemBackground))
        .sheetUnderBlueBar()
        .task { model.start() }
    }
}
