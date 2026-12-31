import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite-хранилище: лайки, история, очередь, состояние и кэш ответов API.
/// Схема совпадает с Android-версией (ton.db).
final class Database {
    static let shared = Database()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "app.ton.player.db")

    private init() {
        open()
    }

    private func open() {
        let path = Settings.shared.dbURL.path
        if sqlite3_open(path, &db) != SQLITE_OK {
            db = nil
            return
        }
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")
        exec("CREATE TABLE IF NOT EXISTS liked (video_id TEXT PRIMARY KEY, title TEXT, uploader TEXT, thumbnail TEXT, duration REAL, created_at INTEGER)")
        exec("CREATE TABLE IF NOT EXISTS history (video_id TEXT PRIMARY KEY, title TEXT, uploader TEXT, thumbnail TEXT, duration REAL, position REAL, completed INTEGER, started_at INTEGER, updated_at INTEGER, plays INTEGER DEFAULT 0)")
        exec("CREATE TABLE IF NOT EXISTS queue (video_id TEXT PRIMARY KEY, title TEXT, uploader TEXT, thumbnail TEXT, duration REAL, position INTEGER)")
        exec("CREATE TABLE IF NOT EXISTS state (k TEXT PRIMARY KEY, v TEXT)")
        exec("CREATE TABLE IF NOT EXISTS kv_cache (k TEXT PRIMARY KEY, v TEXT, updated_at INTEGER)")
    }

    private func exec(_ sql: String) {
        guard let db = db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func text(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT)
    }

    private func trackRow(_ stmt: OpaquePointer?) -> [String: Any] {
        return [
            "video_id": text(stmt, 0),
            "title": text(stmt, 1),
            "uploader": text(stmt, 2),
            "thumbnail": text(stmt, 3),
            "duration": sqlite3_column_double(stmt, 4)
        ]
    }

    // MARK: - Лайки

    func liked() -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            guard let db = db else { return out }
            var stmt: OpaquePointer?
            let sql = "SELECT video_id, title, uploader, thumbnail, duration, created_at FROM liked ORDER BY created_at DESC"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    var o = trackRow(stmt)
                    o["created_at"] = Int(sqlite3_column_int64(stmt, 5))
                    out.append(o)
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func removeLiked(_ id: String) {
        queue.sync {
            guard let db = db, !id.isEmpty else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM liked WHERE video_id=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func rate(_ track: [String: Any], rating: Int) {
        let id = strVal(track["video_id"])
        if id.isEmpty { return }
        if rating <= 0 {
            removeLiked(id)
            return
        }
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO liked (video_id, title, uploader, thumbnail, duration, created_at) VALUES (?,?,?,?,?,?)"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                bindText(stmt, 2, strVal(track["title"]))
                bindText(stmt, 3, strVal(track["uploader"]))
                bindText(stmt, 4, strVal(track["thumbnail"]))
                sqlite3_bind_double(stmt, 5, doubleVal(track["duration"]))
                sqlite3_bind_int64(stmt, 6, Int64(Date().timeIntervalSince1970))
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - История

    func history(_ limit: Int) -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            guard let db = db else { return out }
            var stmt: OpaquePointer?
            let sql = "SELECT video_id, title, uploader, thumbnail, duration, position, completed, started_at, updated_at, plays FROM history ORDER BY updated_at DESC LIMIT ?"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(max(0, limit)))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    var o = trackRow(stmt)
                    o["position"] = sqlite3_column_double(stmt, 5)
                    o["completed"] = Int(sqlite3_column_int(stmt, 6))
                    o["started_at"] = Int(sqlite3_column_int64(stmt, 7))
                    o["updated_at"] = Int(sqlite3_column_int64(stmt, 8))
                    o["plays"] = Int(sqlite3_column_int(stmt, 9))
                    out.append(o)
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func deleteHistory(_ id: String) {
        queue.sync {
            guard let db = db, !id.isEmpty else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM history WHERE video_id=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func clearHistory() {
        queue.sync { exec("DELETE FROM history") }
    }

    func progress(_ track: [String: Any], event: String, position: Double, duration: Double) {
        let id = strVal(track["video_id"])
        if id.isEmpty { return }
        queue.sync {
            guard let db = db else { return }
            let now = Int64(Date().timeIntervalSince1970)
            let dur = duration > 0 ? duration : doubleVal(track["duration"])
            let completed: Int = (event == "end" || (dur > 0 && position >= dur - 5)) ? 1 : 0
            var started = now
            var plays = 0
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT started_at, plays FROM history WHERE video_id=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    started = sqlite3_column_int64(stmt, 0)
                    plays = Int(sqlite3_column_int(stmt, 1))
                }
            }
            sqlite3_finalize(stmt)
            if event == "start" { plays += 1 }
            var ins: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO history (video_id, title, uploader, thumbnail, duration, position, completed, started_at, updated_at, plays) VALUES (?,?,?,?,?,?,?,?,?,?)"
            if sqlite3_prepare_v2(db, sql, -1, &ins, nil) == SQLITE_OK {
                bindText(ins, 1, id)
                bindText(ins, 2, strVal(track["title"]))
                bindText(ins, 3, strVal(track["uploader"]))
                bindText(ins, 4, strVal(track["thumbnail"]))
                sqlite3_bind_double(ins, 5, dur)
                sqlite3_bind_double(ins, 6, position)
                sqlite3_bind_int(ins, 7, Int32(completed))
                sqlite3_bind_int64(ins, 8, started)
                sqlite3_bind_int64(ins, 9, now)
                sqlite3_bind_int(ins, 10, Int32(plays))
                sqlite3_step(ins)
            }
            sqlite3_finalize(ins)
        }
    }

    func searchLocal(_ q: String, limit: Int) -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            guard let db = db else { return out }
            let like = "%\(q)%"
            let sql = "SELECT video_id, title, uploader, thumbnail, duration FROM (SELECT video_id, title, uploader, thumbnail, duration FROM liked UNION ALL SELECT video_id, title, uploader, thumbnail, duration FROM history) WHERE title LIKE ? OR uploader LIKE ? LIMIT ?"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, like)
                bindText(stmt, 2, like)
                sqlite3_bind_int(stmt, 3, Int32(max(0, limit)))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(trackRow(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    // MARK: - Очередь

    func queueRows() -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            guard let db = db else { return out }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT video_id, title, uploader, thumbnail, duration FROM queue ORDER BY position ASC", -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.append(trackRow(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return out
        }
    }

    func queueAdd(_ track: [String: Any], playNext: Bool) {
        let id = strVal(track["video_id"])
        if id.isEmpty { return }
        queue.sync {
            guard let db = db else { return }
            var pos = 0
            var stmt: OpaquePointer?
            let agg = playNext ? "SELECT MIN(position) FROM queue" : "SELECT MAX(position) FROM queue"
            if sqlite3_prepare_v2(db, agg, -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { pos = Int(sqlite3_column_int(stmt, 0)) }
            }
            sqlite3_finalize(stmt)
            pos = playNext ? pos - 1 : pos + 1
            var ins: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO queue (video_id, title, uploader, thumbnail, duration, position) VALUES (?,?,?,?,?,?)"
            if sqlite3_prepare_v2(db, sql, -1, &ins, nil) == SQLITE_OK {
                bindText(ins, 1, id)
                bindText(ins, 2, strVal(track["title"]))
                bindText(ins, 3, strVal(track["uploader"]))
                bindText(ins, 4, strVal(track["thumbnail"]))
                sqlite3_bind_double(ins, 5, doubleVal(track["duration"]))
                sqlite3_bind_int(ins, 6, Int32(pos))
                sqlite3_step(ins)
            }
            sqlite3_finalize(ins)
        }
    }

    func queueRemove(_ id: String) {
        queue.sync {
            guard let db = db, !id.isEmpty else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM queue WHERE video_id=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func queueClear() {
        queue.sync { exec("DELETE FROM queue") }
    }

    func queueReorder(_ ids: [String]) {
        queue.sync {
            guard let db = db else { return }
            for (i, id) in ids.enumerated() {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE queue SET position=? WHERE video_id=?", -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, Int32(i))
                    bindText(stmt, 2, id)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
        }
    }

    // MARK: - Состояние

    func stateGet(_ key: String) -> String? {
        return queue.sync {
            guard let db = db else { return nil }
            var stmt: OpaquePointer?
            var value: String?
            if sqlite3_prepare_v2(db, "SELECT v FROM state WHERE k=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                if sqlite3_step(stmt) == SQLITE_ROW { value = text(stmt, 0) }
            }
            sqlite3_finalize(stmt)
            return value
        }
    }

    func stateSet(_ key: String, _ value: String) {
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO state (k, v) VALUES (?,?)", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                bindText(stmt, 2, value)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - Кэш ответов

    func cacheGet(_ key: String) -> String? {
        return queue.sync {
            guard let db = db else { return nil }
            var stmt: OpaquePointer?
            var value: String?
            if sqlite3_prepare_v2(db, "SELECT v FROM kv_cache WHERE k=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                if sqlite3_step(stmt) == SQLITE_ROW { value = text(stmt, 0) }
            }
            sqlite3_finalize(stmt)
            return value
        }
    }

    func cacheAgeMs(_ key: String) -> Int64 {
        return queue.sync {
            guard let db = db else { return Int64.max }
            var stmt: OpaquePointer?
            var value = Int64.max
            if sqlite3_prepare_v2(db, "SELECT updated_at FROM kv_cache WHERE k=?", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let ts = sqlite3_column_int64(stmt, 0)
                    let now = Int64(Date().timeIntervalSince1970 * 1000)
                    value = max(0, now - ts)
                }
            }
            sqlite3_finalize(stmt)
            return value
        }
    }

    func cachePut(_ key: String, _ value: String) {
        queue.sync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO kv_cache (k, v, updated_at) VALUES (?,?,?)", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                bindText(stmt, 2, value)
                sqlite3_bind_int64(stmt, 3, Int64(Date().timeIntervalSince1970 * 1000))
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }
}
