import Foundation
import UIKit
import WebKit

/// Мост между JS (window.AndroidPlayer) и нативной частью.
/// Синхронные вызовы идут через window.prompt("__TON_BRIDGE__{json}") и WKUIDelegate.
final class NativeBridge {
    weak var webView: WKWebView?
    weak var viewController: MainViewController?

    init() {
        PlayerService.shared.onEvent = { [weak self] kind, pos, dur, trackId in
            let js = "window.__nativeAudioEvent&&window.__nativeAudioEvent('\(kind)',\(pos),\(dur),\(jsQuote(trackId)));"
            self?.evalJS(js)
        }
        PlayerService.shared.onCommand = { [weak self] cmd in
            self?.evalJS("window.__nativeCommand&&window.__nativeCommand(\(jsQuote(cmd)));")
        }
        PlayerService.shared.onAutoTrack = { [weak self] meta, idx in
            self?.evalJS("window.__nativeAutoTrack&&window.__nativeAutoTrack(\(jsQuote(meta)),\(idx));")
        }
    }

    func evalJS(_ js: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - Обработка вызовов из JS

    func handle(method: String, args: [Any]) -> Any? {
        switch method {
        case "play":
            PlayerService.shared.play(urlString: argStr(args, 0), metaJson: argStr(args, 1), startAt: argDouble(args, 2))
            return nil
        case "pause":
            PlayerService.shared.pause()
            return nil
        case "resume":
            PlayerService.shared.resume()
            return nil
        case "seek":
            PlayerService.shared.seek(to: argDouble(args, 0))
            return nil
        case "stop":
            PlayerService.shared.stop()
            return nil
        case "setApiBase":
            Settings.shared.apiBase = argStr(args, 0)
            let base = Settings.shared.apiBase
            evalJS("try{localStorage.setItem('music_api_base',\(jsQuote(base)))}catch(e){}")
            return nil
        case "getApiBase":
            return Settings.shared.apiBase
        case "openServerSettings":
            DispatchQueue.main.async { [weak self] in self?.viewController?.showServerDialog() }
            return nil
        case "prefetch":
            let id = argStr(args, 0)
            if !id.isEmpty {
                DispatchQueue.global(qos: .utility).async {
                    _ = try? StreamResolver.shared.resolve(id: id)
                }
            }
            return nil
        case "downloadToMusic":
            let vid = argStr(args, 0)
            if vid.isEmpty { return nil }
            DownloadsService.shared.download(videoId: vid, title: argStr(args, 1), uploader: argStr(args, 2)) { [weak self] result in
                let js = "window.__nativeDownloadEvent&&window.__nativeDownloadEvent(\(jsQuote(jsonString(result))));"
                self?.evalJS(js)
            }
            return nil
        case "listLocalMusic":
            return DownloadsService.shared.listLocalMusic()
        case "updateLocalMusicTags":
            return DownloadsService.shared.updateTags(id: argInt(args, 0), title: argStr(args, 1), artist: argStr(args, 2), album: argStr(args, 3))
        case "deleteLocalMusic":
            return DownloadsService.shared.deleteLocal(id: argInt(args, 0))
        case "isPlaying":
            return PlayerService.shared.isPlayingNow
        case "getTrack":
            return PlayerService.shared.trackJson
        case "getHeadsetAutoplay":
            return Settings.shared.headsetAutoplay
        case "setHeadsetAutoplay":
            Settings.shared.headsetAutoplay = argBool(args, 0)
            return nil
        case "setPlaybackQueue":
            Settings.shared.playbackQueue = argStr(args, 0)
            return nil
        case "setQuality":
            Settings.shared.quality = argStr(args, 0)
            return nil
        case "getQuality":
            return Settings.shared.quality
        case "getPosition":
            return PlayerService.shared.positionSeconds
        case "getDuration":
            return PlayerService.shared.durationSeconds
        case "eqGetInfo":
            return defaultEqInfo()
        case "eqSetEnabled", "eqSetBand", "eqSetBass", "eqSetNormalize", "eqSetVirtualizer", "eqReset":
            return nil
        case "startVisualizer":
            return "no"
        case "stopVisualizer":
            return nil
        case "isVpnActive":
            return false
        case "openYoutubeLogin":
            DispatchQueue.main.async { [weak self] in self?.viewController?.showYoutubeLogin() }
            return nil
        case "isYoutubeLoggedIn":
            return LoginController.isLoggedIn()
        case "logoutYoutube":
            LoginController.logout()
            return nil
        case "setCacheLimitGb":
            Settings.shared.cacheLimitGb = max(1, argInt(args, 0))
            return nil
        case "getCacheLimitGb":
            return Settings.shared.cacheLimitGb
        case "listCached":
            return "[]"
        case "removeCached":
            return nil
        case "getCacheSizeMb":
            return 0.0
        case "getVolume":
            return Double(PlayerService.shared.volume)
        case "setVolume":
            PlayerService.shared.setVolume(argDouble(args, 0))
            return nil
        case "getBrightness":
            return Double(mainSync { UIScreen.main.brightness })
        case "setBrightness":
            let b = min(1.0, max(0.01, argDouble(args, 0)))
            mainSync { UIScreen.main.brightness = CGFloat(b) }
            return nil
        case "setSystemBars":
            let hex = argStr(args, 0)
            let light = argBool(args, 1)
            DispatchQueue.main.async { [weak self] in
                self?.viewController?.applySystemBars(colorHex: hex, lightIcons: light)
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Вспомогательное

    private func mainSync<T>(_ block: () -> T) -> T {
        if Thread.isMainThread { return block() }
        return DispatchQueue.main.sync(execute: block)
    }

    private func defaultEqInfo() -> String {
        let freqs = [60, 230, 910, 3600, 14000]
        let bands: [[String: Any]] = freqs.map { (f: Int) -> [String: Any] in
            ["freq": f, "level": 0, "min": -1200, "max": 1200]
        }
        let obj: [String: Any] = [
            "available": false,
            "enabled": false,
            "bass": 0,
            "bassOn": false,
            "normalize": false,
            "normGain": 6,
            "virtualizer": false,
            "virtStrength": 600,
            "normSupported": false,
            "virtSupported": false,
            "bands": bands
        ]
        return jsonString(obj)
    }

    private func argStr(_ a: [Any], _ i: Int) -> String {
        guard i < a.count else { return "" }
        if let s = a[i] as? String { return s }
        if let n = a[i] as? NSNumber { return n.stringValue }
        return ""
    }

    private func argDouble(_ a: [Any], _ i: Int) -> Double {
        guard i < a.count else { return 0 }
        if let n = a[i] as? NSNumber { return n.doubleValue }
        if let s = a[i] as? String { return Double(s) ?? 0 }
        return 0
    }

    private func argInt(_ a: [Any], _ i: Int) -> Int {
        guard i < a.count else { return 0 }
        if let n = a[i] as? NSNumber { return n.intValue }
        if let s = a[i] as? String { return Int(s) ?? 0 }
        return 0
    }

    private func argBool(_ a: [Any], _ i: Int) -> Bool {
        guard i < a.count else { return false }
        if let b = a[i] as? Bool { return b }
        if let n = a[i] as? NSNumber { return n.boolValue }
        if let s = a[i] as? String { return s == "true" || s == "1" }
        return false
    }
}
