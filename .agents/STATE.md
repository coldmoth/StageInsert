# StageInsert — Project State

**Phase:** Phase 1 (Vertical Slice) COMPLETE -> Next: Phase 2 (Multi-chain/Bus Rack & Resilient Per-Plugin Scanner)
**License:** GPLv3
**Target:** macOS 14+ (Apple Silicon arm64 primary), English UI
**Stack:** SwiftUI + AppKit (`App/`) -> C ABI (`Bridge/`) -> C++20 + JUCE 9.0.7 (`Engine/`)

## Decisions Locked
- Focus: Digital console USB inserts (e.g. DeFeedback, dynamics, EQ), monitor correction, bus summing to master.
- Formats v1: Native AU + VST3 (CLAP / isolated VST2 bridge deferred).
- Layout: Vertical channel strips default + compact horizontal list toggle.
- v1 Feature Set: Chains (Mono/Stereo) + Buses, I/O Matrix, Plugin Slots (drag-n-drop, native editor window, latency badge), Trim/Phase/10ms Clickless Bypass/Wet-Dry, In/Out Meters, PFL/Listen Bus, Global Snapshots, Resilient Out-of-process Plugin Scanner, JSON Project Save/Load.

## Milestones
- [x] Phase 0: `cmake` + `ninja`, git init, JUCE 9.0.7, `AGENTS.md`, RT-safety rules, UI & verify skills.
- [x] Phase 1: C ABI (`Bridge/`), C++20 JUCE engine (`libStageInsertEngine.dylib`), CTests green, blind RT review + fixes (post-sum output sanitization, live latency readout, MIDI-out FX allowed), native SwiftUI/AppKit `StageInsert.app` signed & launching.
- [~] Phase 2 (in progress):
  - [x] Per-plugin crash-resilient scanner (`StageInsertScanner` helper in `Contents/Helpers/`, atomic `TRY`/`OK`/`ERR` markers, watchdog, persistent `plugin_blacklist.txt`, Full Rescan).
  - [x] Dynamic CoreAudio device capabilities (real sample rates & buffer sizes incl. 16 samples).
  - [x] Console-balance UI upgrade (252pt full-height strips, tall meters + dB ticks, ghost `+ Add Chain` card, floating toggle plugin windows + auto-open on add, hover `×` unload, double-click inline numeric entry for Trim/Mix).
  - [ ] Remaining Phase 2: dry-path PDC delay line for wet/dry & bypass, non-RT control mutex, drag-n-drop slot reorder, Buses & I/O Matrix, JSON session save/load.
- [ ] Phase 3: PFL/Listen bus, Global Snapshots, CoreAudio Audio Workgroups multicore scheduling.
- [ ] Phase 4: Crash recovery, Show Mode, GitHub Actions DMG/release.

## Open Review Items (Tracked for Phase 2)
- Add pre-allocated dry-path PDC delay line in `ChainProcessor` so non-zero-latency plugins have phase-aligned wet/dry & bypass crossfade.
- Add non-RT control mutex in `EngineCore` to serialize concurrent control API calls.
