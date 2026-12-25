<p align="center">
  <img src="docs/images/app-icon-128.png" width="96" height="96" alt="tShot icon">
</p>

# tShot

<sub>[简体中文](README.md) · English</sub>

[![CI](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/gabinlin1990/tShot?label=release)](https://github.com/gabinlin1990/tShot/releases)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey.svg)

A lightweight, native macOS screenshot and screen-recording tool built with Swift, AppKit and ScreenCaptureKit. Zero third-party dependencies. All core features run locally: **no screenshots, recordings or text are uploaded, no telemetry, no account**.

The only network requests made by the app are for **update checks and update downloads** (public GitHub / Gitee releases). OCR translation uses macOS's on-device translation framework; if a language pack is missing, macOS itself downloads it from the system. See [Network & privacy](#network--privacy) below.

![tShot interface illustration (not a real screenshot)](docs/images/overview.svg)

## Install

Requires macOS 14 or later.

Download the latest release from [GitHub Releases](https://github.com/gabinlin1990/tShot/releases) or [Gitee Releases](https://gitee.com/gabinlin/tShop/releases) (both publish the same assets, and the in-app updater falls back between them).

On first use, grant **System Settings → Privacy & Security → Screen Recording → tShot**, then restart the app. Additional permissions are requested on demand: **Microphone** for narration in recordings, and **Accessibility** only if you enable the experimental auto-scroll for long capture.

## Network & privacy

### Nothing is uploaded

- **On-device**: capture, annotation, OCR (text / QR / barcodes), color picker, pin, history shelf, long capture and recording all run locally.
- **No account, telemetry, ads, crash reporting or third-party SDKs**; screenshots, recordings, OCR text and usage data are never sent to a server.
- **Local storage only**: preferences in `UserDefaults`, captures in `Application Support/tShot/shelf`.

### Network features used by the app (read-only, no upload)

| Feature | Trigger | What it does online |
|---|---|---|
| Check for updates | Automatically after launch (at most once every 24 hours) or menu **Check for Updates…** | Reads the public GitHub / Gitee release `appcast.json` over HTTPS (version, checksum, release notes) |
| Download update | Only after you click **Download & Install** in the update panel | Downloads the release zip from GitHub or Gitee, then verifies SHA-256 and an Ed25519 signature locally |

If the network is unavailable, these fail silently / fall back and everything else keeps working. Update metadata is signed and verified against a pinned public key to prevent man-in-the-middle tampering.

### Resource download by macOS (not an upload by tShot)

- **OCR translation** (macOS 15+): uses macOS's on-device translation model. If the language pack is not installed yet, macOS prompts and downloads the language resource itself (one-time network access managed by the system). tShot exposes no upload endpoint and does not send text to a tShot service.

## Features

- **Capture**: frozen-screen overlay at native resolution, window click-to-select, multi-window capture (hold Shift to pick windows / desktop background), snapping and 8-way resize, cross-screen selection, numeric selection input, full-screen / window shortcuts, delayed capture, repeat last selection, rotate / flip, optional mouse pointer, filename templates
- **Annotate**: rectangle, ellipse, line, arrow, brush, highlighter, text, numbered steps, mosaic; editable and selectable annotations, undo / redo, custom HSV palette
- **Long capture** (scroll down), **Pin** (always-on-top floating image: resize, opacity, click-through), **History** (thumbnail shelf with Quick Look)
- **OCR**: local Vision text recognition plus QR / barcode; result panel with copy / open link; on-device translation on macOS 15+
- **Color picker**: global hotkey and in-overlay picker; HEX / RGB / HSL formats and recent colors
- **Recording**: region recording to MP4 (H.264 + AAC) or GIF, system audio + microphone mixed into one track, frame rate / resolution / countdown / cursor controls, pause / resume, post-recording preview and trim
- **Output**: confirm action (copy / save to folder / Save As… / pin), PNG / JPEG / HEIC / TIFF + quality, default save folder, Chinese / English UI

## Default shortcuts

| Shortcut | Action |
|---|---|
| **⌥⌘A** | Capture selection |
| **⌥⌘F** | Full-screen capture |
| **⌥⌘W** | Window capture |
| **⌥⌘R** | Region recording |
| **⌥⌘C** | Global color picker |
| **⌥⌘O** | OCR selection |
| **⌥⌘P** | Pin latest capture |
| **⌥⌘H** | Capture history |

Inside the overlay: `1`–`9` tools, `↩` confirm, `U` Save As, `C` copy color, `O` OCR, `S` long capture, `T` pin, `R / H / V` rotate / flip, `⌘Z / ⇧⌘Z` undo / redo, `?` shortcut sheet, `ESC` cancel. All hotkeys are configurable in Settings.

## Build from source

```bash
git clone git@github.com:gabinlin1990/tShot.git
cd tShot
open tShot.xcodeproj    # build & run in Xcode
bash scripts/test.sh    # or run typecheck + unit tests from the CLI
```

## Documentation

- [docs/USAGE.md](docs/USAGE.md) — full usage table and permissions
- [docs/FEATURES.md](docs/FEATURES.md) — feature details and known limitations
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — layers and capture pipeline
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) — conventions and extension guides
- [docs/RELEASE.md](docs/RELEASE.md) — packaging, update feeds and signing
- [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md)

## License

[Apache License 2.0](LICENSE) © 2026 linjiabin
