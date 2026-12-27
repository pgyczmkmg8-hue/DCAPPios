import UIKit
import WebKit

/// 디시 PC 글쓰기의 '동영상' 창. 디시는 새 창(window.open)으로 열고, 그 창이 글쓰기 화면(opener)에 영상을 넘긴 뒤 스스로 닫음
/// → 앱은 그 창을 시트로 보여 줌. 올리는 것은 사용자와 디시가 함
final class MoviePopupController: UIViewController, WKUIDelegate, UIAdaptivePresentationControllerDelegate {
    let webView: WKWebView
    /// 창이 닫힘 (디시가 닫았거나 사용자가 닫음) — 한 번만 부름
    private var onClose: (() -> Void)?

    static func isMovieURL(_ url: URL?) -> Bool {
        url?.host == "gall.dcinside.com" && url?.path == "/upload/movie"
    }

    init(configuration: WKWebViewConfiguration, onClose: @escaping () -> Void) {
        // 본 화면의 스크립트·메시지 연결은 이 창에 넣지 않음 (쿠키·opener 관계는 그대로)
        configuration.userContentController = WKUserContentController()
        // 폭 530짜리 PC 창 → 화면 폭에 꽉 차게
        configuration.userContentController.addUserScript(WKUserScript(source: """
        var m = document.querySelector('meta[name="viewport"]') || document.head.appendChild(document.createElement('meta'));
        m.name = 'viewport'; m.content = 'width=530';
        document.documentElement.style.cssText += ';width:530px;margin:0 auto';
        document.body.style.margin = '0';
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        webView.uiDelegate = self
        title = "동영상"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "닫기", primaryAction: UIAction { [weak self] _ in self?.finish() })
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .systemBackground
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
    }

    func finish() {
        guard let done = onClose else { return }
        onClose = nil
        if presentingViewController != nil { dismiss(animated: true, completion: done) } else { done() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish() }

    func webViewDidClose(_ webView: WKWebView) { finish() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "확인", style: .default) { _ in c.resume() })
            guard view.window != nil, presentedViewController == nil else { c.resume(); return }
            present(a, animated: true)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in c.resume(returning: false) })
            a.addAction(UIAlertAction(title: "확인", style: .default) { _ in c.resume(returning: true) })
            guard view.window != nil, presentedViewController == nil else { c.resume(returning: false); return }
            present(a, animated: true)
        }
    }
}
