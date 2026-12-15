# ytmusic-ios

Lightweight, native **Swift + SwiftUI** YouTube Music client for iOS — designed to stay fast, battery-friendly, and memory-efficient on older devices like **iPhone XR (3 GB RAM, A12 Bionic)**, with a Linux-first development workflow.

## Goals

- **Truly native & lightweight**: 100% Swift + SwiftUI + `AVFoundation` (hardware-decoded AAC/HLS audio, target `< 60 MB` RAM while playing, zero persistent browser/WebView overhead).
- **Commute-ready background playback**: Reliable Lock Screen & Bluetooth/headset controls (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`), next-track prefetch, and seamless auto-next when the screen is locked.
- **Smart & Dithered Shuffle**: Artist- and album-spread shuffle (inspired by `ytm-rs` / Spotify's 2014 dithered shuffle) plus Smart Shuffle via YouTube Music radio recommendations.
- **Synced Lyrics**: Time-synced (line & word-level) lyrics from LRCLib, Unison / Better Lyrics, and YouTube Music fallback — rendered cleanly without heavy GPU shaders.
- **Linux-friendly workflow**: Core logic lives in a pure-Swift cross-platform package (`Packages/YTMCore`) testable directly on Linux with `swift test`; iOS `.ipa` builds run via **GitHub Actions (`macos-latest`)** or **`xtool`** and sideload cleanly onto iPhone XR via **SideStore**.

## Project Layout

```text
ytmusic-ios/
├── PLAN.md                         # Full architecture & phased roadmap
├── docs/
│   └── LINUX_WORKFLOW.md           # Developing on Linux + GitHub Actions / xtool + SideStore
├── Packages/
│   └── YTMCore/                    # Pure Swift core (builds & tests on Linux + iOS)
│       ├── Package.swift
│       ├── Sources/YTMCore/
│       │   ├── Models.swift
│       │   ├── DitheredShuffle.swift
│       │   └── LRCParser.swift
│       └── Tests/YTMCoreTests/
│           └── YTMCoreTests.swift
├── App/                            # Native iOS SwiftUI app
│   ├── project.yml                 # XcodeGen specification
│   └── Sources/
│       ├── YTMApp.swift
│       ├── ContentView.swift
│       └── Player/
│           └── AudioPlayerManager.swift
└── .github/
    └── workflows/
        └── build-ipa.yml           # Linux unit tests + macOS unsigned .ipa build
```

## Quick Start on Linux

1. Install Swift on Linux (e.g. via `swiftly`) and run core unit tests:
   ```bash
   cd Packages/YTMCore
   swift test
   ```
2. Push to `main` (or trigger the workflow manually in GitHub Actions) to build an unsigned `YTMiOS.ipa` artifact.
3. Sideload `YTMiOS.ipa` on your iPhone XR using **SideStore** (see [docs/LINUX_WORKFLOW.md](docs/LINUX_WORKFLOW.md)).

See [PLAN.md](PLAN.md) for the full technical design and implementation milestones.
