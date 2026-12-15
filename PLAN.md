# ytmusic-ios — Architecture & Implementation Plan

A lightweight, native **Swift + SwiftUI** YouTube Music client tailored for **iPhone XR (A12 Bionic, 3 GB RAM)** and developed primarily on **Linux**.

---

## 1. Design Principles & Hardware Targets

- **Target Device**: iPhone XR (iOS 17.0+, 3 GB RAM, LCD 60Hz, A12 Bionic).
- **Memory Budget**: `< 60 MB` steady-state RAM during playback + synced lyrics.
- **Battery Efficiency**:
  - Hardware-decoded **AAC / HLS** via native `AVPlayer` (never software-decode Opus/WebM on CPU).
  - No persistent `WKWebView`; `WKWebView` is created only during Google sign-in and destroyed immediately after capturing cookies into iOS Keychain.
  - Avoid continuous GPU shaders / heavy multi-layer `.blur()` animations on the Now Playing screen; prefer a static/crossfaded blurred artwork image generated once per track.
- **Linux-First Testability**:
  - Keep networking, InnerTube JSON parsing, queue/shuffle algorithms, and lyrics parsers inside `Packages/YTMCore` (pure Swift + `Foundation` only, zero UIKit/SwiftUI imports) so `swift test` runs natively on Linux in seconds.

---

## 2. Technical Architecture

```text
┌──────────────────────────────────────────────────────────┐
│                 App/ (SwiftUI + iOS APIs)                │
│  ┌──────────────┐  ┌────────────────┐  ┌──────────────┐ │
│  │ SwiftUI Views│  │ AudioPlayerMgr │  │ AuthWebView  │ │
│  │ (Home/Lyrics)│  │ (AVPlayer +    │  │ (Temporary   │ │
│  │              │  │  MediaPlayer)  │  │  WKWebView)  │ │
│  └──────┬───────┘  └───────┬────────┘  └──────┬───────┘ │
│         └──────────────────┼──────────────────┘         │
│                            ▼                            │
│              iOS Keychain / File Cache                  │
└────────────────────────────┬────────────────────────────┘
                             ▼
┌──────────────────────────────────────────────────────────┐
│          Packages/YTMCore (Pure Swift, Linux+iOS)        │
│  ┌──────────────┐  ┌────────────────┐  ┌──────────────┐ │
│  │ InnerTubeAPI │  │ Queue &        │  │ LyricsEngine │ │
│  │ (WEB_REMIX + │  │ DitheredShuffle│  │ (LRCLib,     │ │
│  │  visionOS)   │  │ + SmartShuffle │  │  Unison, YTM)│ │
│  └──────────────┘  └────────────────┘  └──────────────┘ │
└──────────────────────────────────────────────────────────┘
```

### Key Subsystems (Informed by `ytm-rs` Patterns)

#### A. YouTube Music API (`InnerTubeAPI`)
- **Browse / Search / Library / Radio**:
  - Endpoint: `https://music.youtube.com/youtubei/v1/{browse,search,next,like/like}`
  - Client context: `WEB_REMIX` (with live `clientVersion` + `visitorData` fetched once per 24h from `music.youtube.com` and cached on disk; anonymous requests include `SOCS=CAISAiAD`).
  - Signed-in requests attach `Cookie` header + `Authorization: SAPISIDHASH <unix_ts>_<sha1_hex>` where `sha1_hex = SHA1("<unix_ts> <SAPISID> https://music.youtube.com")` (computed via `CryptoKit.Insecure.SHA1` on iOS or a small pure-Swift SHA1 in `YTMCore` for Linux tests).
- **Audio Stream Resolution (`/player`)**:
  - Primary path: `visionOS` InnerTube `/player` client (returns plain AAC `itag 140` / `139` and `hlsManifestUrl` with AAC `itag 234` without requiring signature deobfuscation or a PO token).
  - Why this is ideal for iOS: `AVPlayer` natively plays both progressive AAC (`itag 140`) and **HLS (`hlsManifestUrl`)**. When YouTube throttles/cuts progressive URLs at 1 MiB, falling back to `hlsManifestUrl` plays smoothly with zero custom segment buffering required.
  - Fallback path (if YouTube adds JS cipher requirements later): iOS ships with native **`JavaScriptCore`** (`JSContext`), so any lightweight signature solver can run natively without bundling Node.js or QuickJS.
  - Original audio track selection: inspect `xtags` (base64 protobuf containing `acont=original`) or `audioTrack.audioIsDefault == true` to avoid accidentally playing auto-dubbed tracks.

