import Foundation
import AVFoundation
import MediaPlayer
import UIKit

private func cmSeconds(_ t: CMTime) -> Double {
    if t.isValid && !t.isIndefinite && !t.isInvalid {
        let s = CMTimeGetSeconds(t)
        if s.isFinite && s > 0 { return s }
    }
    return 0
}

/// Плеер на AVPlayer: фоновое воспроизведение, Now Playing, пульт, автопереход.
final class PlayerService: NSObject {
    static let shared = PlayerService()

    /// (kind, position, duration, trackId) -> JS
    var onEvent: ((String, Double, Double, String) -> Void)?
    /// Команда из пульта (next/prev) -> JS __nativeCommand
    var onCommand: ((String) -> Void)?
    /// Автопереход на следующий трек -> JS __nativeAutoTrack(metaJson, index)
    var onAutoTrack: ((String, Int) -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var timeControlObs: NSKeyValueObservation?
    private var itemStatusObs: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var advanceWork: DispatchWorkItem?
    private var loadToken = 0
    private var retryCount = 0

    private var currentTrackJson = "{}"
    private var currentTrack: [String: Any] = [:]
    private var currentTrackId = ""
    private var lastSourceUrl = ""
    private var resolvedUA = ""
    private var pendingStart: Double = 0
    private var isPlayingFlag = false
    private var lastProgressPost: TimeInterval = 0
    private var lastPostedPosition: Double = -1
    private var currentArtwork: MPMediaItemArtwork?
    private var artworkTrackId = ""
    private var configured = false

    var trackJson: String { currentTrackJson }
    var trackId: String { currentTrackId }
    var isPlayingNow: Bool { player.timeControlStatus == .playing }
    var positionSeconds: Double { cmSeconds(player.currentTime()) }
    var durationSeconds: Double { cmSeconds(player.currentItem?.duration) }

    var volume: Float {
        get { player.volume }
        set { player.volume = min(1, max(0, newValue)) }
    }

    func setVolume(_ v: Double) {
        player.volume = Float(min(1, max(0, v)))
    }

    private override init() {
        super.init()
    }

    // MARK: - Настройка

    func configure() {
        if configured { return }
        configured = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            NSLog("TonAudio session error: %@", String(describing: error))
        }
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            self?.tick()
        }
        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.handleTimeControl() }
        }
        setupRemoteCommands()
        NotificationCenter.default.addObserver(self, selector: #selector(handleInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.nextTrackCommand.isEnabled = true
        c.previousTrackCommand.isEnabled = true
        c.changePlaybackPositionCommand.isEnabled = true
        c.playCommand.addTarget { [weak self] _ in
            self?.resume()
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            if self.player.timeControlStatus == .playing { self.pause() } else { self.resume() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.onCommand?("next")
            self.scheduleAutoAdvance(after: 1.8, force: true)
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.onCommand?("prev")
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] ev in
            guard let self = self, let e = ev as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: e.positionTime)
            return .success
        }
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async {
            if type == .began {
                self.player.pause()
            } else if type == .ended {
                let optsRaw = (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
                if opts.contains(.shouldResume) { self.player.play() }
            }
        }
    }

    // MARK: - Управление

    func play(urlString: String, metaJson: String, startAt: Double) {
        retryCount = 0
        startTrack(urlString: urlString, metaJson: metaJson, startAt: startAt)
    }

    func pause() {
        player.pause()
        updateNowPlaying()
    }

    func resume() {
        if player.currentItem != nil {
            player.play()
        }
        updateNowPlaying()
    }

    func seek(to seconds: Double) {
        let t = max(0, seconds)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
    }

    func stop() {
        advanceWork?.cancel()
        advanceWork = nil
        loadToken += 1
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentTrack = [:]
        currentTrackJson = "{}"
        currentTrackId = ""
        currentArtwork = nil
        isPlayingFlag = false
        emit("paused")
        updateNowPlaying()
    }

    private func startTrack(urlString: String, metaJson: String, startAt: Double) {
        advanceWork?.cancel()
        advanceWork = nil
        loadToken += 1
        let token = loadToken
        currentTrackJson = metaJson.isEmpty ? "{}" : metaJson
        currentTrack = (try? JSONSerialization.jsonObject(with: Data(currentTrackJson.utf8))) as? [String: Any] ?? [:]
        currentTrackId = strVal(currentTrack["video_id"])
        if currentTrackId.isEmpty {
            currentTrackId = StreamResolver.shared.videoId(fromStreamUrl: urlString) ?? ""
            if currentTrackId.isEmpty { currentTrackId = strVal(currentTrack["id"]) }
            if !currentTrackId.isEmpty { currentTrack["video_id"] = currentTrackId }
        }
        lastSourceUrl = urlString
        pendingStart = max(0, startAt)
        lastProgressPost = Date().timeIntervalSince1970
        lastPostedPosition = pendingStart
        if artworkTrackId != currentTrackId { currentArtwork = nil }
        postProgress("start", pos: pendingStart, dur: doubleVal(currentTrack["duration"]))
        updateNowPlaying()
        loadArtworkIfNeeded()

        if urlString.hasPrefix("file://") {
            resolvedUA = ""
            startPlayback(urlString: urlString, token: token)
            return
        }
        if let vid = StreamResolver.shared.videoId(fromStreamUrl: urlString) {
            emit("buffering")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    let info = try StreamResolver.shared.resolve(id: vid)
                    DispatchQueue.main.async {
                        guard let self = self, token == self.loadToken else { return }
                        self.resolvedUA = info.ua
                        self.startPlayback(urlString: info.url, token: token)
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard let self = self, token == self.loadToken else { return }
                        self.emit("error")
                        self.scheduleAutoAdvance(after: 1.5, force: false)
                    }
                }
            }
            return
        }
        // Прямые ссылки (радио, внешние потоки).
        resolvedUA = ""
        startPlayback(urlString: urlString, token: token)
    }

    private func startPlayback(urlString: String, token: Int) {
        if token != loadToken { return }
        guard let url = URL(string: urlString) else {
            emit("error")
            return
        }
        let asset: AVURLAsset
        if urlString.hasPrefix("file://") || resolvedUA.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            let headers: [String: String] = [
                "User-Agent": resolvedUA,
                "Referer": "https://music.youtube.com/",
                "Origin": "https://music.youtube.com"
            ]
            let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
            asset = AVURLAsset(url: url, options: options)
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 20
        itemStatusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async { self?.handleItemStatus(it, token: token) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self = self, token == self.loadToken else { return }
            self.handleEnded()
        }
        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func handleItemStatus(_ item: AVPlayerItem, token: Int) {
        if token != loadToken { return }
        switch item.status {
        case .readyToPlay:
            retryCount = 0
            emit("metadata")
            updateNowPlaying()
            if pendingStart > 0.2 {
                let t = pendingStart
                pendingStart = 0
                player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    DispatchQueue.main.async { self?.player.play() }
                }
            }
        case .failed:
            handleFailure(token: token)
        default:
            break
        }
    }

    private func handleFailure(token: Int) {
        if token != loadToken { return }
        if retryCount < 2 && !lastSourceUrl.isEmpty {
            retryCount += 1
            emit("buffering")
            let source = lastSourceUrl
            let meta = currentTrackJson
            let pos = positionSeconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, token == self.loadToken else { return }
                self.startTrack(urlString: source, metaJson: meta, startAt: pos)
            }
        } else {
            retryCount = 0
            emit("error")
            scheduleAutoAdvance(after: 1.5, force: false)
        }
    }

    private func handleEnded() {
        let dur = durationSeconds
        postProgress("end", pos: dur > 0 ? dur : positionSeconds, dur: dur)
        emit("ended")
        retryCount = 0
        scheduleAutoAdvance(after: 1.5, force: false)
    }

    private func handleTimeControl() {
        let playing = player.timeControlStatus == .playing
        if playing && !isPlayingFlag {
            isPlayingFlag = true
            lastProgressPost = Date().timeIntervalSince1970
            emit("playing")
            updateNowPlaying()
        } else if !playing && isPlayingFlag {
            isPlayingFlag = false
            postProgress("progress")
            emit("paused")
            updateNowPlaying()
        }
    }

    private func tick() {
        guard player.currentItem != nil else { return }
        let pos = positionSeconds
        let dur = durationSeconds
        if isPlayingFlag {
            emit("progress", pos: pos, dur: dur)
            let now = Date().timeIntervalSince1970
            if now - lastProgressPost >= 10 && abs(pos - lastPostedPosition) > 1 {
                lastProgressPost = now
                lastPostedPosition = pos
                postProgress("progress", pos: pos, dur: dur)
            }
        }
        updateNowPlaying()
    }

    // MARK: - Автопереход (нативный, работает когда JS на паузе)

    private func scheduleAutoAdvance(after delay: TimeInterval, force: Bool) {
        advanceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            guard let item = self.player.currentItem else { return }
            if self.player.timeControlStatus == .playing { return }
            if !force {
                let dur = self.durationSeconds
                let pos = self.positionSeconds
                let atEnd = item.status == .failed || (dur > 0 && pos >= dur - 1.5)
                if !atEnd { return }
            }
            self.advanceNatively()
        }
        advanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func advanceNatively() {
        let snapshotTrack = currentTrack
        let snapshotId = currentTrackId
        let initialQueue = Settings.shared.playbackQueue
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var root: [String: Any] = [:]
            if let raw = initialQueue,
               let d = raw.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                root = obj
            }
            var queue = asDictArr(root["queue"])
            guard !queue.isEmpty else { return }
            var idx = intVal(root["qIndex"])
            let curId = strVal(root["currentId"]).isEmpty ? snapshotId : strVal(root["currentId"])
            if !curId.isEmpty, let found = queue.firstIndex(where: { strVal($0["id"]) == curId }) {
                idx = found
            }
            var nextIdx = idx + 1
            if nextIdx < 0 || nextIdx >= queue.count {
                let wave = boolVal(root["waveMode"])
                let autoplay = root["autoplay"] == nil ? true : boolVal(root["autoplay"])
                if !wave && !autoplay { return }
                var seed = strVal(snapshotTrack["uploader"])
                if seed.hasSuffix(" - Topic") { seed = String(seed.dropLast(8)) }
                seed = seed.trimmingCharacters(in: .whitespaces)
                if seed.isEmpty || seed == "YouTube Music" { seed = "music hits" }
                let endpoint = wave ? "/api/wave" : "/api/search"
                let q = seed + " mix"
                let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                let urlStr = Settings.shared.apiBase + endpoint + "?q=" + enc + "&limit=12&source=music"
                guard let u = URL(string: urlStr), let (_, data) = httpGetSync(u, timeout: 15),
                      let resp = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let results = resp["results"] as? [Any] else { return }
                var chosen: [String: Any]?
                for r in results {
                    guard let o = r as? [String: Any] else { continue }
                    let vid = strVal(o["video_id"])
                    if vid.isEmpty { continue }
                    if queue.contains(where: { strVal($0["id"]) == vid }) { continue }
                    chosen = o
                    break
                }
                guard let o = chosen else { return }
                let vid = strVal(o["video_id"])
                let entry: [String: Any] = [
                    "id": vid,
                    "title": strVal(o["title"]),
                    "sub": strVal(o["uploader"]),
                    "img": strVal(o["thumbnail"]),
                    "dur": doubleVal(o["duration"]),
                    "radio": false
                ]
                queue.append(entry)
                nextIdx = queue.count - 1
            }
            let entry = queue[nextIdx]
            let vid = strVal(entry["id"])
            if vid.isEmpty || vid.hasPrefix("radio:") { return }
            root["queue"] = queue
            root["qIndex"] = nextIdx
            root["currentId"] = vid
            Settings.shared.playbackQueue = jsonString(root)
            let track: [String: Any] = [
                "video_id": vid,
                "title": strVal(entry["title"]).isEmpty ? vid : strVal(entry["title"]),
                "uploader": strVal(entry["sub"]),
                "thumbnail": strVal(entry["img"]),
                "duration": doubleVal(entry["dur"])
            ]
            let meta = jsonString(track)
            let encVid = vid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? vid
            let url = Settings.shared.apiBase + "/api/stream/" + encVid
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.retryCount = 0
                self.onAutoTrack?(meta, nextIdx)
                self.startTrack(urlString: url, metaJson: meta, startAt: 0)
            }
        }
    }

    // MARK: - События, Now Playing, прогресс

    private func emit(_ kind: String, pos: Double? = nil, dur: Double? = nil) {
        let p = pos ?? positionSeconds
        let d = dur ?? (durationSeconds > 0 ? durationSeconds : doubleVal(currentTrack["duration"]))
        onEvent?(kind, p, d, currentTrackId)
    }

    private func postProgress(_ event: String, pos: Double? = nil, dur: Double? = nil) {
        let t = currentTrack
        if currentTrackId.isEmpty || boolVal(t["radio"]) { return }
        let p = pos ?? positionSeconds
        let d = dur ?? (durationSeconds > 0 ? durationSeconds : doubleVal(t["duration"]))
        DispatchQueue.global(qos: .utility).async {
            Database.shared.progress(t, event: event, position: p, duration: d)
        }
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [:]
        if !currentTrackId.isEmpty {
            let title = strVal(currentTrack["title"])
            info[MPMediaItemPropertyTitle] = title.isEmpty ? currentTrackId : title
            info[MPMediaItemPropertyArtist] = strVal(currentTrack["uploader"])
            let dur = durationSeconds > 0 ? durationSeconds : doubleVal(currentTrack["duration"])
            info[MPMediaItemPropertyPlaybackDuration] = dur
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, positionSeconds)
            info[MPNowPlayingInfoPropertyPlaybackRate] = player.timeControlStatus == .playing ? 1.0 : 0.0
            if let art = currentArtwork {
                info[MPMediaItemPropertyArtwork] = art
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info.isEmpty ? nil : info
    }

    private func loadArtworkIfNeeded() {
        let thumb = strVal(currentTrack["thumbnail"])
        if artworkTrackId == currentTrackId { return }
        artworkTrackId = currentTrackId
        guard thumb.hasPrefix("http"), let u = URL(string: thumb) else { return }
        let reqId = currentTrackId
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            guard let data = data, let img = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                guard let self = self, reqId == self.artworkTrackId, !self.currentTrackId.isEmpty else { return }
                self.currentArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
                self.updateNowPlaying()
            }
        }.resume()
    }
}

private func httpGetSync(_ url: URL, timeout: TimeInterval) -> (Int, Data)? {
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    req.httpMethod = "GET"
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
