# Linux Development Workflow for ytmusic-ios

You can develop, test, build, and install `ytmusic-ios` on your iPhone XR **entirely from a Linux laptop** — no Mac required.

---

## 1. Local Development & Testing on Linux

All core business logic (InnerTube API, JSON parsing, `DitheredShuffle`, `LRCParser`, `LyricsClient`) lives in `Packages/YTMCore`, which depends only on Swift `Foundation`.

### Install Swift on Linux
The cleanest way on modern Linux distros (Ubuntu, Debian, Fedora, Arch) is [`swiftly`](https://www.swift.org/install/linux/):

```bash
curl -L https://swiftlang.github.io/swiftly/swiftly-install.sh | bash
source ~/.bashrc # or ~/.zshrc
swiftly install latest
swift --version
```

### Run Core Tests Locally
```bash
cd Packages/YTMCore
swift test
```

### Editor Setup (VS Code / Neovim / Zed)
- **VS Code**: Install the official **Swift** extension (`swiftlang.swift-vscode`) — it automatically uses `sourcekit-lsp` bundled with Swift on Linux.
- **Neovim / Zed**: Configure `sourcekit-lsp` (included in your Swift toolchain).

> Note: Files under `App/Sources/` import `SwiftUI` and `AVFoundation`, which are Apple-only SDKs. Keep UI code thin and move all testable logic into `Packages/YTMCore` so you get instant compiler feedback and unit tests on Linux.

---

## 2. Building `.ipa` Without a Mac

### Option A: GitHub Actions (Recommended — Zero Local SDK Setup)
`.github/workflows/build-ipa.yml` runs automatically on push to `main` (and supports manual `workflow_dispatch`):
1. Runs `swift test` for `YTMCore` on `ubuntu-latest`.
2. Runs **XcodeGen** + **`xcodebuild`** on `macos-latest` to compile an unsigned `YTMiOS.ipa`.
3. Uploads `YTMiOS.ipa` as a downloadable build artifact.

> Tip: Keep the repository **Public** if you want unlimited free `macos-latest` GitHub Actions minutes. Private repositories consume monthly quota at a 10x multiplier for macOS runners.

### Option B: Local Build & USB Deploy on Linux with `xtool` (Optional, Faster Iteration)
If you want to compile and deploy SwiftUI changes directly from Linux without waiting for GitHub Actions:
1. Check out [`xtool-org/xtool`](https://github.com/xtool-org/xtool).
2. Download `Xcode.xip` once from Apple Developer Downloads (~8 GB) and run `xtool setup` to extract the iOS SDK locally on Linux.
3. Build and install directly over USB to your iPhone XR.

---

## 3. Sideloading & Auto-Refresh on iPhone XR (SideStore)

Without a paid Apple Developer account ($99/year), free sideloaded apps expire every 7 days. **SideStore** solves this by letting your iPhone resign and refresh apps directly on-device over Wi-Fi.

### One-Time Setup
1. Follow the official SideStore guide ([sidestore.io](https://sidestore.io/)) using Linux (`AltServer-Linux` / `jitterbugpair`) or Windows once to install **SideStore** onto your iPhone XR.
2. Enable **Developer Mode** on iPhone XR (*Settings → Privacy & Security → Developer Mode*).
3. Install the pairing file and StosVPN / WireGuard loopback VPN required by SideStore.

### Installing `YTMiOS.ipa`
1. Download `YTMiOS.ipa` from the latest GitHub Actions run directly in Safari on your iPhone XR.
2. Open **SideStore** → tap **+** → select `YTMiOS.ipa`.
3. Once installed, **SideStore** can refresh `ytmusic-ios` automatically every few days using an **Apple Shortcuts Automation** (e.g., *When connected to charger + Wi-Fi → Run SideStore Refresh*).
