# StageInsert

A free, open-source (**GPLv3**), native macOS live audio plugin host (AU + VST3) built for digital mixing console USB inserts, monitor correction, and low-latency bus processing.

[![Download for macOS (.dmg)](https://img.shields.io/badge/Download_for_macOS_%28.dmg%29-Latest_Release-639B7D?style=for-the-badge&logo=apple&logoColor=white&labelColor=1C1D20)](https://github.com/coldmoth/StageInsert/releases/latest/download/StageInsert-arm64.dmg)

[![GitHub Release](https://img.shields.io/github/v/release/coldmoth/StageInsert?style=flat-square&color=639B7D&labelColor=1C1D20)](https://github.com/coldmoth/StageInsert/releases/latest)
![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20%28Apple%20Silicon%29-34373D?style=flat-square&labelColor=1C1D20)
[![License: GPLv3](https://img.shields.io/badge/License-GPLv3-34373D?style=flat-square&labelColor=1C1D20)](LICENSE)

![StageInsert Rack & Master Meters](docs/screenshots/stageinsert-rack.png)

## Key Features (v1.0)

- **Native macOS UI (SwiftUI + AppKit):** Matte-graphite, distraction-free FOH interface with Vertical **Strips** & compact **List** views, tabular monospaced readouts, Quick Channel Search (`⌘F`), and Shortcuts Reference (`⌘/`).
- **Real-Time C++20 Audio Engine (CoreAudio + JUCE 9):** Lock-free real-time DSP path, `AudioWorkgroup` multicore fan-out, NaN/clip speaker safety clamp (`SAFE`), 10 ms clickless True Bypass, Zero-Latency Slot Power Off, and high-latency PDC dry-path compensation.
- **Crash-Resilient AU & VST3 Hosting:** Out-of-process plugin scanner with watchdog & blacklist management, live plugin window previews, per-instance window position memory, and Single Plugin Window Mode.
- **Live Show Workflow:**
  - **Summing Buses & I/O Matrix (`⌘M`)** with sticky headers and `Auto 1:1` patching.
  - **Consolidated Master Output & PFL Meters (`⌥⌘M`)** with per-output clip & `SAFE` clamp diagnostics.
  - **4-Group Channel Linking**, **Global Snapshots + Cue Sidebar (`⌥⌘K`)**, **Show Mode (`⇧⌘L`)** lock, and crash-recovery autosave.
  - **Undo/Redo (`⌘Z` / `⇧⌘Z`)**, **Channel Strip Presets (`.stagechain`)**, **Session Templates**, and default `~/Documents/StageInsert/` project storage.
- **Onboarding, Updates & Support:** 3-step First-Run Setup Assistant, EdDSA-verified Sparkle 2 in-app updates (guarded against live audio / Show Mode), and one-click sanitized `Help -> Export Diagnostics…` ZIP export.

## Installation (macOS 14+ / Apple Silicon arm64)

> **Note:** StageInsert is free, open-source software signed ad-hoc (no Apple Developer ID / Notarization).

### Option 1 — Download DMG (Recommended)
1. Download [**StageInsert-arm64.dmg**](https://github.com/coldmoth/StageInsert/releases/latest/download/StageInsert-arm64.dmg) (or pick a specific version from [**Releases**](https://github.com/coldmoth/StageInsert/releases/latest)).
2. Open the DMG and drag **StageInsert.app** into **Applications**.
3. Clear the macOS Gatekeeper quarantine flag before first launch:
   ```bash
   xattr -cr /Applications/StageInsert.app
   ```

### Option 2 — Homebrew Cask (from repository checkout)
```bash
brew install --no-quarantine ./Casks/stageinsert.rb
```

## Building from Source (macOS 14+ / Xcode + Homebrew)

```bash
brew install cmake ninja
./scripts/build.sh --release --version 1.0.0
open build/StageInsert.app
```

To package a distributable `.dmg`:
```bash
./scripts/package-dmg.sh --version 1.0.0
```

## Running Engine Tests

```bash
cmake -S Engine -B build/engine -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build/engine --parallel
ctest --test-dir build/engine --output-on-failure
```

## License

GNU General Public License v3.0 ([LICENSE](LICENSE)).
