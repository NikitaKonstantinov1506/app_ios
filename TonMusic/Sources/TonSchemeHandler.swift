import Foundation
import WebKit

/// Отдаёт файлы из бандла по схеме tonapp://app/... (стабильный origin, localStorage).
final class TonSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: String

    override init() {
        if let p = Bundle.main.path(forResource: "WebAssets", ofType: nil) {
            root = p
        } else if let res = Bundle.main.resourcePath {
            root = (res as NSString).appendingPathComponent("WebAssets")
        } else {
            root = ""
        }
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            fail(urlSchemeTask, 400, "bad request")
            return
        }
        var rel = url.path
        if rel.isEmpty || rel == "/" { rel = "/index.html" }
        if rel.hasPrefix("/") { rel.removeFirst() }
        rel = rel.removingPercentEncoding ?? rel
        let full = (root as NSString).appendingPathComponent(rel)
        let std = (full as NSString).standardizingPath
        let rootStd = (root as NSString).standardizingPath
        guard !rootStd.isEmpty, std.hasPrefix(rootStd) else {
            fail(urlSchemeTask, 404, "not found")
            return
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: std)) else {
            fail(urlSchemeTask, 404, "not found")
            return
        }
        let ext = (std as NSString).pathExtension
        let resp = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": TonSchemeHandler.mime(for: ext),
                "Content-Length": String(data.count),
                "Access-Control-Allow-Origin": "*",
                "Cache-Control": "no-cache"
            ]
        )
        guard let response = resp else {
            fail(urlSchemeTask, 500, "response error")
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
    }

    private func fail(_ task: WKURLSchemeTask, _ code: Int, _ msg: String) {
        if let url = task.request.url,
           let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"]) {
            task.didReceive(resp)
            task.didReceive(Data(msg.utf8))
        }
        task.didFinish()
    }

    private static func mime(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        default: return "application/octet-stream"
        }
    }
}
