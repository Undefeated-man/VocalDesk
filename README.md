<div align="center">

# VocalDesk

**Free, lightweight, open-source multitrack vocal recording, mixing & lyric-video studio.**  
A fast, clutter-free alternative to Adobe Audition and Audacity built for singers, cover artists, and voice creators.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%20%7C%20Windows%20%7C%20Linux-informational.svg)](https://github.com/Undefeated-man/VocalDesk/releases)
[![Release](https://img.shields.io/github/v/release/Undefeated-man/VocalDesk)](https://github.com/Undefeated-man/VocalDesk/releases/latest)
[![Stars](https://img.shields.io/github/stars/Undefeated-man/VocalDesk?style=social)](https://github.com/Undefeated-man/VocalDesk/stargazers)

**English** · [简体中文](README.zh-CN.md)

</div>

---

## Why VocalDesk?

Recording a song cover shouldn't require navigating 200 menus in Adobe Audition or setting up complex routing before singing a single note. **VocalDesk** opens straight into a ready-to-record **Backing + Vocal** workspace so you can drop in an instrumental, arm your vocal track, and start singing in seconds — **100% free, no subscriptions, no watermarks, no account required**.

### Highlights

- **Open-to-Record Simplicity**: Launches directly into a pre-configured **Backing + Vocal** studio. Arm any track (`R`), Mute (`M`), Solo (`S`), adjust post-fader volume & pan, and use the smart **Spacebar** (remembers whether you were playing or recording).
- **Effortless Multitrack Editing**: Drag & drop WAV / MP3 / M4A / AIFF audio, split at the playhead (`⌘B` / `Ctrl+B`), drag & snap to beats, automatic **equal-power crossfade** on overlapping takes (zero clicks/pops), same-track bounce/merge (`⌘J`), and full undo/redo.
- **Studio-Grade Vocal Chain & 5 Built-in Presets**:
  - One-click presets: **Dry**, **Clear Vocal (清澈人声)**, **KTV**, **Studio Booth (录音棚)**, and **Bathroom (浴室)**.
  - Independent **Wet/Dry Mix**, **Space Size**, **Pre-Delay**, and **Brightness** spatial reverb controls.
  - Interactive **4-band Parametric EQ** with real-time draggable frequency curve, **Dynamics Compressor**, and **Noise Gate**.
- **Built-in 3-Line Lyrics Teleprompter**: Never forget lyrics mid-take. Supports plain text (auto-paced by character/syllable count + automatic horizontal stepping on extra-long lines), **LRC timestamped lyrics** (including QQ Music `.lrc` exports), and manual `←` / `→` page turning.
- **One-Click Mix, Stems & Subtitle Cover Video Export**:
  - Export **Lossless WAV**, **256 kbps AAC M4A**, or **0:00-aligned individual Track Stems**.
  - Export ready-to-share **Subtitle Cover Videos (MP4)** with **Spinning Vinyl**, **Luminous Flow**, **Custom Image**, or **Muted Custom Video** backgrounds, calligraphy/handwriting fonts, and per-screen duration fine-tuning before export.
- **Recording Safety & Latency Tools**: Automatic hardware latency compensation + ms fine-tune slider, loopback latency calibration, sample-accurate metronome with 1/2-bar count-in, and Bluetooth HFP protection on macOS.
- **Crafted Visual Experience**: Adaptive Light & Dark modes, high-contrast studio controls, translucent frosted panels over a subtle 3D ambient particle surface, and customizable temp-cache auto-cleanup.

---

## Download (Free)

Grab the latest prebuilt release for your OS from [**GitHub Releases**](https://github.com/Undefeated-man/VocalDesk/releases/latest):

| Platform | Package | Notes |
| :--- | :--- | :--- |
| **macOS (Apple Silicon, macOS 15+)** | `VocalDesk-*-macos-arm64.zip` | Pure native Swift + SwiftUI + AVAudioEngine (~3.7 MB) |
| **Windows (x64)** | `VocalDesk-*-win-x64-setup.exe` / `.zip` | Cross-platform desktop studio (Electron + Web Audio) |
| **Linux (x86_64)** | `VocalDesk-*-linux-x86_64.AppImage` | Portable AppImage, chmod +x and run |

> **macOS Gatekeeper note**: The public macOS build is ad-hoc signed. On first launch, right-click `VocalDesk.app` → **Open**, or allow it in **System Settings → Privacy & Security → Open Anyway**.

---

## Build from Source

### macOS Native Edition (Swift 6 / macOS 15+)

```bash
swift test
swift run VocalDeskAuditCLI
./scripts/build-app.sh --release
./scripts/verify-clean.sh dist/VocalDesk.app
```

### Windows & Linux Cross-Platform Edition (`desktop/`)

```bash
cd desktop
pnpm install
pnpm test
pnpm run build
# Package installers:
pnpm run pack:win    # Windows .exe & .zip
pnpm run pack:linux  # Linux .AppImage
```

---

## Support & Star

VocalDesk is completely **free and open-source** under the [MIT License](LICENSE).  
If it helps you record covers, mix vocals, or export lyric videos faster, **please give this repository a ⭐ Star** — it helps other independent singers and creators discover the project!
