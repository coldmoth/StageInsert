# StageInsert — Project Agent Guidelines

StageInsert is a free, open-source (GPLv3), macOS-native live audio plugin host (AU + VST3) designed for digital console USB inserts, monitor correction, and low-latency bus routing.

## Architecture Boundaries
- `Engine/` (C++20 + JUCE): Real-time audio engine, CoreAudio device management, AU/VST3 plugin loading, chain/bus DSP, clickless bypass, latency accounting, and offline C++ tests (`Tests/`). Exposed ONLY through the flat C ABI in `Bridge/include/StageInsertEngine.h`.
- `Bridge/`: Flat C ABI header (`StageInsertEngine.h`) and modulemap (`module.modulemap`) for Swift. Never leak C++ or JUCE headers into `App/`.
- `App/` (Swift / SwiftUI + AppKit): Native macOS UI (English-only), project state, plugin picker, and AppKit `NSWindow` hosting for plugin editors.
- `scripts/`: Build, bundling (`StageInsert.app`), and verification scripts.

## Non-Negotiable Invariants
1. **Strict Real-Time Audio Safety:** Read `.agents/rules/rt-audio-safety.md` before modifying any file under `Engine/` or `Bridge/`. Zero allocations, zero locks, zero ObjC/Swift calls on the audio thread.
2. **Pro-Audio UI Discipline:** Read `.agents/skills/pro-audio-ui/SKILL.md` before modifying any file under `App/`. English UI only; matte graphite palette; tabular monospace digits for all dB/ms/samples/CPU readouts; zero decorative AI-slop.
3. **No VST2 SDK in Repo:** Never commit Steinberg VST2 headers. v1 targets AU + VST3 only.
4. **Always Verify:** After engine changes, run `ctest --test-dir build/engine --output-on-failure`. After app changes, build `StageInsert.app` cleanly via `./scripts/build.sh`.
