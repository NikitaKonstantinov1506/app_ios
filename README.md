# Музыка — iOS-порт (TonMusic)

Порт Android-приложения `music-app-new` на iOS: тот же веб-интерфейс (`index.html`), локальный HTTP-сервер `127.0.0.1:8765` с тем же REST API, нативный мост `window.AndroidPlayer`, плеер на `AVPlayer` с фоновым воспроизведением и пультом.

> Сборка и запуск не проверялись: проект готовился на Windows без Xcode/симулятора. Ожидаются мелкие правки при первой сборке в Xcode.

## Сборка

Требуется macOS + Xcode 15+ (iOS 15+).

1. Открыть `TonMusic.xcodeproj`.
2. В настройках таргета `TonMusic` → **Signing & Capabilities** выбрать свою команду (Team) и при необходимости сменить Bundle ID (`app.ton.player`).
3. Запустить на устройстве (симулятор тоже подойдёт, но без реального Apple ID вход в YouTube и фоновое аудио лучше проверять на iPhone).

Альтернатива: `brew install xcodegen && xcodegen generate` (использует `project.yml`).
Если добавляете новые `.swift`-файлы в `TonMusic/Sources`, перегенерируйте проект: `python3 scripts/gen_xcodeproj.py` (или через XcodeGen).

## Структура

| Файл | Назначение |
| --- | --- |
| `TonMusic/Sources/AppDelegate.swift` | Точка входа: настройка аудио-сессии, запуск локального сервера, окно с `MainViewController` |
| `TonMusic/Sources/MainViewController.swift` | `WKWebView` с UI `index.html`, `WKUIDelegate` (перехват `prompt` для синхронного моста), системные панели, диалог сервера |
| `TonMusic/Sources/TonSchemeHandler.swift` | Отдаёт `WebAssets` по схеме `tonapp://app/...` (стабильный origin для localStorage) |
| `TonMusic/Sources/Bridge.swift` | Реализация методов `window.AndroidPlayer` |
| `TonMusic/Sources/InnerTube.swift` | Порт `inner.py`: YouTube Music InnerTube (главная, поиск, плейлисты, каналы, лайк/дизлайк, резолв аудио-потока) |
| `TonMusic/Sources/StreamResolver.swift` | Кэш прямых аудио-ссылок на 30 минут |
| `TonMusic/Sources/LocalHTTPServer.swift` | Мини-HTTP-сервер (`NWListener`) на `127.0.0.1:8765` с CORS |
| `TonMusic/Sources/ApiRouter.swift` | Эндпоинты `/api/*` (health, suggest, search, wave, stream, rate, liked, history, queue, progress, ytmusic_home, ytmusic_search, playlist, prefetch и т.д.) |
| `TonMusic/Sources/Database.swift` | SQLite (`ton.db`): liked, history, queue, state, kv_cache (схема как на Android) |
| `TonMusic/Sources/Player.swift` | `AVPlayer`: фоновое аудио, Now Playing, пульт (`MPRemoteCommandCenter`), автопереход по очереди, события в JS |
| `TonMusic/Sources/Downloads.swift` | Скачивание в `Documents/Downloads`, список локальных файлов из `Downloads/` и `Music/`, правка тегов через override |
| `TonMusic/Sources/LoginController.swift` | Вход в YouTube через `WKWebView`, сохранение cookies в `yt_cookies.txt` (Netscape) |
| `TonMusic/WebAssets/index.html` | Общий веб-интерфейс (копия из Android-версии, включая вкладку «Лайки») |
| `TonMusic/WebAssets/bridge_shim.js` | `window.AndroidPlayer` поверх синхронного `prompt`-моста |

## Как работает мост

`WKScriptMessageHandler` асинхронный, а `index.html` вызывает `AndroidPlayer.*` синхронно (возвращает `getPosition()`, `getTrack()`, `listLocalMusic()` и т.п.). Поэтому используется стандартный приём для WKWebView: `bridge_shim.js` (инжектится на `documentStart`) упаковывает вызов в `window.prompt("__TON_BRIDGE__{...}")`, а `MainViewController` перехватывает `runJavaScriptTextInputPanelWithPrompt`, синхронно вызывает `NativeBridge.handle` и возвращает JSON-результат. События из натива в JS идут через `evaluateJavaScript` (`__nativeAudioEvent`, `__nativeAutoTrack`, `__nativeCommand`, `__nativeDownloadEvent`, `__youtubeLoginDone`).

## Отличия от Android-версии / ограничения

- **Нет Python и yt-dlp.** Всё, что на Android делал Chaquopy, на iOS реализовано на Swift через InnerTube (`ANDROID_VR`/`IOS` плеер-клиенты). Следствие: нет fallback-резолва через yt-dlp, SoundCloud не поддерживается (`sc|` вернёт ошибку), каналы и плейлисты работают через InnerTube Music.
- **Только m4a-аудио.** `AVPlayer` не воспроизводит webm/opus, поэтому резолвер выбирает лучший `audio/mp4` формат (itag 139/140) для любого качества, игнорируя webm-варианты.
- **Кэш прослушанной музыки** (`listCached`) пуст: дисковый кэш `SimpleCache` не портирован. Лимит кэша в настройках сохраняется, но не используется.
- **Эквалайзер и визуализатор** недоступны (`eqGetInfo` возвращает `available:false`, `startVisualizer` → `"no"`), настройки не падают.
- **Скачанные треки** лежат в `Documents/Downloads` (видны в «Файлах»); список локальной музыки — из `Downloads/` и `Music/`. Редактирование тегов сохраняется как override в настройках, сами ID3-теги файла не переписываются.
- **AVURLAssetHTTPHeaderFieldsKey** — недокументированный ключ `AVURLAsset` для передачи `User-Agent` при запросе к googlevideo; используется так же, как во многих iOS-плеерах.
- **Сервер** слушает только loopback `127.0.0.1:8765`. Для отладки с Mac можно сделать `adb`-подобный проброс через `iproxy`/`socat`, либо открыть `http://127.0.0.1:8765/api/health` прямо в Safari на устройстве.
- В `Info.plist` включены `UIBackgroundModes: audio`, `UIFileSharingEnabled`, `NSAllowsLocalNetworking/ArbitraryLoads` (для локального HTTP и потоков), только портретная ориентация.

## Что проверить на устройстве в первую очередь

1. Запуск: страница загружается, вкладки (Главная / Рекомендации / Лайки / Загрузки / Настройки) переключаются.
2. `/api/health` и `/api/ytmusic_home` отвечают (главная с полками).
3. Поиск (`/api/ytmusic_search`) и воспроизведение первого трека.
4. Фон: свернуть приложение — музыка играет, на локскрине есть плеер и работают кнопки.
5. Автопереход: дождаться конца трека (или перейти на следующий с локскрина) — играет следующий из очереди.
6. Вход в YouTube (Настройки → аккаунт) и после него — персональные рекомендации/лайки.
7. Скачивание трека → вкладка «Загрузки» → файл появился и играет.
