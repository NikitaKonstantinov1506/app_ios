import Foundation

/// Пользовательские настройки и пути приложения.
final class Settings {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private init() {}

    var apiBase: String {
        get {
            let v = defaults.string(forKey: "api_base") ?? "http://127.0.0.1:8765"
            return v.isEmpty ? "http://127.0.0.1:8765" : v
        }
        set {
            var v = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            while v.hasSuffix("/") { v.removeLast() }
            if v.isEmpty { v = "http://127.0.0.1:8765" }
            defaults.set(v, forKey: "api_base")
        }
    }

    var quality: String {
        get {
            let v = defaults.string(forKey: "audio_quality") ?? "high"
            return ["low", "mid", "high"].contains(v) ? v : "high"
        }
        set {
            let v = newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            defaults.set(["low", "mid", "high"].contains(v) ? v : "high", forKey: "audio_quality")
        }
    }

    var headsetAutoplay: Bool {
        get {
            if defaults.object(forKey: "headset_autoplay") == nil { return true }
            return defaults.bool(forKey: "headset_autoplay")
        }
        set { defaults.set(newValue, forKey: "headset_autoplay") }
    }

    var playbackQueue: String? {
        get { defaults.string(forKey: "playback_queue") }
        set {
            if let v = newValue { defaults.set(v, forKey: "playback_queue") }
            else { defaults.removeObject(forKey: "playback_queue") }
        }
    }

    var cacheLimitGb: Int {
        get {
            let v = defaults.integer(forKey: "cache_limit_gb")
            return v > 0 ? v : 2
        }
        set { defaults.set(newValue, forKey: "cache_limit_gb") }
    }

    var localTags: String {
        get { defaults.string(forKey: "local_tags") ?? "{}" }
        set { defaults.set(newValue, forKey: "local_tags") }
    }

    // MARK: - Пути

    private func ensureDir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url
    }

    var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return ensureDir(base.appendingPathComponent("TonMusic", isDirectory: true))
    }

    var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    var downloadsDir: URL {
        ensureDir(documentsDir.appendingPathComponent("Downloads", isDirectory: true))
    }

    var musicDir: URL {
        ensureDir(documentsDir.appendingPathComponent("Music", isDirectory: true))
    }

    var cookiesURL: URL { appSupportDir.appendingPathComponent("yt_cookies.txt") }
    var ctxURL: URL { appSupportDir.appendingPathComponent(".ytm_ctx.json") }
    var dbURL: URL { appSupportDir.appendingPathComponent("ton.db") }

    var homePath: String { appSupportDir.path }
}

/// Чтение/запись cookies в формате Netscape (как yt-dlp и Android-версия).
enum CookieStore {
    static func readYoutube() -> [String: String] {
        var out: [String: String] = [:]
        guard let content = try? String(contentsOf: Settings.shared.cookiesURL, encoding: .utf8) else { return out }
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let cols = trimmed.components(separatedBy: "\t")
            if cols.count >= 7 {
                let dom = cols[0].lowercased()
                if !dom.contains("youtube.com") { continue }
                out[cols[5]] = cols[6]
            }
        }
        return out
    }

    static func header(_ cookies: [String: String]) -> String {
        cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }
}

/// Мелкие общие помощники.
func asDict(_ v: Any?) -> [String: Any]? { v as? [String: Any] }
func asArr(_ v: Any?) -> [Any]? { v as? [Any] }
func asDictArr(_ v: Any?) -> [[String: Any]] {
    guard let a = v as? [Any] else { return [] }
    return a.compactMap { $0 as? [String: Any] }
}

func strVal(_ v: Any?) -> String {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
}

func intVal(_ v: Any?) -> Int {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) ?? 0 }
    return 0
}

func doubleVal(_ v: Any?) -> Double {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) ?? 0 }
    return 0
}

func boolVal(_ v: Any?) -> Bool {
    if let n = v as? NSNumber { return n.boolValue }
    if let s = v as? String { return s == "true" || s == "1" }
    return false
}

func jsonString(_ obj: Any) -> String {
    if JSONSerialization.isValidJSONObject(obj),
       let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]),
       let s = String(data: d, encoding: .utf8) {
        return s
    }
    return "{}"
}

/// Строка как JSON-литерал (для вставки в JS).
func jsQuote(_ s: String) -> String {
    if let d = try? JSONSerialization.data(withJSONObject: [s], options: []),
       let str = String(data: d, encoding: .utf8) {
        // "[...]" -> снимаем внешние скобки
        let inner = str.dropFirst().dropLast()
        return String(inner)
    }
    return "\"\""
}

func firstMatch(_ text: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let ns = text as NSString
    guard let m = re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
    if m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) {
        return String(text[r])
    }
    return nil
}

func percentDecode(_ s: String) -> String {
    s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s
}
