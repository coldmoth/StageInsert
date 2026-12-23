# StageInsert

A free, open-source (GPLv3), native macOS live audio plugin host for digital mixing console USB inserts, monitor correction, and low-latency bus processing.

## Features (In Active Development)
- **Native macOS UI** (SwiftUI + AppKit) — dark, matte, distraction-free pro-audio interface.
- **Low-Latency C++20 Engine** (JUCE headless + CoreAudio) — lock-free real-time audio path, NaN/clip protection, 10 ms clickless True Bypass.
- **AU & VST3 Hosting** — native Audio Unit and VST3 support on Apple Silicon.
- **Insert & Bus Workflow** — vertical channel strips + compact horizontal view, per-slot latency reporting, Trim/Phase, PFL/Listen bus, and Global Snapshots.

## Building from Source (macOS 14+ / Xcode + Homebrew)

```bash
brew install cmake ninja
./scripts/build.sh
open build/StageInsert.app
```

## Running Engine Tests

```bash
cmake -S Engine -B build/engine -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build/engine
ctest --test-dir build/engine --output-on-failure
```

## License

GNU General Public License v3.0 (GPLv3).
