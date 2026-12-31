import Foundation
import UIKit
import WebKit

/// Вход в YouTube через WKWebView (порт showYoutubeLogin / saveYoutubeCookies из Android).
final class LoginController: UIViewController, WKNavigationDelegate {
    static let keepNames: Set<String> = [
        "SAPISID", "__Secure-3PSID", "__Secure-1PSID", "SID", "HSID", "SSID", "APISID",
        "__Secure-3PAPISID", "__Secure-1PAPISID", "__Secure-1PSIDTS", "__Secure-3PSIDTS",
        "LOGIN_INFO", "VISITOR_INFO1_LIVE", "VISITOR_PRIVACY_METADATA", "PREF", "SOCS",
        "CONSENT", "YSC", "GPS", "__Secure-YNID", "__Secure-ROLLOUT_TOKEN"
    ]

    private var webView: WKWebView!
    private var timer: Timer?
    private var finishing = false
    var onDone: ((Bool) -> Void)?

    static func isLoggedIn() -> Bool {
        let cookies = CookieStore.readYoutube()
        return cookies["SAPISID"] != nil || cookies["__Secure-3PSID"] != nil || cookies["__Secure-1PSID"] != nil
    }

    static func logout() {
        try? FileManager.default.removeItem(at: Settings.shared.cookiesURL)
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        title = "Вход в YouTube"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Отмена", style: .plain, target: self, action: #selector(cancelTapped))

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        for (name, value, domain) in [("CONSENT", "YES+cb", ".youtube.com"), ("SOCS", "CAI", ".youtube.com"), ("SOCS", "CAI", ".google.com")] {
            if let c = HTTPCookie(properties: [
                .domain: domain, .path: "/", .name: name, .value: value,
                .expires: Date().addingTimeInterval(3600 * 24 * 365)
            ]) {
                cookieStore.setCookie(c)
            }
        }

        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F&hl=ru") {
            webView.load(URLRequest(url: url))
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.checkLogin()
        }
    }

    deinit {
        timer?.invalidate()
    }

    @objc private func cancelTapped() {
        finish(false)
    }

    private func checkLogin() {
        if finishing || webView == nil { return }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self = self, !self.finishing else { return }
            let hasAuth = cookies.contains { c in
                c.domain.lowercased().contains("youtube.com") &&
                    (c.name == "SAPISID" || c.name == "__Secure-3PSID" || c.name == "__Secure-1PSID")
            }
            if !hasAuth { return }
            self.webView.evaluateJavaScript("location.href") { res, _ in
                guard !self.finishing else { return }
                let u = (res as? String) ?? ""
                let onYt = u.contains("music.youtube.com") || u.contains("www.youtube.com") || u.contains("m.youtube.com")
                let bad = u.contains("ServiceLogin") || u.contains("signin") || u.contains("consent.")
                if onYt && !bad {
                    LoginController.saveCookies(cookies)
                    self.finish(true, cookies: cookies)
                }
            }
        }
    }

    private func finish(_ ok: Bool, cookies: [HTTPCookie] = []) {
        if finishing { return }
        finishing = true
        timer?.invalidate()
        timer = nil
        webView?.stopLoading()
        let done = { [weak self] in
            guard let self = self else { return }
            self.dismiss(animated: true) {
                self.onDone?(ok)
            }
        }
        if ok {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { all in
                LoginController.saveCookies(all)
                DispatchQueue.main.async(execute: done)
            }
        } else {
            DispatchQueue.main.async(execute: done)
        }
    }

    static func saveCookies(_ cookies: [HTTPCookie]) {
        var out = "# Netscape HTTP Cookie File\n"
        var seen = Set<String>()
        for c in cookies {
            let dom = c.domain.lowercased()
            let isGoogle = dom.contains("youtube.com") || dom.contains("google.com")
            if !isGoogle || !keepNames.contains(c.name) { continue }
            let domain = (dom.contains("google.com") && !dom.contains("youtube.com")) ? ".google.com" : ".youtube.com"
            let key = domain + c.name
            if seen.contains(key) { continue }
            seen.insert(key)
            let value = c.value
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            out += domain + "\tTRUE\t/\tTRUE\t0\t" + c.name + "\t" + value + "\n"
        }
        if seen.isEmpty { return }
        try? out.write(to: Settings.shared.cookiesURL, atomically: true, encoding: .utf8)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let alert = UIAlertController(title: "Не удалось открыть страницу входа", message: "Проверь интернет или VPN.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Закрыть", style: .default) { [weak self] _ in
            self?.finish(false)
        })
        present(alert, animated: true)
    }
}
