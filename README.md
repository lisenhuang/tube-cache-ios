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
| 🔗 Add | Choose TubeCache in the share sheet. If it stays open, tap Open TubeCache or launch the app to pick up the saved link. Pasted links support timestamps. |
| ⬇️ Save | AAC audio by default when available, MP4 video listed from highest to lowest resolution, automatic track merging, pause and resume |
| 🎧 Play | Offline playback that remembers your place in each download, speed controls, 15-second skips, lock-screen audio |
| 🧩 Dependencies | Apple APIs only (SwiftUI, AVFoundation, JavaScriptCore, URLSession, MediaPlayer). No third-party SDKs, Swift packages, CocoaPods, Firebase, analytics or backend. |

## 📱 Install from your Mac

1. Clone this repository and open `TubeCache.xcodeproj` in Xcode.
2. In **Signing & Capabilities**, select your own team and automatic signing for **TubeCache** and **ShareExtension**. Use unique bundle IDs if needed.
3. Enable the **same App Group** on both targets. If you replace `group.com.lisenhuang.tubecache`, update the [app entitlements](TubeCache/TubeCache.entitlements), [extension entitlements](ShareExtension/ShareExtension.entitlements) and [SharedInbox.group](Shared/VideoLink.swift).
4. Select the **TubeCache** scheme and your **iPhone (iOS 18+)**. Press **⌘R** to build and run.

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
