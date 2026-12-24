# StageInsert — Project State

**Phase:** Public Release v1.0 — Stage R4 COMPLETE (Next: **Stage R5**)
**License:** GPLv3 | **Target:** macOS 14+ (Apple Silicon arm64), English UI
**Stack:** SwiftUI + AppKit (`App/`) -> C ABI (`Bridge/`) -> C++20 + JUCE 9.0.7 (`Engine/`)

## Verify Commands
- Engine tests: `ctest --test-dir build/engine --output-on-failure`
- App build: `./scripts/build.sh`

## Current Architecture Snapshot
- **Core v1 + Polish (Phases 0–4, Polish 1–2):** AU/VST3 live rack, out-of-process crash-resilient scanner, PDC dry-path + clickless bypass, Zero-Latency Slot Power Off, 4-group Link/ganging, summing buses & I/O Matrix (`⌘M`), PFL (`⌥⌘P`), Snapshots + Cue Sidebar (`⌥⌘K`), Show Mode (`⇧⌘L`), crash recovery autosave, `AudioWorkgroupPool` multicore DSP, `CoreAudioMonitor` hot-unplug reconnect, RT stress tests.
- **Release Hardening Done:**
  - `R1` Data safety, `PluginDirtyTracker`, `missingSlots`, Show Mode locks (`18381b1`).
  - `R2` Dekker quiesce gate, bounded `AudioWorkgroupPool`, 262k PDC, RT stress (`eb877cd`).
  - `R3` `Settings` (`⌘,`), TopBar/StatusBar declutter, Safe Snapshots UI, window memory (`4f1a887`).
  - `R4` `RackUndoManager` (`⌘Z`/`⇧⌘Z`), `.stagechain` presets, session templates, `⌘F` search, `⌘/` shortcuts.
- Full completed history: `docs/CHANGELOG.md` (read only when needed).
- *Explicitly skipped by user:* MIDI Snapshot/Bypass control.

## Open Risks / Decisions
- None blocking — R1–R4 all passed `./scripts/build.sh`, `ctest`, and blind diff review.
- *Updates* tab in `SettingsView` is intentionally deferred to Stage R5 (Sparkle 2 EdDSA).

## Next Step (New Clean Thread)
- Execute **Stage R5** from `.agents/RELEASE_PLAN.md`: Packaging, App Icon, Versioning & Sparkle 2 EdDSA Updates.
- Then **Stage R6**: Master Meters, Onboarding & Diagnostics. (Rule: 1 stage per clean thread.)
