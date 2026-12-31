import UIKit
import WebKit

final class MainViewController: UIViewController, WKUIDelegate, WKNavigationDelegate {
    private var webView: WKWebView!
    private let bridge = NativeBridge()
    private var lightIcons = true

    private static let bridgePrefix = "__TON_BRIDGE__"

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return lightIcons ? .lightContent : .darkContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(TonSchemeHandler(), forURLScheme: "tonapp")
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        if let shim = loadBridgeShim() {
            let script = WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            config.userContentController.addUserScript(script)
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        bridge.webView = webView
        bridge.viewController = self

        if let url = URL(string: "tonapp://app/index.html") {
            webView.load(URLRequest(url: url))
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate()
    }

    private func loadBridgeShim() -> String? {
        if let path = Bundle.main.path(forResource: "bridge_shim", ofType: "js", inDirectory: "WebAssets"),
           let s = try? String(contentsOfFile: path, encoding: .utf8) {
            return s
        }
        if let path = Bundle.main.path(forResource: "bridge_shim", ofType: "js"),
           let s = try? String(contentsOfFile: path, encoding: .utf8) {
            return s
        }
        return nil
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard prompt.hasPrefix(MainViewController.bridgePrefix) else {
            completionHandler(nil)
            return
        }
        let json = String(prompt.dropFirst(MainViewController.bridgePrefix.count))
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let method = obj["m"] as? String else {
            completionHandler("null")
            return
        }
        let args = (obj["a"] as? [Any]) ?? []
        let result: Any = bridge.handle(method: method, args: args) ?? NSNull()
        if result is NSNull {
            completionHandler("null")
            return
        }
        do {
            let d = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            completionHandler(String(data: d, encoding: .utf8) ?? "null")
        } catch {
            if let s = result as? String {
                completionHandler(s)
            } else {
                completionHandler("null")
            }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let p = PlayerService.shared
        bridge.evalJS("window.__nativeAudioEvent&&window.__nativeAudioEvent('metadata',\(p.positionSeconds),\(p.durationSeconds),\(jsQuote(p.trackId)));")
        if p.isPlayingNow {
            bridge.evalJS("window.__nativeAudioEvent&&window.__nativeAudioEvent('playing',\(p.positionSeconds),\(p.durationSeconds),\(jsQuote(p.trackId)));")
        }
        runTestHooksIfNeeded()
    }

    /// Хуки для автотеста в симуляторе (включаются только переменной окружения TON_TEST=1).
    private func runTestHooksIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard env["TON_TEST"] == "1" else { return }
        let js = env["TON_TEST_JS"]
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self = self, let js = js, !js.isEmpty else { return }
            self.webView.evaluateJavaScript(js, completionHandler: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self = self else { return }
            let diag = "JSON.stringify({ready:document.readyState,title:document.title,tabs:document.querySelectorAll('.tabbar .tab').length,active:((document.querySelector('.view.active')||{}).id||''),androidPlayer:typeof window.AndroidPlayer,toast:((document.querySelector('#toast')||{}).textContent||''),rails:((document.querySelector('#rails')||{}).innerText||'').replace(/\\s+/g,' ').slice(0,240),liked:((document.querySelector('#likedList')||{}).innerText||'').replace(/\\s+/g,' ').slice(0,160),homeTitle:((document.querySelector('#homeTitle')||{}).textContent||'')})"
            self.webView.evaluateJavaScript(diag) { res, err in
                NSLog("TonDiag: %@ %@", String(describing: res ?? "nil"), String(describing: err ?? ""))
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let url = URL(string: "tonapp://app/index.html") {
            webView.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() {
            if scheme == "tonapp" || scheme == "about" || scheme == "data" || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if let host = url.host, host == "127.0.0.1" || host == "localhost" {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    // MARK: - Диалоги и системные панели

    func applySystemBars(colorHex: String, lightIcons: Bool) {
        self.lightIcons = lightIcons
        if let c = UIColor(tonHex: colorHex) {
            view.backgroundColor = c
        }
        setNeedsStatusBarAppearanceUpdate()
    }

    func showYoutubeLogin() {
        if LoginController.isLoggedIn() {
            bridge.evalJS("window.__youtubeLoginDone&&window.__youtubeLoginDone(true)")
            return
        }
        let login = LoginController()
        login.onDone = { [weak self] ok in
            self?.bridge.evalJS("window.__youtubeLoginDone&&window.__youtubeLoginDone(\(ok ? "true" : "false"))")
        }
        let nav = UINavigationController(rootViewController: login)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    func showServerDialog() {
        let alert = UIAlertController(title: "Адрес сервера", message: "IP и порт, например 192.168.0.104:8000", preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = Settings.shared.apiBase
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Сохранить", style: .default) { [weak self] _ in
            var v = alert.textFields?.first?.text ?? ""
            v = v.trimmingCharacters(in: .whitespacesAndNewlines)
            while v.hasSuffix("/") { v.removeLast() }
            if !v.isEmpty && !v.lowercased().hasPrefix("http") {
                v = "http://" + v
            }
            if v.isEmpty { v = "http://127.0.0.1:8765" }
            Settings.shared.apiBase = v
            self?.bridge.evalJS("try{localStorage.setItem('music_api_base',\(jsQuote(Settings.shared.apiBase)))}catch(e){}")
            self?.webView.reload()
        })
        present(alert, animated: true)
    }
}

extension UIColor {
    convenience init?(tonHex hexString: String) {
        var h = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count != 6 { return nil }
        var v: UInt64 = 0
        guard Scanner(string: h).scanHexInt64(&v) else { return nil }
        self.init(
            red: CGFloat((v >> 16) & 0xFF) / 255.0,
            green: CGFloat((v >> 8) & 0xFF) / 255.0,
            blue: CGFloat(v & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}
