# StageInsert — Completed Phases & Release History

Archived detailed milestones moved out of `.agents/STATE.md` to keep session bootstrap lean.

## Phase 0–4 (v1 Foundation)
- **Phase 0:** `cmake` + `ninja`, git init, JUCE 9.0.7, `AGENTS.md`, RT-safety rules, UI & verify skills.
- **Phase 1:** C ABI (`Bridge/`), C++20 JUCE engine (`libStageInsertEngine.dylib`), CTests green, blind RT review + fixes (post-sum output sanitization, live latency readout, MIDI-out FX allowed), native SwiftUI/AppKit `StageInsert.app` signed & launching.
- **Phase 2:**
  - Crash-resilient out-of-process `StageInsertScanner` (`TRY`/`OK`/`ERR` markers, POSIX/altstack silent crash guards, watchdog, `plugin_blacklist.txt`, `Scan New (Resume)` vs `Full Rescan`, typo-tolerant `PluginFuzzyMatcher`, live list updates, `Stop Scan`).
  - Dynamic CoreAudio capabilities (real sample rates & buffer sizes incl. 16 samples).
  - Console-balance FOH UI: adaptive Strips (`168–384 pt`) & FOH List (`84/116 pt`), 10-color studio palette, RT-safe `PeakHold`, Fine Adjust (`Shift+Drag`, `Option+Click`), flat `WIDTH`/`HEIGHT` slider, draggable `INSERTS` header, `Copy Inserts To` / `Duplicate Channel`, AppKit DnD (`Move`/`Swap`/`Insert`/`Option+Drag` Copy), static plugin slot previews (`cacheDisplay` -> `CALayer.render` -> `ScreenCaptureKit`), `EditorSession` bidirectional resize.
  - Dry-path PDC delay line (RT-safe ring buffers in `Slot` & `ChainState`, phase-aligned wet/dry & 10ms clickless bypass).
  - JSON Session Save/Load (`.stageinsert` v1, binary plugin state C ABI, File menu `⌘N`/`⌘O`/`⌘S`/`⇧⌘S` + Open Recent, dirty tracking + quit guard, graceful missing-plugin & offline-device fallback).
  - Multi-Select & 4-Group Channel Link / Plugin Ganging (`SI_MAX_SLOTS_PER_CHAIN = 16`, `SI_MAX_LINK_GROUPS = 4`, lock-free parameter ganging, per-group scope settings, `Assign Ascending` / `Assign Same` batch routing, 8→16 dynamic slots, `DeskLevelFader`).
  - Slow-plugin load diagnostics (phase timing, 64-entry ring buffer, timeout/cancel, `Load Log` tab).
  - RT-safe Summing Buses & I/O Matrix (`⌘M`, 2-stage cycle-free `AudioGraph::process`, `Auto 1:1`, safety-mute on bus delete).
- **Phase 3:** RT-safe PFL/Listen Bus (`⌥⌘P`, 10ms clickless fades), Global Snapshots (`SNAP` popover, `⇧⌘K`/`⌥⌘[`/`⌥⌘]`), CoreAudio Audio Workgroups (`os_workgroup_t`).
- **Phase 4:** Show Mode (`⇧⌘L`), `AutosaveManager` crash recovery + 30s background atomic autosave, DMG packaging (`scripts/package-dmg.sh`) & GitHub Actions CI (`.github/workflows/ci-release.yml`).

## Post-v1 Polish & Live Hardening
- **Polish Stage 1 (UX & Pro-Audio UI):** Zero-Latency Slot Power Off (`si_engine_set_slot_deactivated`), `⏻` Chain Bypass, 3-button `Ø`/`MUTE`/`PFL` row, `.fullSizeContentView` editor bar, `SI_CHANNEL_UNASSIGNED = -1`, Link UX upgrade (temporary 1-member groups, atomic sync/rollback).
- **Polish Stage 2 (Concert Stability):** `AppActivityGuard` (App Nap/sleep prevention), per-slot NaN/Inf & `±16.0f` isolation + `±1.0f` post-sum clamp (`SAFE` indicator), `CoreAudioMonitor` hot-unplug auto-reconnect, honest Round-Trip Latency + 2s Peak-Hold DSP load, `AudioWorkgroupPool` multicore DSP, `Tests/StressTests.cpp` RT stress & soak suite.
- **Post-Stage 2 UX Backlog:** 1:1 live AppKit channel drag ghost, unified duplex `Audio Device` picker (+ opt-in Split I/O), DAW-standard AUv2/VST3 main-thread instantiation + async AUv3 + 180s WaveShell scanner watchdog.

## Public Release v1.0 Stages (Completed)
- **Stage R1 (`18381b1`) — Critical Data Safety & Show Mode Hardening:** `PluginDirtyTracker` (SHA-256 baseline), strict `readSlotStateResult`, `Chain.missingSlots` placeholders, Show Mode locks on PFL Output/Link/Snapshot edits, `Chain.persistentID` UUID snapshot matching, atomic rollbacks.
- **Stage R2 (`eb877cd`) — Engine Stability & Edge-Case Hardening:** Lock-free Dekker quiesce gate (`Slot::setStateSafe`) + atomic `cachedLatency`, memory-safe bounded wait in `AudioWorkgroupPool` (`workgroup_stall_count`), `kMaxPdcDelaySamples = 262143`, mid-load width reconfig, error propagation, C++ regression/stress tests.
- **Stage R3 (`4f1a887`) — Settings Window, TopBar Declutter & Safe Pro UX:** Native `Settings` (`⌘,`), 48pt `TopBarView` + 26pt `StatusBarView`, Safe Snapshots UI + 264pt right-docked Cue Sidebar (`⌥⌘K`), `PluginWindowManager` origin memory & `Close All (⌥⌘W)`, sticky 2D `IOMatrixView` headers/crosshair.
- **Stage R4 — Undo/Redo & Workflow Essentials:** `RackUndoManager.swift` (40-step `persistentID` delta Undo/Redo, Trim/Mix coalescing, Show Mode lock), `ChannelPresetStore.swift` (`.stagechain`), `SessionTemplateStore.swift` (4 built-in + user templates), `ChannelSearchBar.swift` (`⌘F`/`⌘G`), `ShortcutsReferenceView.swift` (`⌘/`).
