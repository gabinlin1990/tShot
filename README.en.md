<p align="center">
  <img src="docs/images/app-icon-128.png" width="96" height="96" alt="tShot icon">
</p>

# tShot

<sub>[简体中文](README.md) | **English**</sub>

[![CI](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/gabinlin1990/tShot/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/gabinlin1990/tShot?label=release)](https://github.com/gabinlin1990/tShot/releases)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey.svg)

A lightweight, native macOS screenshot & screen recording tool. Swift + AppKit + ScreenCaptureKit, zero third-party dependencies. All core features run locally: **no screenshots, recordings, or text are uploaded, no telemetry, no account**.

The only network requests made by the app are for **update checks and update downloads** (public GitHub / Gitee releases). OCR translation uses macOS's on-device translation framework; if a language pack is missing, macOS itself downloads it. See [Network & privacy](#network--privacy) below.

![tShot interface illustration (not a real screenshot)](docs/images/overview.svg)

## Install & first launch

Requires macOS 14 or later.

### One-line install (recommended, direct build)

```bash
curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash
```

The script downloads the latest direct-build `tShot-<version>.zip` from GitHub Releases (falling back to the Gitee mirror if GitHub is unreachable), checks it against the SHA-256 embedded in the script, unpacks it into Applications (or `~/Applications` if `/Applications` isn't writable), strips the quarantine attribute and opens tShot — **no manual right-click → Open step needed**. Want to read the script first:

```bash
curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh -o install.sh
less install.sh && bash install.sh
```

It installs the **direct** build only (non-sandboxed, with the in-app updater); later versions are installed in place via **Check for Updates…** inside tShot, so you don't need to re-run the script. Options: `--dry-run` (download and verify only, leave the install folder untouched), `--install-dir <dir>`, `--local-zip <already-downloaded zip>`, `--version`. The template lives at [scripts/install.sh](scripts/install.sh).

### Manual download (zip)

You can also download the latest `tShot-<version>.zip` from [GitHub Releases](https://github.com/gabinlin1990/tShot/releases) or [Gitee Releases](https://gitee.com/gabinlin/tShop/releases) (both publish the same assets, and the in-app updater falls back between them; the releases also carry the same `install.sh` for a local `bash install.sh`), or build it yourself below.

> **Two variants**: the same codebase and the same bundle id (`io.github.gabinlin1990.tshot`) produces two variants — **direct** (what GitHub / Gitee Releases ship: non-sandboxed, with the in-app updater) and **store** (sandboxed build prepared for the App Store: no updater, no network entitlement, not yet published). Do not install both on the same machine. See [docs/RELEASE.md](docs/RELEASE.md) for packaging and [docs/SANDBOX.md](docs/SANDBOX.md) for details.

First launch steps after a manual install (zip download):

1. Unzip the archive and drag `tShot.app` into your Applications folder.
2. Double-click `tShot.app` in Applications. If macOS says the developer can't be verified or the app won't open, **right-click → Open** on `tShot.app` and confirm "Open"; or go to **System Settings → Privacy & Security** and click "Open Anyway".
3. No Dock icon appears after launch; instead the first-launch guide opens (lists the 10 shortcuts and explains that the menu bar icon can be shown / where Settings is / how to grant permissions: check "Show tShot icon in the menu bar" directly, or click "Open Settings…" / "Open System Settings"; reopen it later from the menu's "Show Guide"). The menu bar icon is hidden by default and can also be enabled in **Settings (⌘,) → General → Menu Bar**.
4. Press **⌃A** to start your first capture, and click "Open System Settings" when prompted; in **System Settings → Privacy & Security → Screen Recording**, enable **tShot** (if it isn't listed, click `+` and add it from Applications), then **quit and reopen tShot**.
5. Other permissions are requested as needed: **Microphone** for voice-over recording; **Camera** for picture-in-picture during recording; **Input Monitoring** may be requested for keystroke display / click highlight during recording.

## Network & privacy

### Nothing is uploaded

- **On-device**: capture, annotation, OCR (text / QR / barcodes), color picker, pin, history shelf, long capture, and recording all run locally.
- **No account, telemetry, ads, crash reporting, or third-party SDKs**; screenshots, recordings, OCR text, and usage data are never sent to a server.
- **Local storage only**: preferences in `UserDefaults`, captures in `Application Support/tShot/shelf`.

### Network features used by the app (read-only, no upload)

| Feature | Trigger | What it does online |
|---|---|---|
| Check for updates | Automatically after launch (at most once every 24 hours) or menu **Check for Updates…** | Reads the public GitHub / Gitee release `appcast.json` over HTTPS (version, checksum, release notes) |
| Download update | Only after you click **Download & Install** in the update panel | Downloads the release zip from GitHub or Gitee, then verifies SHA-256 and an Ed25519 signature locally |

If the network is unavailable, these fail silently / fall back and everything else keeps working. Update metadata is signed and verified against a pinned public key to prevent man-in-the-middle tampering.

**The store variant (App Store build) makes no network requests at all**: the updater is compiled out and its entitlements do not include `network.client`, so the check / download update entry points above do not exist there; only the direct variant keeps them.

### Resource downloads by macOS (not uploads by tShot)

- **OCR translation** (macOS 15+): uses macOS's on-device translation model. If the language pack is not installed yet, macOS prompts and downloads the language resource itself (one-time network access managed by the system). tShot exposes no upload endpoint and does not send text to a tShot service.

## How to use

| Shortcut | Action |
|---|---|
| **⌃A** | Capture (selection overlay) |
| **⌃F** | Full-screen capture (no overlay) |
| **⌃N** | Window capture (frontmost window under the cursor) |
| **⌃W** | Record a selection |
| **⌃V** | Full-screen recording (no overlay) |
| **⌃Y** | Window recording (no overlay; frontmost window under the cursor) |
| **⌃L** | Global color picker |
| **⌃O** | OCR (select a region to recognize) |
| **⌃P** | Pin the latest screenshot on screen |
| **⌃H** | Screenshot history |

> Defaults above are the “Quick Two-Key” scheme = **⌃ + letter** (capture, recording and OCR match iShot's defaults). At the top of Settings → Shortcuts you can switch to “Classic Three-Key” (the original ⌥⌘ set, less likely to clash with other apps) or save the current set with “Save as My Scheme…”.

Screenshot flow: press ⌃A → drag a selection (or click a highlighted window) → annotate on the toolbar → press Return to confirm (copies to clipboard by default; change it in Settings to save directly to a folder / choose a save location… / pin to screen).

To capture multiple windows at once: press ⌃A to open the overlay, then **hold Shift** and click the windows you want (blue outline; click an empty area of the desktop to use the wallpaper as a backing layer); **release Shift** to finish, then annotate / press Return to confirm — only the selected windows are kept at their original positions and layering, and occluded windows are captured in full too.

Dual displays: **Settings → Capture → "Cross-screen capture"** (off by default). When off, hold **⌘** while releasing a drag to keep the other display; when on, it is kept automatically. Then drag a selection on the other display and press Return to confirm — by default the two selections are stitched into one image by screen position, or you can choose "separate captures".

- Annotation tools: `1` rectangle, `2` ellipse, `3` line, `4` arrow, `5` pen, `6` mosaic / privacy redaction, `7` text, `8` number, `9` highlighter, `E` eraser
- Selection shortcuts: `↩` confirm, `U` save as file, `C` copy color, `O` OCR, `S` long capture, `T` pin, `R` / `H` / `V` rotate / flip horizontally / flip vertically, `⌘]` / `⌘[` move layer up / down, `⌘C` force copy, `⌘Z` / `⇧⌘Z` undo / redo, `?` shortcut cheat sheet, `ESC` cancel
- Forgot a key? Press `?` on the overlay; all 10 global hotkeys and selection tool shortcuts are configurable in Settings (global hotkeys also support whole-scheme switching, saving and conflict checks)
- Long capture supports **scrolling in all four directions** (down / up / left / right): enter long-capture mode and scroll inside the selection yourself; the left panel previews and stitches live. When scrolling up, the sticky header stays at the very top of the long image and new content is inserted below it; horizontal scrolling transposes frames to reuse the vertical pipeline (fixed top/bottom bars are excluded, left/right sidebars are handled as bands, and the result is transposed back on export); scrolling back over already-captured content is ignored instead of being stitched again
- Recording flow: press ⌃W → select a region → choose frame rate (10–60 fps) / resolution (Native / 1080p / 720p) / countdown / cursor / system audio / microphone / live annotation / keystroke display / camera overlay on the control bar → press Return or click "Start Recording"; while recording you can pause or stop from the menu bar, and trim (multiple kept ranges) before saving. Full-screen / window recording use ⌃V / ⌃Y for a direct start (they reuse the last control-bar options; a countdown applies if set). GIF / HEIC animations have no audio

Full operation reference: [docs/USAGE.md](docs/USAGE.md) (Chinese).

## Features

- **Capture**: native-resolution frozen-screen overlay, window highlight / click to select, **multi-window capture (hold Shift to pick windows / desktop backing)**, snapping and 8-way resize, cross-screen selection, numeric selection editing, direct full-screen / window capture, delayed capture (3 / 5 / 10 s), repeat last selection, rotate / flip image, include-cursor toggle, filename template
- **Annotation**: rectangle, ellipse, line, arrow, pen, highlighter, text, number, privacy redaction (mosaic / Gaussian blur / solid fill), eraser; multi-select / batch move-delete-duplicate, layer order (⌘] / ⌘[), opacity, text background / border / shadow, arrow & line solid / dashed / dotted and double-headed arrows; custom HSV color picker and presets, line width / font size / font family, move / resize / rotate arrow after selection / double-click to re-edit, undo & redo
- **Long capture** (scroll manually up / down / left / right; fixed top / bottom / side bars handled), **Pin** (keep on screen: resize, opacity, click-through; ⌃P pins the latest), **History** (thumbnail grid, Space for Quick Look preview; re-edit annotations / crop, direct OCR, and one-click "Edit" from the capture notification)
- **OCR**: local Vision, offline text recognition plus QR / barcode detection, 20 recognition languages (all selected by default, configurable in Settings), switchable Accurate / Fast modes; result panel supports system offline translation (macOS 15+, selectable language pair; the translation opens in a side panel while the main panel always shows the original text)
- **Color picker**: global picker (⌃L) and overlay picker (`C`); HEX / RGB / HSL formats; click a recent color swatch to copy
- **Recording**: selection recording plus direct full-screen / window recording (⌃V / ⌃Y); outputs MP4 (H.264 / HEVC) or GIF / HEIC animation (no audio); system audio + microphone (selectable microphone device, audio level meter, mixed into one track); live annotation, keystroke display, camera picture-in-picture (the Cam toggle is greyed out with a notice when no camera is detected, re-checked each time you enter the recording selection); frame rate / resolution / countdown / cursor toggles, pause / resume, post-recording preview, multi-range trim / cut middle / stitch
- **Automation & integration**: Shortcuts App Intents (capture / OCR / color picker / pin / history etc.) and `tshot://` URL scheme; all 10 global hotkeys are configurable (two built-in schemes, Quick Two-Key / Classic Three-Key, plus your own saved schemes)
- **Output & interface**: configurable confirm action (copy to clipboard / save directly to folder / choose save location… / pin to screen); image formats PNG / JPEG / HEIC / TIFF + quality; 11 UI languages, launch at login, hideable menu bar icon, respects Reduce Motion / Increase Contrast / Reduce Transparency, VoiceOver announcements and keyboard focus support

More details and known limitations: [docs/FEATURES.md](docs/FEATURES.md) (Chinese).

## Build from source

```bash
git clone git@github.com:gabinlin1990/tShot.git
cd tShot
open tShot.xcodeproj    # ⌘R in Xcode
bash scripts/test.sh    # or run typecheck + unit tests from the CLI
```

Building from source requires **Xcode 27 or later** (the project uses the new `project.xcproj` format, which older Xcode versions cannot open). See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Documentation

| Document | Contents |
|---|---|
| [docs/USAGE.md](docs/USAGE.md) | Full operation table, first-time permissions |
| [docs/FEATURES.md](docs/FEATURES.md) | Feature details and known limitations |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Architecture and capture flow |
| [docs/MEMORY.md](docs/MEMORY.md) | Memory floor, measurement method, releasability conventions (Chinese) |
| [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) | Coding conventions, extension guide, development & release |
| [docs/TESTING.md](docs/TESTING.md) | Testing approach |
| [docs/SANDBOX.md](docs/SANDBOX.md) | Dual variants (direct / store) and App Sandbox |
| [docs/RELEASE.md](docs/RELEASE.md) | Packaging, release, auto-update |
| [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) | Changes / contributing / security |
| [Issues](https://github.com/gabinlin1990/tShot/issues/new/choose) | Bug reports / feature requests (templates available) |

> Please file issues on [GitHub Issues](https://github.com/gabinlin1990/tShot/issues). The [Gitee repository](https://gitee.com/gabinlin/tShop) is a mirror only (code, tags and releases are synced); issues / PRs opened on Gitee are not guaranteed to be seen.

> Project documentation under `docs/` is currently in Chinese only.

## License

[Apache License 2.0](LICENSE) © 2026 linjiabin
