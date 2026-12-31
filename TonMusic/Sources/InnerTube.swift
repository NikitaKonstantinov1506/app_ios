import Foundation
import CryptoKit

func tonError(_ msg: String) -> NSError {
    return NSError(domain: "TonInner", code: -2, userInfo: [NSLocalizedDescriptionKey: msg])
}

/// Прямой клиент YouTube Music InnerTube (порт inner.py с Android-версии, без Python/yt-dlp).
final class InnerTube {
    static let shared = InnerTube()

    private let base = "https://music.youtube.com"
    private let apiBase = "https://music.youtube.com/youtubei/v1/"
    private let webUA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"
    private let ctxLock = NSLock()
    private var ctxMem: [String: Any]?
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        session = URLSession(configuration: cfg)
    }

    // MARK: - HTTP

    private func httpSync(_ url: URL, data: Data? = nil, headers: [String: String], timeout: TimeInterval) throws -> (Int, Data) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = data == nil ? "GET" : "POST"
        req.httpBody = data
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let sem = DispatchSemaphore(value: 0)
        var outData = Data()
        var status = 0
        var err: Error?
        let task = session.dataTask(with: req) { d, r, e in
            if let d = d { outData = d }
            if let h = r as? HTTPURLResponse { status = h.statusCode }
            err = e
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 4) == .timedOut {
            task.cancel()
            throw tonError("timed out")
        }
        if let e = err { throw e }
        return (status, outData)
    }

    // MARK: - Контекст и авторизация

    private func authHeaders(_ cookies: [String: String]) -> [String: String] {
        guard let sapisid = cookies["SAPISID"] ?? cookies["__Secure-3PAPISID"], !sapisid.isEmpty else { return [:] }
        let ts = Int(Date().timeIntervalSince1970)
        let raw = "\(ts) \(sapisid) \(base)"
        let digest = Insecure.SHA1.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        return [
            "Authorization": "SAPISIDHASH \(ts)_\(digest)",
            "X-Goog-AuthUser": "0",
            "X-Origin": base,
            "Origin": base
        ]
    }

    private func findYtcfg(_ html: String) -> [String: Any]? {
        var searchStart = html.startIndex
        while let r = html.range(of: "ytcfg.set(", range: searchStart..<html.endIndex) {
            let j = r.upperBound
            var depth = 0
            var inStr = false
            var esc = false
            var endIdx: String.Index?
            let limit = html.index(j, offsetBy: 2_500_000, limitedBy: html.endIndex) ?? html.endIndex
            var k = j
            while k < limit {
                let ch = html[k]
                if inStr {
                    if esc { esc = false }
                    else if ch == "\\" { esc = true }
                    else if ch == "\"" { inStr = false }
                } else if ch == "\"" {
                    inStr = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        endIdx = html.index(after: k)
                        break
                    }
                }
                k = html.index(after: k)
            }
            searchStart = j
            guard let e = endIdx else { continue }
            let sub = String(html[j..<e])
            guard let data = sub.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let key = obj["INNERTUBE_API_KEY"] as? String, !key.isEmpty { return obj }
        }
        return nil
    }

    private func loadCtx(force: Bool = false) throws -> [String: Any] {
        ctxLock.lock()
        if !force, let mem = ctxMem {
            ctxLock.unlock()
            return mem
        }
        ctxLock.unlock()
        if !force,
           let data = try? Data(contentsOf: Settings.shared.ctxURL),
           let cached = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let context = cached["context"] as? [String: Any],
           let key = cached["key"] as? String, !key.isEmpty {
            let ts = doubleVal(cached["ts"])
            if Date().timeIntervalSince1970 - ts < 6 * 3600 {
                ctxLock.lock(); ctxMem = cached; ctxLock.unlock()
                return cached
            }
        }
        let cookies = CookieStore.readYoutube()
        var headers: [String: String] = [
            "User-Agent": webUA,
            "Cookie": CookieStore.header(cookies),
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.8",
            "Origin": base,
            "Referer": base + "/"
        ]
        for (k, v) in authHeaders(cookies) { headers[k] = v }
        guard let url = URL(string: base + "/") else { throw tonError("bad url") }
        let (status, data) = try httpSync(url, headers: headers, timeout: 9)
        if status >= 400 { throw tonError("home HTTP \(status)") }
        let html = String(data: data, encoding: .utf8) ?? ""
        guard let cfg = findYtcfg(html) else { throw tonError("ytcfg not found") }
        let key = strVal(cfg["INNERTUBE_API_KEY"])
        var ctx = asDict(cfg["INNERTUBE_CONTEXT"]) ?? [:]
        var client = asDict(ctx["client"]) ?? [:]
        if strVal(client["clientName"]).isEmpty {
            let v = strVal(cfg["INNERTUBE_CLIENT_NAME"])
            client["clientName"] = v.isEmpty ? "WEB_REMIX" : v
        }
        if strVal(client["clientVersion"]).isEmpty {
            let v = strVal(cfg["INNERTUBE_CLIENT_VERSION"])
            client["clientVersion"] = v.isEmpty ? "1.20240101.00.00" : v
        }
        if strVal(client["visitorData"]).isEmpty {
            let vd = strVal(cfg["VISITOR_DATA"])
            if !vd.isEmpty { client["visitorData"] = vd }
        }
        client["hl"] = "ru"
        client["gl"] = "RU"
        ctx["client"] = client
        let result: [String: Any] = ["ts": Date().timeIntervalSince1970, "key": key, "context": ctx]
        ctxLock.lock(); ctxMem = result; ctxLock.unlock()
        if JSONSerialization.isValidJSONObject(result),
           let d = try? JSONSerialization.data(withJSONObject: result) {
            try? d.write(to: Settings.shared.ctxURL, options: .atomic)
        }
        return result
    }

    private func post(_ endpoint: String, _ payload: [String: Any], timeout: TimeInterval = 10) throws -> [String: Any] {
        var lastErr: Error?
        var force = false
        for attempt in 0..<3 {
            let ctx: [String: Any]
            do {
                ctx = try loadCtx(force: force)
            } catch {
                lastErr = error
                let msg = error.localizedDescription.lowercased()
                if attempt < 2 && !msg.contains("timed out") && (msg.contains("connection") || msg.contains("aborted") || msg.contains("reset")) {
                    usleep(250_000)
                    continue
                }
                break
            }
            let context = asDict(ctx["context"]) ?? [:]
            let client = asDict(context["client"]) ?? [:]
            var body = payload
            body["context"] = context
            let cookies = CookieStore.readYoutube()
            var headers: [String: String] = [
                "User-Agent": webUA,
                "Content-Type": "application/json",
                "Accept": "application/json",
                "Accept-Language": "ru-RU,ru;q=0.9,en;q=0.8",
                "Origin": base,
                "Referer": base + "/",
                "Cookie": CookieStore.header(cookies),
                "X-Goog-Api-Format-Version": "2",
                "X-YouTube-Client-Name": strVal(client["clientName"]) == "WEB_REMIX" ? "67" : "1",
                "X-YouTube-Client-Version": strVal(client["clientVersion"])
            ]
            let vd = strVal(client["visitorData"])
            if !vd.isEmpty { headers["X-Goog-Visitor-Id"] = vd }
            for (k, v) in authHeaders(cookies) { headers[k] = v }
            let key = strVal(ctx["key"]).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            guard let url = URL(string: apiBase + endpoint + "?key=" + key + "&prettyPrint=false") else {
                lastErr = tonError("bad api url")
                break
            }
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
                lastErr = tonError("bad body")
                break
            }
            do {
                let (status, data) = try httpSync(url, data: bodyData, headers: headers, timeout: timeout)
                if status == 400 || status == 401 || status == 403 {
                    lastErr = tonError("HTTP \(status)")
                    if !force { force = true; continue }
                    break
                }
                if status >= 400 {
                    lastErr = tonError("HTTP \(status)")
                    break
                }
                if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    return obj
                }
                lastErr = tonError("unexpected response")
            } catch {
                lastErr = error
                let msg = error.localizedDescription.lowercased()
                if attempt < 2 && !msg.contains("timed out") && (msg.contains("connection") || msg.contains("aborted") || msg.contains("reset") || msg.contains("temporarily")) {
                    usleep(250_000)
                    continue
                }
                break
            }
        }
        throw lastErr ?? tonError("empty response")
    }

    // MARK: - Разбор ответов InnerTube

    private func runsText(_ obj: Any?) -> String {
        guard let obj = obj, !(obj is NSNull) else { return "" }
        if let s = obj as? String { return s }
        if let d = obj as? [String: Any] {
            if let st = d["simpleText"] as? String { return st }
            if let runs = d["runs"] as? [Any] {
                return runs.compactMap { ($0 as? [String: Any])?["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private func cleanText(_ s: String) -> String {
        let r = s.replacingOccurrences(of: "•", with: "·")
        return r.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func deepText(_ obj: Any?, _ key: String, _ depth: Int = 0) -> String {
        if depth > 7 || obj == nil || obj is NSNull { return "" }
        if let d = obj as? [String: Any] {
            if let v = d[key] {
                let t = runsText(v)
                if !t.isEmpty { return t }
            }
            for (_, v) in d {
                let t = deepText(v, key, depth + 1)
                if !t.isEmpty { return t }
            }
        } else if let a = obj as? [Any] {
            for v in a {
                let t = deepText(v, key, depth + 1)
                if !t.isEmpty { return t }
            }
        }
        return ""
    }

    private func thumb(_ obj: Any?) -> String {
        guard let d = obj as? [String: Any] else { return "" }
        var thumbs: [Any]?
        for key in ["thumbnailRenderer", "thumbnail"] {
            guard let v = d[key] as? [String: Any] else { continue }
            if let mt = v["musicThumbnailRenderer"] as? [String: Any] {
                let th = asDict(mt["thumbnail"])?["thumbnails"] as? [Any] ?? []
                if !th.isEmpty { thumbs = th; break }
            }
            if let th = v["thumbnails"] as? [Any], !th.isEmpty { thumbs = th; break }
        }
        if let arr = thumbs {
            for x in arr.reversed() {
                if let u = (x as? [String: Any])?["url"] as? String, !u.isEmpty { return u }
            }
        }
        return ""
    }

    private func navInfo(_ navIn: Any?, fallbackType: String = "", depth: Int = 0) -> [String: String] {
        var kind = ""
        var url = ""
        var vid = ""
        var channelId = ""
        guard let nav = navIn as? [String: Any], depth < 4 else {
            return ["kind": "", "url": "", "video_id": "", "channel_id": ""]
        }
        if let we = nav["watchEndpoint"] as? [String: Any], let v = we["videoId"] as? String, !v.isEmpty {
            vid = v
            kind = (fallbackType.contains("Видео") || fallbackType.contains("Video")) ? "video" : "song"
            url = "https://music.youtube.com/watch?v=" + vid
        }
        if let be = nav["browseEndpoint"] as? [String: Any] {
            let bid = strVal(be["browseId"])
            let canonical = strVal(be["canonicalBaseUrl"])
            if bid.hasPrefix("VL") {
                kind = "playlist"
                url = "https://music.youtube.com/playlist?list=" + String(bid.dropFirst(2))
            } else if bid.hasPrefix("MPRE") || bid.hasPrefix("MPLA") {
                kind = "album"
                url = "https://music.youtube.com/browse/" + bid
            } else if bid.hasPrefix("UC") || canonical.hasPrefix("/channel/") {
                kind = "artist"
                if bid.hasPrefix("UC") {
                    channelId = bid
                } else {
                    let tail = canonical.components(separatedBy: "/channel/").last ?? ""
                    channelId = tail.components(separatedBy: "/").first ?? ""
                }
                url = "https://music.youtube.com/channel/" + channelId
            } else if !canonical.isEmpty {
                url = "https://music.youtube.com/" + (canonical.hasPrefix("/") ? String(canonical.dropFirst()) : canonical)
                if canonical.contains("playlist?list=") {
                    kind = "playlist"
                } else if canonical.contains("browse/MPRE") || canonical.contains("browse/MPLA") {
                    kind = "album"
                } else if canonical.contains("channel/") {
                    kind = "artist"
                    channelId = (canonical.components(separatedBy: "channel/").last ?? "").components(separatedBy: "/").first ?? ""
                }
            }
        }
        if url.isEmpty, let cm = nav["commandMetadata"] as? [String: Any],
           let wcm = cm["webCommandMetadata"] as? [String: Any] {
            var u = strVal(wcm["url"])
            if u.hasPrefix("/") { u.removeFirst() }
            if !u.isEmpty {
                if u.contains("watch") {
                    if let m = firstMatch(u, "[?&]v=([A-Za-z0-9_-]{11})") {
                        vid = m
                        kind = "song"
                        url = "https://music.youtube.com/watch?v=" + vid
                    }
                } else if u.contains("browse/") || u.contains("playlist") || u.contains("channel/") {
                    let n2: [String: Any] = ["browseEndpoint": ["canonicalBaseUrl": "/" + u]]
                    let info2 = navInfo(n2, fallbackType: fallbackType, depth: depth + 1)
                    if kind.isEmpty { kind = info2["kind"] ?? "" }
                    if url.isEmpty { url = info2["url"] ?? "" }
                    if channelId.isEmpty { channelId = info2["channel_id"] ?? "" }
                }
            }
        }
        return ["kind": kind, "url": url, "video_id": vid, "channel_id": channelId]
    }

    private func itemNav(_ it: [String: Any]) -> Any? {
        if let ne = it["navigationEndpoint"] as? [String: Any] { return ne }
        if let fc = it["flexColumns"] as? [Any], let first = fc.first as? [String: Any],
           let col = first["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
           let runs = asDict(col["text"])?["runs"] as? [Any] {
            for r in runs {
                if let d = r as? [String: Any], let ne = d["navigationEndpoint"] as? [String: Any] { return ne }
            }
        }
        if let runs = asDict(it["title"])?["runs"] as? [Any] {
            for r in runs {
                if let d = r as? [String: Any], let ne = d["navigationEndpoint"] as? [String: Any] { return ne }
            }
        }
        return nil
    }

    private func parseTwoRow(_ it: [String: Any]) -> [String: Any]? {
        let title = cleanText(runsText(it["title"]))
        if title.isEmpty { return nil }
        let sub = cleanText(runsText(it["subtitle"]))
        let info = navInfo(itemNav(it))
        let kind = info["kind"] ?? ""
        let url = info["url"] ?? ""
        let vid = info["video_id"] ?? ""
        if url.isEmpty { return nil }
        return ["title": title, "sub": sub, "img": thumb(it), "kind": kind, "url": url, "video_id": vid, "channel_id": info["channel_id"] ?? ""]
    }

    private func respFields(_ it: [String: Any]) -> (String, String, String, String) {
        var title = ""
        var subText = ""
        let cols = asArr(it["flexColumns"]) ?? []
        if let c0 = cols.first as? [String: Any],
           let t = asDict(c0["musicResponsiveListItemFlexColumnRenderer"])?["text"] {
            title = runsText(t)
        }
        if cols.count > 1, let c1 = cols[1] as? [String: Any],
           let t = asDict(c1["musicResponsiveListItemFlexColumnRenderer"])?["text"] {
            subText = runsText(t)
        }
        title = cleanText(title)
        subText = cleanText(subText)
        let parts = subText.components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let typ = parts.first ?? ""
        let rest = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : ""
        return (title, typ, rest, subText)
    }

    private func durationFrom(_ it: [String: Any], subText: String) -> Int {
        var texts: [String] = []
        for group in ["fixedColumns", "flexColumns"] {
            for col in asArr(it[group]) ?? [] {
                guard let cd = col as? [String: Any] else { continue }
                for (_, v) in cd {
                    guard let vd = v as? [String: Any] else { continue }
                    if let t = asDict(vd["text"]) {
                        texts.append(runsText(t))
                        if let st = t["simpleText"] as? String { texts.append(st) }
                    }
                }
            }
        }
        if !subText.isEmpty { texts.append(subText) }
        for txt in texts {
            if let m = firstMatch(txt, "(?:^|[^\\d])(\\d{1,2}:\\d{2}(?::\\d{2})?)(?:[^\\d]|$)") {
                let ps = m.components(separatedBy: ":")
                if ps.count == 3, let h = Int(ps[0]), let mi = Int(ps[1]), let s = Int(ps[2]) {
                    return h * 3600 + mi * 60 + s
                }
                if ps.count == 2, let mi = Int(ps[0]), let s = Int(ps[1]) {
                    return mi * 60 + s
                }
            }
        }
        return 0
    }

    private func parseResponsive(_ it: [String: Any], forSearch: Bool) -> [String: Any]? {
        let (title, typ, rest, subText) = respFields(it)
        if title.isEmpty { return nil }
        let info = navInfo(itemNav(it), fallbackType: typ)
        var kind = info["kind"] ?? ""
        var url = info["url"] ?? ""
        var vid = info["video_id"] ?? ""
        if vid.isEmpty { vid = strVal(asDict(it["playlistItemData"])?["videoId"]) }
        if vid.isEmpty, let ov = it["overlay"], JSONSerialization.isValidJSONObject(ov),
           let d = try? JSONSerialization.data(withJSONObject: ov),
           let s = String(data: d, encoding: .utf8),
           let m = firstMatch(s, "\"videoId\":\"([A-Za-z0-9_-]{11})\"") {
            vid = m
        }
        if url.isEmpty && !vid.isEmpty {
            kind = (typ.contains("Видео") || typ.contains("Video")) ? "video" : "song"
            url = "https://music.youtube.com/watch?v=" + vid
        }
        if url.isEmpty { return nil }
        let chId = info["channel_id"] ?? ""
        if forSearch {
            var subOut = rest
            if (kind == "song" || kind == "video") && subOut.isEmpty {
                subOut = subText.components(separatedBy: "·")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && $0 != typ && $0.range(of: "^\\d+:\\d{2}$", options: .regularExpression) == nil }
                    .joined(separator: " · ")
            }
            return ["title": title, "sub": subOut, "type": typ, "img": thumb(it), "kind": kind, "url": url, "video_id": vid, "channel_id": chId]
        }
        var sub = subText
        if !rest.isEmpty && (kind == "song" || kind == "video") {
            sub = ["Песня", "Song", "Видео", "Video", "Трек"].contains(typ) ? rest : subText
        }
        let dur = durationFrom(it, subText: subText)
        if kind == "song" || kind == "video" {
            sub = sub.replacingOccurrences(of: "\\s*·\\s*\\d+:\\d{2}$", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        return ["title": title, "sub": sub, "dur": dur, "img": thumb(it), "kind": kind, "url": url, "video_id": vid, "channel_id": chId]
    }

    private func iterRenderers(_ node: Any?, keys: [String], _ out: inout [[String: Any]]) {
        guard let node = node, !(node is NSNull) else { return }
        if let d = node as? [String: Any] {
            for k in keys {
                if let v = d[k] as? [String: Any], !v.isEmpty { out.append(v) }
            }
            for (_, v) in d { iterRenderers(v, keys: keys, &out) }
        } else if let a = node as? [Any] {
            for v in a { iterRenderers(v, keys: keys, &out) }
        }
    }

    private func parseShelf(_ sh: [String: Any], forSearch: Bool) -> (String, [[String: Any]]) {
        var title = cleanText(deepText(sh["header"], "title"))
        if title.isEmpty { title = cleanText(deepText(sh, "title")) }
        var contents: [Any] = []
        if let arr = sh["contents"] as? [Any] { contents = arr }
        else if let d = sh["contents"] as? [String: Any] { contents = [d] }
        var items: [[String: Any]] = []
        for c in contents {
            guard let cd = c as? [String: Any] else { continue }
            if let r = cd["musicTwoRowItemRenderer"] as? [String: Any] {
                if let it = parseTwoRow(r) { items.append(it) }
            } else if let r = cd["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let it = parseResponsive(r, forSearch: forSearch) { items.append(it) }
            } else if let r = cd["musicMultiRowListItemRenderer"] as? [String: Any] {
                var fake: [String: Any] = [:]
                for k in ["flexColumns", "thumbnail", "navigationEndpoint", "title", "subtitle"] {
                    if let v = r[k] { fake[k] = v }
                }
                if let it = parseResponsive(fake, forSearch: forSearch) { items.append(it) }
            }
        }
        return (title, items)
    }

    private func walkShelves(_ node: Any?, _ out: inout [[String: Any]], forSearch: Bool) {
        guard let node = node, !(node is NSNull) else { return }
        if let d = node as? [String: Any] {
            var handled = false
            if let sh = d["musicCarouselShelfRenderer"] as? [String: Any] {
                let (title, items) = parseShelf(sh, forSearch: forSearch)
                if !items.isEmpty { out.append(["title": title, "items": items]) }
                handled = true
            } else if let sh = d["musicShelfRenderer"] as? [String: Any] {
                let (title, items) = parseShelf(sh, forSearch: forSearch)
                if !items.isEmpty { out.append(["title": title, "items": items]) }
                handled = true
            }
            if !handled {
                for (_, v) in d { walkShelves(v, &out, forSearch: forSearch) }
            }
        } else if let a = node as? [Any] {
            for v in a { walkShelves(v, &out, forSearch: forSearch) }
        }
    }

    private func topContinuation(_ res: [String: Any]) -> String {
        var sls: [[String: Any]] = []
        iterRenderers(res, keys: ["sectionListRenderer", "sectionListContinuation"], &sls)
        for sl in sls {
            var conts: [Any] = []
            if let a = sl["continuations"] as? [Any] { conts = a }
            else if let d = sl["continuations"] as? [String: Any] { conts = [d] }
            for c in conts {
                guard let cd = c as? [String: Any] else { continue }
                let ncd = asDict(cd["nextContinuationData"]) ?? [:]
                var tok = strVal(ncd["continuation"])
                if tok.isEmpty { tok = strVal(ncd["token"]) }
                if tok.isEmpty { tok = strVal(cd["continuation"]) }
                if !tok.isEmpty { return tok }
            }
            var contents: [Any] = []
            if let a = sl["contents"] as? [Any] { contents = a }
            else if let d = sl["contents"] as? [String: Any] { contents = [d] }
            for c in contents {
                guard let cd = c as? [String: Any], let cir = cd["continuationItemRenderer"] as? [String: Any] else { continue }
                let contEp = asDict(cir["continuationEndpoint"]) ?? [:]
                var tok = strVal(asDict(contEp["continuationCommand"])?["token"])
                if tok.isEmpty {
                    let btn = asDict(asDict(cir["button"])?["buttonRenderer"]) ?? [:]
                    let cmd = asDict(btn["command"]) ?? [:]
                    tok = strVal(asDict(cmd["continuationCommand"])?["token"])
                }
                if !tok.isEmpty { return tok }
            }
        }
        return ""
    }

    private func shelfContinuation(_ sh: [String: Any]) -> String {
        var conts: [Any] = []
        if let a = sh["continuations"] as? [Any] { conts = a }
        else if let d = sh["continuations"] as? [String: Any] { conts = [d] }
        for c in conts {
            guard let cd = c as? [String: Any] else { continue }
            let ncd = asDict(cd["nextContinuationData"]) ?? [:]
            var tok = strVal(ncd["continuation"])
            if tok.isEmpty { tok = strVal(ncd["token"]) }
            if tok.isEmpty { tok = strVal(cd["continuation"]) }
            if !tok.isEmpty { return tok }
        }
        var cirs: [[String: Any]] = []
        iterRenderers(sh, keys: ["continuationItemRenderer"], &cirs)
        for cir in cirs {
            let tok = strVal(asDict(asDict(cir["continuationEndpoint"])?["continuationCommand"])?["token"])
            if !tok.isEmpty { return tok }
        }
        return ""
    }

    private func findAnyCont(_ node: Any?) -> String {
        guard let node = node, !(node is NSNull) else { return "" }
        if let d = node as? [String: Any] {
            if let cir = d["continuationItemRenderer"] as? [String: Any] {
                let tok = strVal(asDict(asDict(cir["continuationEndpoint"])?["continuationCommand"])?["token"])
                if !tok.isEmpty { return tok }
            }
            if let ncd = d["nextContinuationData"] as? [String: Any] {
                var tok = strVal(ncd["continuation"])
                if tok.isEmpty { tok = strVal(ncd["token"]) }
                if !tok.isEmpty { return tok }
            }
            for (_, v) in d {
                let t = findAnyCont(v)
                if !t.isEmpty { return t }
            }
        } else if let a = node as? [Any] {
            for v in a {
                let t = findAnyCont(v)
                if !t.isEmpty { return t }
            }
        }
        return ""
    }

    private func dedupeShelves(_ shelves: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for s in shelves {
            let title = strVal(s["title"])
            if title.isEmpty { continue }
            let key = title.lowercased()
            if seen.contains(key) { continue }
            let items = asDictArr(s["items"])
            if items.isEmpty { continue }
            seen.insert(key)
            out.append(["title": title, "items": Array(items.prefix(20))])
            if out.count >= 26 { break }
        }
        return out
    }

    private func uploaderFrom(_ sub: String) -> String {
        let parts = sub.components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for p in parts {
            if p.range(of: "^\\d{1,2}:\\d{2}(?::\\d{2})?$", options: .regularExpression) != nil { continue }
            if ["Песня", "Song", "Видео", "Video", "Трек", "Альбом", "Album", "Сингл", "Single", "EP"].contains(p) { continue }
            if p.range(of: "(прослуш|просмотр|млн|млрд|тыс)", options: [.regularExpression, .caseInsensitive]) != nil { continue }
            return p
        }
        return parts.first ?? ""
    }

    private func durationFromSub(_ sub: String) -> Int {
        if let m = firstMatch(sub, "(?:^|[^\\d])(\\d{1,2}:\\d{2}(?::\\d{2})?)(?:[^\\d]|$)") {
            let ps = m.components(separatedBy: ":")
            if ps.count == 3, let h = Int(ps[0]), let mi = Int(ps[1]), let s = Int(ps[2]) { return h * 3600 + mi * 60 + s }
            if ps.count == 2, let mi = Int(ps[0]), let s = Int(ps[1]) { return mi * 60 + s }
        }
        return 0
    }

    // MARK: - Публичные методы (аналоги inner.py)

    func homeFirst() throws -> [String: Any] {
        let res = try post("browse", ["browseId": "FEmusic_home"], timeout: 12)
        var shelves: [[String: Any]] = []
        walkShelves(res, &shelves, forSearch: false)
        return ["results": dedupeShelves(shelves), "next": topContinuation(res)]
    }

    func homeMore(token: String) throws -> [String: Any] {
        let tok = token.trimmingCharacters(in: .whitespaces)
        if tok.isEmpty { return ["results": [], "next": ""] }
        let res = try post("browse", ["continuation": tok], timeout: 10)
        var shelves: [[String: Any]] = []
        walkShelves(res, &shelves, forSearch: false)
        var nxt = topContinuation(res)
        if nxt == tok { nxt = "" }
        return ["results": dedupeShelves(shelves), "next": nxt]
    }

    func home() throws -> [String: Any] {
        let first = try homeFirst()
        var shelves = asDictArr(first["results"])
        var token = strVal(first["next"])
        var page = 0
        while !token.isEmpty && page < 14 && shelves.count < 16 {
            page += 1
            guard let more = try? homeMore(token: token) else { break }
            shelves = dedupeShelves(shelves + asDictArr(more["results"]))
            let nxt = strVal(more["next"])
            if nxt.isEmpty || nxt == token { break }
            token = nxt
        }
        return ["results": shelves]
    }

    func searchItems(_ q: String, limit: Int = 60, offset: Int = 0) throws -> [[String: Any]] {
        let query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return [] }
        let res = try post("search", ["query": query], timeout: 12)
        var shelves: [[String: Any]] = []
        walkShelves(res, &shelves, forSearch: true)
        var items: [[String: Any]] = []
        var seen = Set<String>()
        for s in shelves {
            for it in asDictArr(s["items"]) {
                let key = strVal(it["kind"]) + "|" + strVal(it["url"]) + "|" + strVal(it["title"])
                if seen.contains(key) { continue }
                seen.insert(key)
                items.append(it)
                if items.count >= 80 { break }
            }
            if items.count >= 80 { break }
        }
        if items.isEmpty {
            var rs: [[String: Any]] = []
            iterRenderers(res, keys: ["musicResponsiveListItemRenderer"], &rs)
            for r in rs {
                guard let parsed = parseResponsive(r, forSearch: true) else { continue }
                let k = strVal(parsed["kind"]) + "|" + strVal(parsed["url"]) + "|" + strVal(parsed["title"])
                if seen.contains(k) { continue }
                seen.insert(k)
                items.append(parsed)
                if items.count >= 40 { break }
            }
        }
        let start = max(0, min(offset, items.count))
        let end = max(start, min(items.count, offset + max(0, limit)))
        return Array(items[start..<end])
    }

    /// Плоский список треков для /api/search и /api/wave.
    func searchTracks(_ q: String, limit: Int = 20, offset: Int = 0) throws -> [[String: Any]] {
        let items = try searchItems(q, limit: 80, offset: 0)
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for it in items {
            let kind = strVal(it["kind"])
            if kind != "song" && kind != "video" { continue }
            let vid = strVal(it["video_id"])
            if vid.isEmpty || seen.contains(vid) { continue }
            seen.insert(vid)
            let sub = strVal(it["sub"])
            var dur = durationFromSub(sub)
            if dur == 0 { dur = intVal(it["dur"]) }
            var img = strVal(it["img"])
            if img.isEmpty { img = "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg" }
            out.append([
                "video_id": vid,
                "title": strVal(it["title"]),
                "uploader": uploaderFrom(sub),
                "duration": Double(dur),
                "thumbnail": img,
                "channel_id": strVal(it["channel_id"])
            ])
        }
        let start = max(0, min(offset, out.count))
        let end = max(start, min(out.count, offset + max(0, limit)))
        return Array(out[start..<end])
    }

    func searchPlaylists(_ q: String, limit: Int = 12) throws -> [[String: Any]] {
        let items = try searchItems(q, limit: 80, offset: 0)
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for it in items {
            if strVal(it["kind"]) != "playlist" { continue }
            let url = strVal(it["url"])
            if url.isEmpty || seen.contains(url) { continue }
            seen.insert(url)
            out.append([
                "playlist_id": url,
                "title": strVal(it["title"]),
                "author": strVal(it["sub"]),
                "thumbnail": strVal(it["img"]),
                "track_count": 0,
                "source": "youtube"
            ])
            if out.count >= limit { break }
        }
        return out
    }

    func rate(videoId: String, rating: Int) {
        let vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        if vid.isEmpty { return }
        let ep: String
        if rating > 0 { ep = "like/like" }
        else if rating < 0 { ep = "like/dislike" }
        else { ep = "like/removelike" }
        _ = try? post(ep, ["target": ["videoId": vid]], timeout: 8)
    }

    private func browsePlaylistId(_ value: String) -> String {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if s.contains("list="), let m = firstMatch(s, "[?&]list=([A-Za-z0-9_-]+)") { return "VL" + m }
        if s.contains("browse/"), let m = firstMatch(s, "browse/([A-Za-z0-9_-]+)") { return m }
        if s.hasPrefix("VL") { return s }
        if s.hasPrefix("MPRE") || s.hasPrefix("MPLA") { return s }
        if s.hasPrefix("RD") { return "VL" + s }
        if s.range(of: "^[A-Za-z0-9_-]{10,}$", options: .regularExpression) != nil { return "VL" + s }
        return ""
    }

    private func extractTitle(_ res: [String: Any]) -> String {
        for rk in ["musicDetailHeaderRenderer", "musicEditablePlaylistDetailHeaderRenderer", "musicResponsiveHeaderRenderer", "musicVisualHeaderRenderer", "musicHeaderRenderer"] {
            var rs: [[String: Any]] = []
            iterRenderers(res, keys: [rk], &rs)
            for r in rs {
                let t = cleanText(deepText(r, "title"))
                if !t.isEmpty { return t }
            }
        }
        let t = cleanText(deepText(res["microformat"], "title"))
        if !t.isEmpty { return t }
        return cleanText(deepText(res["header"], "title"))
    }

    func playlist(value: String, limit: Int = 100) throws -> [String: Any] {
        let browseId = browsePlaylistId(value)
        if browseId.isEmpty { return ["title": "", "results": []] }
        let res = try post("browse", ["browseId": browseId], timeout: 14)
        let title = extractTitle(res)
        var rows: [[String: Any]] = []
        var token = ""
        var page = 0
        var curRes = res
        while true {
            var shelves: [[String: Any]] = []
            iterRenderers(curRes, keys: ["musicPlaylistShelfRenderer", "musicPlaylistShelfContinuation", "musicShelfRenderer", "musicShelfContinuation"], &shelves)
            for sh in shelves {
                let (_, items) = parseShelf(sh, forSearch: false)
                for it in items {
                    if !strVal(it["video_id"]).isEmpty { rows.append(it) }
                }
                let tok = shelfContinuation(sh)
                if !tok.isEmpty { token = tok }
            }
            if token.isEmpty {
                token = topContinuation(curRes)
                if page > 0 { token = findAnyCont(curRes) }
            }
            if token.isEmpty || page >= 6 || rows.count >= limit { break }
            page += 1
            guard let next = try? post("browse", ["continuation": token], timeout: 10) else { break }
            curRes = next
            token = ""
        }
        if rows.isEmpty {
            var rs: [[String: Any]] = []
            iterRenderers(res, keys: ["musicResponsiveListItemRenderer"], &rs)
            for r in rs {
                if let p = parseResponsive(r, forSearch: false), !strVal(p["video_id"]).isEmpty { rows.append(p) }
            }
        }
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for it in rows {
            let vid = strVal(it["video_id"])
            if vid.isEmpty || seen.contains(vid) { continue }
            seen.insert(vid)
            let rawSub = strVal(it["sub"])
            let parts = rawSub.components(separatedBy: "·")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var uploader = ""
            for p in parts {
                if p.range(of: "^\\d+:\\d{2}(?::\\d{2})?$", options: .regularExpression) != nil { continue }
                if ["Песня", "Song", "Видео", "Video", "Трек", "Альбом", "Album"].contains(p) { continue }
                if p.range(of: "(прослуш|просмотр|млн|млрд|тыс)", options: [.regularExpression, .caseInsensitive]) != nil { continue }
                uploader = p
                break
            }
            if uploader.isEmpty { uploader = parts.first ?? "" }
            let dur = intVal(it["dur"])
            var img = strVal(it["img"])
            if img.isEmpty { img = "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg" }
            out.append([
                "video_id": vid,
                "title": strVal(it["title"]),
                "uploader": uploader,
                "duration": Double(dur),
                "thumbnail": img,
                "channel_id": ""
            ])
            if out.count >= limit { break }
        }
        return ["title": title, "results": out]
    }

    /// Треки канала (используется для /api/playlist?url=yt:channel:<id>).
    func channelTracks(channelId: String, limit: Int = 100) throws -> [String: Any] {
        let cid = channelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if cid.isEmpty || cid.hasPrefix("http") { return ["title": "", "results": []] }
        let res = try post("browse", ["browseId": cid], timeout: 14)
        let title = extractTitle(res)
        var shelves: [[String: Any]] = []
        walkShelves(res, &shelves, forSearch: false)
        var rows: [[String: Any]] = []
        for s in shelves {
            for it in asDictArr(s["items"]) {
                if !strVal(it["video_id"]).isEmpty { rows.append(it) }
            }
        }
        if rows.isEmpty {
            var rs: [[String: Any]] = []
            iterRenderers(res, keys: ["musicResponsiveListItemRenderer"], &rs)
            for r in rs {
                if let p = parseResponsive(r, forSearch: false), !strVal(p["video_id"]).isEmpty { rows.append(p) }
            }
        }
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for it in rows {
            let vid = strVal(it["video_id"])
            if vid.isEmpty || seen.contains(vid) { continue }
            seen.insert(vid)
            let sub = strVal(it["sub"])
            var dur = intVal(it["dur"])
            if dur == 0 { dur = durationFromSub(sub) }
            var img = strVal(it["img"])
            if img.isEmpty { img = "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg" }
            out.append([
                "video_id": vid,
                "title": strVal(it["title"]),
                "uploader": uploaderFrom(sub),
                "duration": Double(dur),
                "thumbnail": img,
                "channel_id": cid
            ])
            if out.count >= limit { break }
        }
        return ["title": title, "results": out]
    }

    // MARK: - Поток (audio stream)

    private struct PlayerClient {
        let name: String
        let id: String
        let version: String
        let ua: String
        let client: [String: Any]
    }

    private let playerClients: [PlayerClient] = [
        PlayerClient(
            name: "ANDROID_VR", id: "28", version: "1.60.19",
            ua: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            client: [
                "clientName": "ANDROID_VR", "clientVersion": "1.60.19", "deviceMake": "Oculus",
                "deviceModel": "Quest 3", "androidSdkVersion": 32, "osName": "Android",
                "osVersion": "12L", "hl": "ru", "gl": "RU"
            ]
        ),
        PlayerClient(
            name: "IOS", id: "5", version: "20.10.4",
            ua: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            client: [
                "clientName": "IOS", "clientVersion": "20.10.4", "deviceMake": "Apple",
                "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82",
                "hl": "ru", "gl": "RU"
            ]
        )
    ]

    /// AVPlayer не умеет webm/opus, поэтому при наличии m4a берём только его.
    private func pickAudioFormat(_ formats: [[String: Any]], quality: String) -> [String: Any]? {
        var audio: [(br: Int, isMp4: Bool, f: [String: Any])] = []
        for f in formats {
            let url = strVal(f["url"])
            let mime = strVal(f["mimeType"]).lowercased()
            if url.isEmpty || !mime.hasPrefix("audio/") { continue }
            let avg = intVal(f["averageBitrate"])
            let br = avg > 0 ? avg : intVal(f["bitrate"])
            audio.append((br, mime.contains("audio/mp4"), f))
        }
        if audio.isEmpty { return nil }
        let mp4 = audio.filter { $0.isMp4 }
        let pool = mp4.isEmpty ? audio : mp4
        let q = quality.lowercased()
        if q == "low" {
            let viable = pool.filter { $0.br >= 40000 }
            let list = (viable.isEmpty ? pool : viable).sorted { $0.br < $1.br }
            return list.first?.f
        }
        if q == "mid" {
            let list = pool.sorted { abs($0.br - 128000) < abs($1.br - 128000) }
            return list.first?.f
        }
        let list = pool.sorted { $0.br > $1.br }
        return list.first?.f
    }

    func resolveStream(videoId: String, quality: String) throws -> [String: Any] {
        var vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        if vid.hasPrefix("http") {
            vid = firstMatch(vid, "[?&]v=([A-Za-z0-9_-]{11})") ?? ""
        }
        if vid.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) == nil {
            throw tonError("invalid video_id")
        }
        var lastErr: Error?
        for cfg in playerClients {
            let payload: [String: Any] = [
                "videoId": vid,
                "context": ["client": cfg.client],
                "contentCheckOk": true,
                "racyCheckOk": true
            ]
            let headers: [String: String] = [
                "User-Agent": cfg.ua,
                "Content-Type": "application/json",
                "Accept": "application/json",
                "X-YouTube-Client-Name": cfg.id,
                "X-YouTube-Client-Version": cfg.version,
                "X-Goog-Api-Format-Version": "2"
            ]
            do {
                guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"),
                      let body = try? JSONSerialization.data(withJSONObject: payload) else {
                    throw tonError("bad request")
                }
                let (status, data) = try httpSync(url, data: body, headers: headers, timeout: 6)
                if status >= 400 { throw tonError("HTTP \(status)") }
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw tonError("bad player response")
                }
                let pstatus = strVal(asDict(obj["playabilityStatus"])?["status"])
                if pstatus != "OK" {
                    lastErr = tonError("status=" + pstatus)
                    continue
                }
                let sd = asDict(obj["streamingData"]) ?? [:]
                guard let chosen = pickAudioFormat(asDictArr(sd["adaptiveFormats"]), quality: quality) else {
                    lastErr = tonError("no direct audio format")
                    continue
                }
                let vd = asDict(obj["videoDetails"]) ?? [:]
                let mime = strVal(chosen["mimeType"]).lowercased()
                let ext = mime.contains("mp4") ? "m4a" : (mime.contains("webm") ? "webm" : "")
                let avg = doubleVal(chosen["averageBitrate"])
                let br = (avg > 0 ? avg : doubleVal(chosen["bitrate"])) / 1000.0
                return [
                    "url": strVal(chosen["url"]),
                    "ua": cfg.ua,
                    "ext": ext,
                    "abr": (br * 10).rounded() / 10,
                    "title": strVal(vd["title"]),
                    "uploader": strVal(vd["author"]),
                    "duration": doubleVal(vd["lengthSeconds"]),
                    "thumbnail": "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg",
                    "client": "inner_" + cfg.name.lowercased()
                ]
            } catch {
                lastErr = error
                continue
            }
        }
        throw lastErr ?? tonError("inner resolve failed")
    }
}
