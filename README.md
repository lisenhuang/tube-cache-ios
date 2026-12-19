# ▶️ TubeCache

Save public YouTube videos or audio on your iPhone for offline playback.

```text
Share a link --+
               +--> InnerTube on iPhone --> Download --> Library + player
Paste a link --+             |
                             +--> JavaScriptCore if needed
```

| | Features |
| --- | --- |
| 🔗 Add | Share to TubeCache, then open the app. Pasted links support timestamps. |
| ⬇️ Save | AAC audio, MP4 video, automatic track merging, pause and resume |
| 🎧 Play | Offline playback, speed controls, 15-second skips, lock-screen audio |
| 🧩 Dependencies | Apple APIs only (SwiftUI, AVFoundation, JavaScriptCore, URLSession, MediaPlayer). No third-party SDKs, Swift packages, CocoaPods, Firebase, analytics or backend. |

## 📱 Install from your Mac

1. Clone this repository and open `TubeCache.xcodeproj` in Xcode.
2. In **Signing & Capabilities**, select your own team and automatic signing for **TubeCache** and **ShareExtension**. Use unique bundle IDs if needed.
3. Enable the **same App Group** on both targets. If you replace `group.com.lisenhuang.tubecache`, update the [app entitlements](TubeCache/TubeCache.entitlements), [extension entitlements](ShareExtension/ShareExtension.entitlements) and [SharedInbox.group](Shared/VideoLink.swift).
4. Select the **TubeCache** scheme and your **iPhone (iOS 18+)**. Press **⌘R** to build and run.

🔨 **[CI is a compile check only](.github/workflows/build.yml)** · GitHub Actions builds for iPhone without signing and runs unit tests when a simulator is available. It publishes no builds.

## 🚧 Limits

| | What to expect |
| --- | --- |
| 🌐 Access | Public videos only. No login, live streams or DRM. Bot checks can block requests. |
| 🎟️ Formats | TubeCache skips SABR-only streams and cannot supply PO tokens. Direct URLs can return HTTP 403. |
| 🔄 Extraction | YouTube changes can break [client fallbacks](TubeCache/Extraction/Clients.json). JavaScriptCore supports classic transforms only. |
| 🍎 App Store | Apple may reject downloaders under [Guideline 5.2.3](https://developer.apple.com/app-store/review/guidelines/#intellectual-property). |
| ⚖️ Rights | Save only content you have the right to download. Respect the service’s terms. |

Set `VIDEO_ID` to the ID of a public video you have permission to save.

```sh
python3 Scripts/verify-extraction.py --probe-audio "$VIDEO_ID"
```

[MIT license](LICENSE)
