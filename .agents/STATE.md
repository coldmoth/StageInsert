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
  - [x] FOH UI Overhaul & Slot Workflow: adaptive Strips width (`168–384 pt`, presets/hotkeys), FOH List (`84/116 pt`, aligned `IN`/`OUT` & `TRIM`/`MIX`, `+ Chain`), double-click empty space to add chain, 10-color studio channel palette, RT-safe generation-based `PeakHold` (IN & OUT), Fine Adjust (`Shift+Drag`, `Option+Click`), live slot latency, static plugin slot previews (native + opt-in ScreenCaptureKit fallback, LRU cache, validator), AppKit DnD (`Move`/`Swap`/`Insert`/`Option+Drag` Copy with confirm), `Copy Inserts To` / `Duplicate Channel` (muted), bidirectional `NSPanel` <-> JUCE `AudioProcessorEditor` resize (`EditorSession`), non-RT `controlMutex` in `EngineCore`.
  - [x] UX Polish & Scanner v2: silent POSIX/altstack crash guards in `StageInsertScanner` (no macOS CrashReporter popup), clickable TopBar scan badge -> Plugins & Scanner window with `Stop Scan`, live plugin list updates during scan, `Scan New (Resume)` vs `Full Rescan`, typo-tolerant fuzzy search (`PluginFuzzyMatcher`), fixed empty-area double-click + `TRIM`/`MIX` double-click visual sync + slot click editor toggle, custom flat `WIDTH` slider (horizontal in Strips, vertical row height in List, zero TopBar shifts), Studio One-style draggable `INSERTS` header + `▾` menu + always-visible `×` channel delete, hover states on all controls, `MONO`/`ST` fixed width + red-accented `MUTE`, vivid 10-color studio palette, unified `+ Add Chain`, multi-tier plugin preview capture (`cacheDisplay` -> `CALayer.render` -> `ScreenCaptureKit`), `Option-click` peak reset all + `Cmd+Shift+R`.
  - [x] Dry-path PDC delay line (RT-safe pre-allocated ring buffers in `Slot` & `ChainState`, phase-aligned wet/dry & clickless slot/chain bypass, verified with impulse & bypass tests).
  - [x] JSON Session Save/Load (`.stageinsert` versioned JSON, plugin binary state C ABI `si_engine_get/set_slot_state`, File menu `⌘N`/`⌘O`/`⌘S`/`⇧⌘S` + Open Recent, dirty tracking + window edited dot + quit guard, graceful missing-plugin & offline-device fallback).
  - [x] Non-blocking Async AudioUnit Loading (`si_engine_load_plugin_async`, dedicated worker thread bypassing JUCE main-thread bounce for AUv2/AUv3 so slow Waves/iLok loads never freeze the UI; immediate picker dismiss + slot spinner).
  - [x] GPU Preview Capture & Permission UX (full-window ScreenCaptureKit capture + CoreGraphics crop, explicit permission request & amber warning, slower GPU editor retries, optional stable local cert `StageInsert Local Dev` in `scripts/build.sh`).
  - [x] Header Drag-to-Reorder & Sequential Channel Numbering (`1, 2, 3…` position numbering, double-click rename, drag header to reorder in Strips & List, removed redundant `Channel Color` menu).
  - [x] Multi-Select & Channel Link / Plugin Ganging (`Shift+Click` range / `⌘+Click` toggle, single shared Link group via TopBar `Link` / `⌘L`, relative `TRIM`/`MIX` + absolute `Ø`/`BYP`/`MUTE` + safe slot add/remove/bypass sync + RT-safe lock-free parameter ganging with overflow resync & echo suppression, saved in `.stageinsert`).
  - [x] Stage 1 UX & Windowing Polish: reactive `isSelected`/`isLinked` strip/row rendering, smooth selection tint + single-click deselect toggle, horizontal-only Strips scroll with local insert slot scroll (no vertical bounce or 10-channel overflow), body-background drag-to-reorder, `acceptsFirstMouse` 1-click slot editor toggle, child-window non-floating plugin panels with modal sheet hide/restore (never over Plugin Scanner or other apps), `Return` delete confirmation, and text-safe channel shortcuts (`M`/`B`/`D`/`Backspace`).
  - [x] Stage 2 Multi-Group Link, Batch Routing, 16 Dynamic Slots, Shared Previews & Console Bottom Redesign: `SI_MAX_SLOTS_PER_CHAIN = 16`, `SI_MAX_LINK_GROUPS = 4` (`si_engine_set_link_group` with disjoint group isolation & multi-source lock-free overflow resync), L1–L4 color-coded Link groups + per-group scope settings popover (`Trim`/`Mix`/`Ø`/`Bypass`/`Mute`/`Inserts`/`Plugin Params`) + clickable footer Link button + `.stageinsert` persistence, `Assign Ascending` / `Assign Same` batch IN/OUT routing with rollback, Logic-style 8→16 dynamic insert slots, linked preview propagation + identifier fallback cache, and custom AppKit flat faders (`DeskLevelFader`) + framed bottom console bay.
  - [ ] Remaining Phase 2: Stage 3 slow-plugin load diagnostics (CLA-76 / Cellap), Buses & I/O Matrix.
- [ ] Phase 3: PFL/Listen bus, Global Snapshots, CoreAudio Audio Workgroups multicore scheduling.
- [ ] Phase 4: Crash recovery, Show Mode, GitHub Actions DMG/release.

## Open Review Items (Tracked for Phase 2)
- None (both Batch 1 and Channel Link passed independent Codex `gpt-6.1-terra` blind diff reviews with all findings fixed).
