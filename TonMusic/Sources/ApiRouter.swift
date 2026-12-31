import Foundation

/// REST API для веб-интерфейса (те же пути, что у LocalServer в Android-версии).
final class ApiRouter {
    static let shared = ApiRouter()

    private struct CacheEntry {
        let value: String
        let at: Date
    }

    private let lock = NSLock()
    private var searchCache: [String: CacheEntry] = [:]
    private var ytmSearchCache: [String: CacheEntry] = [:]
    private var ytmCache: CacheEntry?
    private var trackIndex: [String: [String: Any]] = [:]

    private init() {}

    // MARK: - Публичный вход

    func handle(_ req: HTTPRequest) -> HTTPResponse {
        let method = req.method.uppercased()
        let uri = req.path
        let params = req.query
        if method == "OPTIONS" {
            return HTTPResponse(status: 204, headers: ["Content-Type": "text/plain"], body: Data())
        }
        do {
            if uri == "/api/health" {
                return json(["ok": true, "engine": "ios-inner"])
            }
            if uri == "/api/suggest" {
                return handleSuggest(params)
            }
            if uri == "/api/search" || uri == "/api/wave" {
                return try handleSearch(params)
            }
            if uri == "/api/search/local" {
                let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
                let limit = parseInt(params["limit"], 50)
                return json(["results": Database.shared.searchLocal(q, limit: limit)])
            }
            if uri.hasPrefix("/api/stream/") {
                let id = percentDecode(String(uri.dropFirst("/api/stream/".count)))
                let info = try resolveInfo(id)
                return redirect(info.url)
            }
            if uri == "/api/download" {
                return json(["ok": false])
            }
            if uri.hasPrefix("/api/download/") {
                let id = percentDecode(String(uri.dropFirst("/api/download/".count)))
                let info = try resolveInfo(id)
                return redirect(info.url)
            }
            if uri == "/api/rate" && method == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
                let rating = intVal(body["rating"])
                Database.shared.rate(body, rating: rating)
                let vid = strVal(body["video_id"])
                if vid.count == 11 {
                    DispatchQueue.global(qos: .utility).async {
                        InnerTube.shared.rate(videoId: vid, rating: rating)
                    }
                }
                return json(["ok": true])
            }
            if uri == "/api/liked" {
                if method == "DELETE" { return json(["ok": true]) }
                return json(["results": Database.shared.liked()])
            }
            if uri.hasPrefix("/api/liked/") && method == "DELETE" {
                let id = percentDecode(String(uri.dropFirst("/api/liked/".count)))
                Database.shared.removeLiked(id)
                return json(["ok": true])
            }
            if uri == "/api/history" {
                if method == "DELETE" {
                    Database.shared.clearHistory()
                    return json(["ok": true])
                }
                let limit = parseInt(params["limit"], 100)
                return json(["results": Database.shared.history(limit)])
            }
            if uri.hasPrefix("/api/history/") && method == "DELETE" {
                let id = percentDecode(String(uri.dropFirst("/api/history/".count)))
                Database.shared.deleteHistory(id)
                return json(["ok": true])
            }
            if uri == "/api/progress" && method == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
                let event = strVal(body["event"]).isEmpty ? "progress" : strVal(body["event"])
                Database.shared.progress(body, event: event, position: doubleVal(body["position"]), duration: doubleVal(body["duration"]))
                return json(["ok": true])
            }
            if uri == "/api/queue" {
                return handleQueue(method: method, body: req.body)
            }
            if uri.hasPrefix("/api/queue/") && method == "DELETE" {
                let id = percentDecode(String(uri.dropFirst("/api/queue/".count)))
                Database.shared.queueRemove(id)
                return json(["ok": true])
            }
            if uri == "/api/state" {
                var out: [String: Any] = [:]
                if let saved = Database.shared.stateGet("last"),
                   let d = saved.data(using: .utf8),
                   let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    out = obj
                }
                out["queue"] = Database.shared.queueRows()
                return json(out)
            }
            if uri == "/api/cover" {
                let title = params["t"] ?? "?"
                let svg = coverSvg(title)
                return HTTPResponse(status: 200, headers: ["Content-Type": "image/svg+xml; charset=utf-8", "Cache-Control": "public, max-age=86400"], body: Data(svg.utf8))
            }
            if uri == "/api/ytmusic_search" {
                return try handleYtmSearch(params)
            }
            if uri == "/api/ytmusic_home_more" {
                let token = params["token"] ?? ""
                if token.isEmpty { return json(["results": [], "next": ""]) }
                if let more = try? InnerTube.shared.homeMore(token: token) {
                    return json(more)
                }
                return json(["results": [], "next": ""])
            }
            if uri == "/api/ytmusic_home" {
                return handleYtmHome(params)
            }
            if uri == "/api/home" {
                let liked = Database.shared.liked()
                var list: [[String: Any]] = []
                if !liked.isEmpty {
                    list.append([
                        "playlist_id": "local:liked",
                        "title": "Любимое",
                        "author": "Твои лайки",
                        "thumbnail": coverUrl("Любимое"),
                        "track_count": liked.count,
                        "source": "mix"
                    ])
                }
                return json(["results": list])
            }
            if uri == "/api/playlists" {
                let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
                if q.isEmpty { return json(["results": []]) }
                let items = (try? InnerTube.shared.searchPlaylists(q, limit: 12)) ?? []
                return json(["results": items])
            }
            if uri == "/api/playlist" {
                let url = params["url"] ?? ""
                let limit = parseInt(params["limit"], 100)
                return handlePlaylist(url: url, limit: limit)
            }
            if uri == "/api/mix" {
                let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
                if q.isEmpty { return json(["results": []]) }
                let limit = parseInt(params["limit"], 30)
                let offset = parseInt(params["offset"], 0)
                let tracks = (try? InnerTube.shared.searchTracks(q, limit: limit, offset: offset)) ?? []
                return json(["results": tracks])
            }
            if uri.hasPrefix("/api/prefetch/") {
                let id = percentDecode(String(uri.dropFirst("/api/prefetch/".count)))
                if !id.isEmpty {
                    DispatchQueue.global(qos: .utility).async {
                        _ = try? StreamResolver.shared.resolve(id: id)
                    }
                }
                return json(["ok": true])
            }
            if uri.hasPrefix("/api/preload/") {
                return json(["ok": true])
            }
            if uri == "/api/radio" {
                return json(["results": []])
            }
            return json(["error": "not found"], status: 404)
        } catch {
            return json(["error": error.localizedDescription.isEmpty ? "engine error" : error.localizedDescription], status: 500)
        }
    }

    // MARK: - Обработчики

    private func handleSuggest(_ params: [String: String]) -> HTTPResponse {
        let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return json(["results": []]) }
        let key = "suggest|" + q.lowercased()
        if let cached = Database.shared.cacheGet(key), Database.shared.cacheAgeMs(key) < 24 * 3600 * 1000 {
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(cached.utf8))
        }
        var out: [Any] = []
        if let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=ru&q=" + enc) {
            if let (status, data) = httpGet(url, headers: ["User-Agent": "Mozilla/5.0"], timeout: 2.5),
               status >= 200, status < 300,
               let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
               arr.count > 1, let sug = arr[1] as? [Any] {
                out = sug
            }
        }
        if !out.isEmpty {
            let s = jsonString(["results": out])
            Database.shared.cachePut(key, s)
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
        }
        if let stale = Database.shared.cacheGet(key), stale.contains("\"results\"") {
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8))
        }
        return json(["results": []])
    }

    private func handleSearch(_ params: [String: String]) throws -> HTTPResponse {
        let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
        let limit = parseInt(params["limit"], 20)
        let offset = parseInt(params["offset"], 0)
        if q.isEmpty { return json(["results": []]) }
        let key = "\(q)|\(limit)|\(offset)"
        lock.lock()
        if let c = searchCache[key], Date().timeIntervalSince(c.at) < 10 * 60 {
            lock.unlock()
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(c.value.utf8))
        }
        lock.unlock()
        let tracks = try InnerTube.shared.searchTracks(q, limit: limit, offset: offset)
        lock.lock()
        if trackIndex.count > 1024 { trackIndex.removeAll() }
        for t in tracks {
            let vid = strVal(t["video_id"])
            if !vid.isEmpty { trackIndex[vid] = t }
        }
        lock.unlock()
        let s = jsonString(["results": tracks])
        lock.lock()
        if searchCache.count > 256 { searchCache.removeAll() }
        searchCache[key] = CacheEntry(value: s, at: Date())
        lock.unlock()
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
    }

    private func handleYtmSearch(_ params: [String: String]) throws -> HTTPResponse {
        let q = (params["q"] ?? "").trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return json(["results": []]) }
        lock.lock()
        if let c = ytmSearchCache[q], Date().timeIntervalSince(c.at) < 5 * 60 {
            lock.unlock()
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(c.value.utf8))
        }
        lock.unlock()
        let key = "search|" + q.lowercased()
        let stale = Database.shared.cacheGet(key)
        let age = Database.shared.cacheAgeMs(key)
        if let stale = stale, age < 60 * 60 * 1000, stale.contains("\"kind\"") {
            lock.lock(); ytmSearchCache[q] = CacheEntry(value: stale, at: Date()); lock.unlock()
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8))
        }
        do {
            let items = try InnerTube.shared.searchItems(q, limit: 60, offset: 0)
            let s = jsonString(["results": items])
            lock.lock(); ytmSearchCache[q] = CacheEntry(value: s, at: Date()); lock.unlock()
            Database.shared.cachePut(key, s)
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
        } catch {
            if let stale = stale { return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8)) }
            return json(["results": []])
        }
    }

    private func handleYtmHome(_ params: [String: String]) -> HTTPResponse {
        let refresh = params["refresh"] != nil
        lock.lock()
        if !refresh, let c = ytmCache, Date().timeIntervalSince(c.at) < 5 * 60 {
            lock.unlock()
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(c.value.utf8))
        }
        lock.unlock()
        do {
            let first = try InnerTube.shared.homeFirst()
            let s = jsonString(first)
            if s.contains("\"results\"") && s.contains("\"items\"") {
                lock.lock(); ytmCache = CacheEntry(value: s, at: Date()); lock.unlock()
                Database.shared.cachePut("home_full", s)
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
            }
        } catch {
            // ниже попробуем отдать устаревший кэш
        }
        if let stale = Database.shared.cacheGet("home_full") {
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8))
        }
        return json(["results": []])
    }

    private func handlePlaylist(url: String, limit: Int) -> HTTPResponse {
        if url.hasPrefix("local:") {
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(localPlaylist(url, limit: limit).utf8))
        }
        if url.hasPrefix("yt:channel:") {
            let cid = String(url.dropFirst("yt:channel:".count))
            if let res = try? InnerTube.shared.channelTracks(channelId: cid, limit: limit) {
                return json(res)
            }
            return json(["title": "", "results": []])
        }
        let pkey = "playlist|" + url + "|" + String(limit)
        if url.hasPrefix("http") {
            if let stale = Database.shared.cacheGet(pkey), Database.shared.cacheAgeMs(pkey) < 6 * 3600 * 1000 {
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8))
            }
        }
        do {
            let res = try InnerTube.shared.playlist(value: url, limit: limit)
            let rows = asDictArr(res["results"])
            if !rows.isEmpty {
                let s = jsonString(res)
                if url.hasPrefix("http") { Database.shared.cachePut(pkey, s) }
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
            }
        } catch {
            // ниже отдадим устаревший кэш
        }
        if url.hasPrefix("http"), let stale = Database.shared.cacheGet(pkey) {
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(stale.utf8))
        }
        return json(["title": "", "results": []])
    }

    private func handleQueue(method: String, body: Data) -> HTTPResponse {
        if method == "POST" {
            let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let tracks = asDictArr(obj["tracks"])
            let playNext = boolVal(obj["play_next"])
            var added = 0
            for t in tracks {
                Database.shared.queueAdd(t, playNext: playNext)
                added += 1
            }
            return json(["ok": true, "added": added, "results": Database.shared.queueRows()])
        }
        if method == "PUT" {
            let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let ids = (obj["video_ids"] as? [Any] ?? []).map { strVal($0) }
            Database.shared.queueReorder(ids)
            return json(["ok": true, "results": Database.shared.queueRows()])
        }
        if method == "DELETE" {
            Database.shared.queueClear()
            return json(["ok": true])
        }
        return json(["results": Database.shared.queueRows()])
    }

    private func localPlaylist(_ url: String, limit: Int) -> String {
        if url.hasPrefix("local:history") {
            return jsonString(["title": "Слушать снова", "results": Database.shared.history(limit)])
        }
        if url.hasPrefix("local:discover") {
            var likedArtists = Set<String>()
            for t in Database.shared.liked() { likedArtists.insert(strVal(t["uploader"])) }
            var seenArtists = Set<String>()
            var results: [[String: Any]] = []
            for t in Database.shared.history(limit * 2) {
                let u = strVal(t["uploader"])
                if u.isEmpty || likedArtists.contains(u) || seenArtists.contains(u) { continue }
                seenArtists.insert(u)
                results.append(t)
                if results.count >= limit { break }
            }
            return jsonString(["title": "Открытия", "results": results])
        }
        if url.hasPrefix("local:search:") {
            let q = String(url.dropFirst("local:search:".count))
            let tracks = (try? InnerTube.shared.searchTracks(q, limit: min(limit, 20), offset: 0)) ?? []
            return jsonString(["title": q, "results": tracks])
        }
        var source = Database.shared.liked()
        source += Database.shared.history(limit)
        var title = "Любимое"
        var artist: String?
        if url.hasPrefix("local:artist:") {
            artist = String(url.dropFirst("local:artist:".count))
            title = "Best of " + (artist ?? "")
        }
        var results: [[String: Any]] = []
        for t in source {
            if let a = artist, strVal(t["uploader"]) != a { continue }
            results.append(t)
            if results.count >= limit { break }
        }
        return jsonString(["title": title, "results": results])
    }

    // MARK: - Резолв потока

    private func resolveInfo(_ id: String) throws -> StreamResolver.Info {
        do {
            return try StreamResolver.shared.resolve(id: id)
        } catch {
            // Fallback: ищем альтернативную запись по названию/исполнителю.
            var lookup: [String: Any]?
            lock.lock()
            lookup = trackIndex[id]
            lock.unlock()
            if lookup == nil {
                lookup = Database.shared.liked().first { strVal($0["video_id"]) == id }
                    ?? Database.shared.history(50).first { strVal($0["video_id"]) == id }
            }
            if let tr = lookup {
                let q = (strVal(tr["title"]) + " " + strVal(tr["uploader"])).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty, let alts = try? InnerTube.shared.searchTracks(q, limit: 8, offset: 0) {
                    for a in alts {
                        let aid = strVal(a["video_id"])
                        if aid.isEmpty || aid == id { continue }
                        if let info = try? StreamResolver.shared.resolve(id: aid) { return info }
                    }
                }
            }
            throw error
        }
    }

    // MARK: - Вспомогательное

    private func parseJSONObject(_ data: Data) -> [String: Any] {
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func httpGet(_ url: URL, headers: [String: String], timeout: TimeInterval) -> (Int, Data)? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let sem = DispatchSemaphore(value: 0)
        var out: (Int, Data)?
        let task = URLSession.shared.dataTask(with: req) { d, r, _ in
            if let h = r as? HTTPURLResponse, let d = d { out = (h.statusCode, d) }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 2) == .timedOut {
            task.cancel()
            return nil
        }
        return out
    }

    private func parseInt(_ s: String?, _ def: Int) -> Int {
        if let s = s, let v = Int(s) { return v }
        return def
    }

    private func json(_ obj: Any, status: Int = 200) -> HTTPResponse {
        let s = (obj as? String) ?? jsonString(obj)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: Data(s.utf8))
    }

    private func redirect(_ url: String) -> HTTPResponse {
        return HTTPResponse(status: 302, headers: ["Location": url, "Content-Type": "text/plain"], body: Data())
    }

    private func coverUrl(_ title: String) -> String {
        let enc = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return "http://127.0.0.1:8765/api/cover?t=" + enc
    }

    private func coverSvg(_ title: String) -> String {
        let clean = title.replacingOccurrences(of: "[^A-Za-zА-Яа-я0-9 ]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let parts = clean.components(separatedBy: " ").filter { !$0.isEmpty }
        var initials = ""
        for w in parts {
            if !w.isEmpty && initials.count < 2 {
                initials += String(w.prefix(1)).uppercased()
            }
        }
        if initials.isEmpty { initials = "?" }
        let safe = initials.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 300 300\">"
            + "<rect width=\"300\" height=\"300\" fill=\"#0e0e0e\"/>"
            + "<text x=\"150\" y=\"184\" font-family=\"sans-serif\" font-size=\"104\" "
            + "font-weight=\"600\" fill=\"#ffffff\" text-anchor=\"middle\">\(safe)</text></svg>"
    }
}
