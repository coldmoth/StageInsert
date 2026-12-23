---
name: audio-host-verify
description: >-
  Build and verification runbook for StageInsert (C++ engine tests, SwiftUI app bundle build,
  and live macOS smoke testing). Use after modifying Engine/, Bridge/, or App/.
---

# StageInsert Verification Runbook

## 1. Engine Build & Offline DSP Tests
```bash
cmake -S Engine -B build/engine -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build/engine
ctest --test-dir build/engine --output-on-failure
```
Engine tests verify:
- Clickless 10 ms bypass crossfade (no step discontinuity).
- Trim & polarity (`Ø`) accuracy and NaN/Inf sanitization.
- Latency reporting (samples -> ms) and mono/stereo channel mapping.
- Loading and offline processing of a real macOS built-in AudioUnit (e.g., Apple `AUPeakLimiter` / `AUMatrixReverb`).

## 2. Full App Build (`StageInsert.app`)
```bash
./scripts/build.sh
```
Verifies that `libStageInsertEngine.dylib` compiles, links cleanly into the SwiftPM `StageInsert` target, and produces a runnable `build/StageInsert.app` bundle with valid `@rpath` and `Info.plist`.

## 3. Live Visual & Smoke Check (Optional / UI Changes)
1. Launch `open build/StageInsert.app` (or run the binary directly to capture stdout/stderr).
2. Verify zero runtime dyld errors, zero audio dropouts on idle, clean layout via `open-computer-use` screenshot if checking UI polish.
3. Confirm clean shutdown (`⌘Q`) without JUCE `LeakedObjectDetector` assertions.
