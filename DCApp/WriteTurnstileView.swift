import SwiftUI
import WebKit

/// PC 글쓰기 화면에 함께 띄우는 Cloudflare Turnstile 체크박스 (별도 WKWebView).
/// 실제 Turnstile 위젯을 그려서 체크하면 토큰을 받고, 메인 글쓰기 페이지의 위젯에 넣는다.
struct WriteTurnstileView: UIViewRepresentable {
    let sitekey: String
    let dark: Bool
    var pageURL: URL? = nil
    let onToken: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Profile.websiteDataStore
        let v = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(v) Mobile/15E148 Safari/604.1"
        config.userContentController.add(context.coordinator, name: "wts")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        context.coordinator.load(sitekey: sitekey, dark: dark, pageURL: pageURL)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.onToken = onToken
        if context.coordinator.sitekey != sitekey || context.coordinator.dark != dark {
            context.coordinator.load(sitekey: sitekey, dark: dark, pageURL: pageURL)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "wts")
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onToken: (String) -> Void
        var sitekey = ""
        var dark = false
        weak var web: WKWebView?
        private var sent = false

        init(onToken: @escaping (String) -> Void) { self.onToken = onToken }

        func load(sitekey: String, dark: Bool, pageURL: URL? = nil) {
            self.sitekey = sitekey
            self.dark = dark
            sent = false
            let s = sitekey.replacingOccurrences(of: "'", with: "")
            let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>html,body{margin:0;padding:0;background:transparent;height:100%;display:flex;align-items:center;justify-content:center}</style>
            <script src="https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"></script>
            </head><body><div id="ts"></div><script>
            (function(){
              var tries = 0;
              function go() {
                if (!window.turnstile) { if (++tries < 100) setTimeout(go, 150); return; }
                try {
                  window.turnstile.render('#ts', {
                    sitekey: '\(s)', action: 'write', language: 'ko', theme: '\(dark ? "dark" : "light")',
                    callback: function(t) { window.webkit.messageHandlers.wts.postMessage({type:'token', token:t}); },
                    'error-callback': function(e) { window.webkit.messageHandlers.wts.postMessage({type:'error', error:String(e||'')}); },
                    'expired-callback': function() { window.webkit.messageHandlers.wts.postMessage({type:'expired'}); }
                  });
                } catch (e) { window.webkit.messageHandlers.wts.postMessage({type:'error', error:String(e)}); }
              }
              go();
            })();
            </script></body></html>
            """
            web?.loadHTMLString(html, baseURL: pageURL ?? URL(string: "https://gall.dcinside.com/board/write/"))
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            if type == "token", let token = body["token"] as? String, !token.isEmpty, !sent {
                sent = true
                onToken(token)
            }
        }
    }
}
