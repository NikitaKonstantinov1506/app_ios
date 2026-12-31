import Foundation

/// Резолв прямой аудио-ссылки для трека (с кэшем на 30 минут).
final class StreamResolver {
    static let shared = StreamResolver()

    struct Info {
        let url: String
        let ua: String
    }

    private var cache: [String: (info: Info, at: Date)] = [:]
    private let lock = NSLock()
    private let ttl: TimeInterval = 30 * 60

    private init() {}

    func resolve(id rawId: String, quality: String? = nil) throws -> Info {
        let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { throw tonError("stream not found") }
        let q = quality ?? Settings.shared.quality
        let key = id + "|" + q
        lock.lock()
        if let e = cache[key], Date().timeIntervalSince(e.at) < ttl {
            lock.unlock()
            return e.info
        }
        lock.unlock()
        let info = try resolveDirect(id: id, quality: q)
        lock.lock()
        if cache.count > 256 { cache.removeAll() }
        cache[key] = (info, Date())
        lock.unlock()
        return info
    }

    /// Извлекает id трека из локального URL /api/stream/<id>.
    func videoId(fromStreamUrl urlString: String) -> String? {
        guard let r = urlString.range(of: "/api/stream/") else { return nil }
        var tail = String(urlString[r.upperBound...])
        if let q = tail.firstIndex(of: "?") { tail = String(tail[..<q]) }
        if let h = tail.firstIndex(of: "#") { tail = String(tail[..<h]) }
        let decoded = tail.removingPercentEncoding ?? tail
        return decoded.isEmpty ? nil : decoded
    }

    private func resolveDirect(id: String, quality: String) throws -> Info {
        if id.hasPrefix("local:") {
            throw tonError("local file")
        }
        if id.hasPrefix("au|") {
            let aid = String(id.dropFirst(3))
            return Info(url: "https://api.audius.co/v1/tracks/\(aid)/stream", ua: "")
        }
        if id.hasPrefix("sc|") {
            throw tonError("SoundCloud не поддерживается на iOS")
        }
        var vid = id
        if vid.hasPrefix("http") {
            vid = firstMatch(vid, "[?&]v=([A-Za-z0-9_-]{11})") ?? ""
        }
        if vid.count != 11 {
            if let m = firstMatch(id, "([A-Za-z0-9_-]{11})") { vid = m }
        }
        if vid.count != 11 {
            throw tonError("invalid video_id")
        }
        let info = try InnerTube.shared.resolveStream(videoId: vid, quality: quality)
        let url = strVal(info["url"])
        if url.isEmpty { throw tonError("stream not found") }
        return Info(url: url, ua: strVal(info["ua"]))
    }
}
