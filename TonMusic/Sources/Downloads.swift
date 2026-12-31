import Foundation

/// Скачивание треков в Documents/Downloads, локальные файлы, правка тегов (через override).
final class DownloadsService {
    static let shared = DownloadsService()

    private let lock = NSLock()
    private var localIndex: [Int: URL] = [:]

    private init() {}

    static func fnvId(_ s: String) -> Int {
        var hash: UInt32 = 2166136261
        for b in s.utf8 {
            hash ^= UInt32(b)
            hash = hash &* 16777619
        }
        return Int(hash & 0x7fffffff)
    }

    private func audioFiles() -> [URL] {
        let exts: Set<String> = ["m4a", "mp3", "aac", "wav", "flac", "ogg", "opus", "aiff", "aif"]
        var out: [URL] = []
        for dir in [Settings.shared.downloadsDir, Settings.shared.musicDir] {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for u in items {
                if exts.contains(u.pathExtension.lowercased()) { out.append(u) }
            }
        }
        return out.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func localOverrides() -> [String: Any] {
        guard let d = Settings.shared.localTags.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return obj
    }

    func listLocalMusic() -> String {
        let overrides = localOverrides()
        var arr: [[String: Any]] = []
        var idx: [Int: URL] = [:]
        for u in audioFiles() {
            let id = DownloadsService.fnvId(u.lastPathComponent)
            idx[id] = u
            let base = u.deletingPathExtension().lastPathComponent
            let ov = overrides[String(id)] as? [String: Any] ?? [:]
            let title = strVal(ov["title"]).isEmpty ? base : strVal(ov["title"])
            arr.append([
                "id": id,
                "uri": u.absoluteString,
                "title": title,
                "artist": strVal(ov["artist"]),
                "duration": 0.0,
                "album": strVal(ov["album"])
            ])
        }
        lock.lock()
        localIndex = idx
        lock.unlock()
        return jsonString(arr)
    }

    func updateTags(id: Int, title: String, artist: String, album: String) -> String {
        var all = localOverrides()
        all[String(id)] = [
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "artist": artist.trimmingCharacters(in: .whitespacesAndNewlines),
            "album": album.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        Settings.shared.localTags = jsonString(all)
        return "ok"
    }

    func deleteLocal(id: Int) -> Bool {
        _ = listLocalMusic()
        lock.lock()
        let url = localIndex[id]
        lock.unlock()
        guard let u = url else { return false }
        do {
            try FileManager.default.removeItem(at: u)
            return true
        } catch {
            return false
        }
    }

    private func safeFileName(_ title: String, videoId: String) -> String {
        var base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = videoId }
        base = base.replacingOccurrences(of: "[\\\\/:*?\"<>|\\r\\n\\t]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.count > 80 { base = String(base.prefix(80)).trimmingCharacters(in: .whitespaces) }
        if base.isEmpty { base = videoId }
        return base
    }

    func download(videoId: String, title: String, uploader: String, completion: @escaping ([String: Any]) -> Void) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? videoId : title
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let info = try StreamResolver.shared.resolve(id: videoId)
                guard let url = URL(string: info.url) else {
                    completion(["video_id": videoId, "title": name, "status": "error"])
                    return
                }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                if !info.ua.isEmpty { req.setValue(info.ua, forHTTPHeaderField: "User-Agent") }
                let task = URLSession.shared.downloadTask(with: req) { tmp, _, err in
                    var result: [String: Any] = ["video_id": videoId, "title": name, "status": "error"]
                    defer { completion(result) }
                    guard let tmp = tmp, err == nil, let self = self else { return }
                    let safe = self.safeFileName(name, videoId: videoId)
                    let dest = Settings.shared.downloadsDir.appendingPathComponent(safe + ".m4a")
                    do {
                        if FileManager.default.fileExists(atPath: dest.path) {
                            try? FileManager.default.removeItem(at: dest)
                        }
                        try FileManager.default.moveItem(at: tmp, to: dest)
                        result["status"] = "done"
                        result["uri"] = dest.absoluteString
                    } catch {
                        result["status"] = "error"
                    }
                }
                task.resume()
            } catch {
                completion(["video_id": videoId, "title": name, "status": "error"])
            }
        }
    }
}