#### B. Sign-In (`WKWebView` → iOS Keychain)
- Open `https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F` inside a modal `WKWebView`.
- Observe navigation + `WKWebsiteDataStore.httpCookieStore.getAllCookies()` until landing on `music.youtube.com` with a valid `SAPISID` cookie.
- Serialize the cookie string into **iOS Keychain** (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlock`), dismiss and deallocate `WKWebView`.

#### C. Audio Playback & Background Commute Reliability (`AudioPlayerManager`)
- Configure `AVAudioSession.sharedInstance()` with category `.playback`, mode `.default`.
- Enable `UIBackgroundModes: [audio]` in `Info.plist` (already configured in `App/project.yml`).
- Reuse a **single `AVPlayer`** instance across tracks to keep the audio session active when locked.
- Handle audio interruptions (phone calls, navigation voice prompts) and route changes (Bluetooth/earphone disconnect → pause).
- Update `MPNowPlayingInfoCenter` (title, artist, album, duration, elapsed time, artwork) and bind `MPRemoteCommandCenter` (play, pause, toggle, next, previous, scrub seek).
- **Prefetching**: When the current track reaches ~75% (or within 20s of the end), resolve the next queue track's stream URL in the background so track transitions are instant even on flaky mobile data.

#### D. Shuffle & Smart Shuffle (`DitheredShuffle`)
- Already implemented as a starter in `Packages/YTMCore/Sources/YTMCore/DitheredShuffle.swift`.
- Uses **Spotify's 2014 Dithered Shuffle** (same approach as `ytm-rs`):
  - Groups tracks by artist, and within each artist spreads their albums evenly.
  - Places each artist's tracks evenly across `[0, 1]` with slight random jitter, then merges so the same artist never plays back-to-back (unless mathematically unavoidable), while also respecting the currently playing track's artist.
- **Smart Shuffle**: Calls InnerTube `/next` (radio endpoint) for the current or seed tracks and interleaves recommended tracks at configurable intervals (e.g., 1 recommendation every 3 playlist tracks).

#### E. Synced Lyrics (`LyricsEngine`)
- Provider priority chain (all lightweight HTTP GETs, no browser required):
  1. **LRCLib** (`https://lrclib.net/api/get` & `/api/search`) — fast, free, clean LRC synced + plain fallback.
  2. **Unison / Better Lyrics** (`https://unison.betterlyrics.org/lyrics`) — word/syllable-synced lyrics when available.
  3. **YouTube Music Lyrics tab** (via `/next` → `browse` lyrics endpoint) — reliable plain-text fallback.
- Cache fetched lyrics locally in `Application Support/LyricsCache/` keyed by `videoId` so repeat plays need zero network.
- UI sync: Driven by `AVPlayer.addPeriodicTimeObserver` (~5–10 Hz for line sync; ~20 Hz only while the lyrics sheet is actually visible on screen, paused automatically when the app enters background).

---

## 3. Phased Implementation Roadmap

### Phase 0 — Tooling & Pipeline Verification (Day 1)
- [x] Scaffold `YTMCore` pure-Swift package + `App/` SwiftUI skeleton + `XcodeGen` `project.yml`.
- [x] Set up `.github/workflows/build-ipa.yml` (`swift test` on Linux + unsigned `.ipa` on `macos-latest`).
- [ ] Verify GitHub Actions builds a valid `YTMiOS.ipa` artifact.
- [ ] Install **SideStore** on iPhone XR and sideload the starter `YTMiOS.ipa` to verify end-to-end installation.

### Phase 1 — Core Playback & Search MVP
- [ ] Implement `InnerTubeClient` in `YTMCore`:
  - Anonymous `WEB_REMIX` search (songs, playlists, albums).
  - `visionOS` `/player` audio stream resolver (AAC `itag 140` + HLS `hlsManifestUrl` fallback + original track `xtags` filter).
- [ ] Connect `AudioPlayerManager` (`AVPlayer`) to resolved URLs with `AVAudioSession`, Lock Screen metadata, and remote commands.
- [ ] Build clean SwiftUI screens: Search, Now Playing sheet, persistent Mini Player bar.
- [ ] Field-test on iPhone XR with screen locked + Bluetooth earphones.

### Phase 2 — Queue, Dithered Shuffle & Smart Shuffle
- [ ] Integrate `DitheredShuffle` into `QueueManager` (play next, add to queue, reorder, repeat modes, unshuffle back to original order).
- [ ] Implement next-track URL prefetching + automatic retry on HTTP 403/expired `googlevideo` URLs.
- [ ] Add Smart Shuffle (InnerTube `/next` radio track interleaving).

### Phase 3 — Synced Lyrics
- [ ] Implement `LyricsClient` in `YTMCore` (LRCLib → Unison → YTM plain fallback) + disk cache.
- [ ] Extend `LRCParser` to support enhanced LRC / word-level timestamps (`<mm:ss.xx>`) and timing offset per song.
- [ ] Build lightweight SwiftUI `LyricsView` with auto-scroll, tap-line-to-seek, and background-pause optimization (stops UI timer when screen locks).

### Phase 4 — Google Sign-In & Personal Library
- [ ] Build `GoogleLoginSheet` (`WKWebView`) → capture `SAPISID` + cookies → store in Keychain.
- [ ] Add `SAPISIDHASH` request signing in `InnerTubeClient`.
- [ ] Build Home feed (Quick Picks, Listen Again, Mixes) and Library tab (Liked Songs, Playlists, Albums, History).
- [ ] Add Like/Unlike toggle from Now Playing & Lock Screen.

### Phase 5 — Commute Polish & Offline Cache
- [ ] Offline cache for favorite songs/playlists (`.m4a` + `.lrc` saved in `Application Support`, playable with zero signal).
- [ ] Artwork disk cache with memory cap (`NSCache` bounded to ~20 MB for iPhone XR).
- [ ] Audio normalization (using `loudnessDb` from `/player` response) & Sleep Timer.
- [ ] Optional: `xtool` local Linux build setup for faster iteration without waiting on CI.

---

## 4. Non-Goals (Keeping It Light)

To preserve iPhone XR RAM and battery, the following are intentionally out of scope for v1:
- Music video playback (audio-only focus).
- Heavy WebGL/Metal animated mesh backgrounds.
- Discord Rich Presence / AirPlay 2 custom protocol (iOS system AirPlay route picker handles AirPlay natively via `AVRoutePickerView`).
