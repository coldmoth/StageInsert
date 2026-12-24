# StageInsert — Public Release v1.0 Roadmap

**Constraint:** Open-source (GPLv3), **no Apple Developer ID / Notarization** (free ad-hoc inside-out signing + Sparkle 2 EdDSA updates + Homebrew Cask / `xattr -cr` first-run docs).
**Workflow:** Execute **1 stage = 1 clean chat** in order (`R1` -> `R6`). Mark items `[x]` as each stage passes tests, build, and blind review.

---

## Stage R1 — Critical Data Safety & Show Mode Hardening (`App/`)
**Goal:** Eliminate silent data loss, Show Mode bypasses, and UI/engine state desyncs before any public release.

- [x] **Dirty tracking for native plugin edits:** Track plugin parameter edits / editor interactions (or compare plugin state hashes on editor close / periodic tick / quit) so tweaking a plugin UI marks the session dirty and `⌘Q` prompts to save instead of silently deleting autosave (`PluginWindowManager.swift:300`, `StageInsertApp.swift:63`, `AutosaveManager.swift:74`).
- [x] **Protect `.stageinsert` on partial loads & failed state reads:**
  - When a session opens with missing plugins, preserve missing-slot placeholders (or detach `sessionURL` / require explicit Save As confirmation) so `⌘S` never silently destroys unloaded plugins (`SessionStore.swift:248,468,528`).
  - If `si_engine_get_slot_state` fails during Save, surface an error and do NOT clear `isDirty` or delete recovery (`SessionStore.swift:250,339`, `EngineController.swift:189`).
- [x] **Session & Autosave edge fixes:**
  - Guard `colorIndex == Int.min` before `abs(...)` in `SessionStore.swift:380`.
  - Don't delete recovery autosave when the user intentionally deletes the last channel (`AutosaveManager.swift:120`).
- [x] **Close all Show Mode (`showMode == true`) holes:**
  - Block Listen/PFL hardware output repatching in `PFLControlsView.swift:148`.
  - Block Link group membership & scope edits in `TopBarView.swift:250` and `ChannelLinkModel.swift:41`.
  - Block Snapshot capture, update/overwrite, rename, reorder, duplicate, and delete in `SnapshotsManager.swift:304,377`.
- [x] **Stable Snapshot channel identity & recall warnings:** Persist a stable `UUID` per chain in `.stageinsert` and `GlobalSnapshot` (with backward-compatible fallback to legacy name/index matching) and show a non-blocking warning badge/toast when recall skips missing channels or mismatched slots (`SnapshotsManager.swift:137,167,174`).
- [x] **Fix partial rollback & UI desync bugs:**
  - Atomic/rollback-safe Link group membership transitions (`ChannelLinkModel.swift:54,121`) and `markDirty()` when linked move/reorder partially mutates state (`EngineLinkSync.swift:86`, `EngineController.swift:689,882`).
  - Snapshot-and-rollback `Auto 1:1` in `IOMatrixView.swift:62` / `BusSupport.swift:54` on mid-patch engine error.
  - Clear `screenCapturePermissionMissing` when permission is granted on recheck (`PluginPreviewStore.swift:24`).

**Verify:** `./scripts/build.sh` + manual checklist for quit-after-plugin-edit, missing-plugin open/save, Show Mode lock on PFL/Link/Snapshots.

---

## Stage R2 — Engine Stability & Edge-Case Hardening (`Engine/`, `Tests/`)
**Goal:** Guarantee zero audio-thread hangs, safe state save/recall under live audio, and accurate PDC / load edge cases.
*(Read `.agents/rules/rt-audio-safety.md` first.)*

- [x] **Thread-safe plugin state save/recall vs `processBlock`:** Prevent unsynchronized concurrent `getStateInformation` / `setStateInformation` calls while the audio thread executes `processBlock` on the same plugin instance (e.g. RT-safe quiesce/bypass gate or snapshot-safe slot suspension with zero locks/allocs on audio thread) (`EngineCore.cpp:1140,1154`, `ChainProcessor.cpp:235`).
- [x] **Bounded wait in `AudioWorkgroupPool`:** Prevent a stalled worker or misbehaving plugin from blocking the CoreAudio callback indefinitely; add bounded wait / fallback telemetry (`AudioWorkgroupPool.cpp:75,79`).
- [x] **High-latency PDC consistency:** Raise or properly size dry-path PDC delay capacity above 65,535 samples (or explicitly clamp & report actual compensated latency so wet/dry/bypass never drift out of phase with reported PDC) (`ChainProcessor.cpp:157,179,367`).
- [x] **Async load & device prepare edge cases:**
  - Re-verify chain stereo/mono width before publishing an asynchronously loaded plugin and reconfigure bus layout if width changed mid-load (`EngineCore.cpp:941,1027,779`).
  - Propagate `prepare` / invalid device parameter errors to caller instead of silent return (`EngineCore.cpp:365,384`).
  - Propagate `saveCache()` failure in `PluginHost::scan()` (`PluginHost.cpp:124`).
  - Document or improve AUv2/VST3 load cancellation/timeout visibility when plugin blocks Main Thread (`EngineCore.cpp:967,989,1005,1051`).
- [x] **C++ Regression Tests:** Add unit & stress tests in `Tests/EngineTests.cpp` and `Tests/StressTests.cpp` covering concurrent state get/set during audio processing, high-latency PDC, layout change during load, and workgroup fault resilience.

**Verify:** `ctest --test-dir build/engine --output-on-failure` + blind diff review (`gpt-6.1-terra / medium`).

---

## Stage R3 — Settings Window (`⌘,`), TopBar Declutter & Safe Pro UX (`App/`)
**Goal:** Transform scattered controls into a clean, calm, pro-grade macOS interface.
*(Read `.agents/skills/pro-audio-ui/SKILL.md` first.)*

- [x] **Native macOS `Settings` window (`⌘,`):** Add a SwiftUI `Settings` scene (`StageInsertApp.swift`) with 4 working tabs (strictly `App/`-only, no placeholder tabs; `Updates` tab deferred to Stage R5; custom VST3 paths / runtime AUv3 timeout deferred to a future Engine ABI pass):
  - *Audio & Engine:* startup device behavior (`System Default` vs `Remember Last Used`), Multicore DSP (`Audio Workgroups`), default mono/stereo for new chains, live engine readout.
  - *Plugins:* AU/VST3 format toggles, Scanner Watchdog timeout profile, Blacklist inspection (`plugin_blacklist.txt`), `Clear Blacklist` & `Reveal File`.
  - *Interface:* default layout, Plugin Previews & opt-in GPU Capture (with Screen Recording status), Single Plugin Window Mode (respecting Pinned windows), confirm-on-delete toggle.
  - *Safety & Backup:* autosave interval (`Off`, `15s`–`5m`, clearing stale recovery when switched Off), Show Mode quit & unlock confirmation toggles.
- [x] **Declutter `TopBarView` + add slim bottom Status Bar (26pt):**
  - Move `Previews` button / GPU capture warning out of TopBar into `Settings -> Interface` and `View` menu (with subtle permission indicator in Status Bar when enabled and missing).
  - Move `Strips/List` switcher and strip-width / row-height slider into a slim bottom Status Bar (alongside channel/bus/plugin count, autosave status & `Cues` sidebar toggle); fix label to `HEIGHT` in List mode and add accessibility/keyboard support to `ProFlatSlider`.
  - Remove fixed `176pt` reserved width on `pluginTools` when idle; adjust compact/narrow breakpoints (`1040`/`940`); bump default window size to `1240×740`.
- [x] **Safe Snapshots UI (`SnapshotsManager.swift`, `SnapshotSidebarView.swift`):**
  - Separate **Live Recall mode** (clean clickable cue rows, Prev/Next, visible Notes) from **Edit mode** (`Edit` toggle / context menu for Rename, Update, Reorder, Duplicate, Delete + `NSAlert` confirmation dialogs on Update & Delete + editable Notes field + `onDisappear`/Show Mode draft safety).
  - Add optional right-docked **Cue Sidebar** (`264 pt`, `⌥⌘K`, persisted in `UserDefaults`) so FOH engineers can keep Snapshots visible during a show.
- [x] **Plugin window ergonomics (`PluginWindowManager.swift`):**
  - Remember last window origin per `instanceID` (clamped to screen `visibleFrame`); cascade newly opened panels instead of stacking on `panel.center()`.
  - Add `Close All Plugin Windows (⌥⌘W)` and opt-in **Single Plugin Window Mode** (closing unpinned windows while keeping pinned windows open).
- [x] **Sticky `IOMatrixView` labels:** Keep left channel-name column pinned during horizontal scrolling and top headers pinned during vertical scrolling + subtle row/column hover crosshair highlight (`IOMatrixView.swift`).

**Verify:** `./scripts/build.sh` + live visual check at `960×620`, `1280×800`, and `1512×982`.

---

## Stage R4 — Undo/Redo & Workflow Essentials (`App/`)
**Goal:** Make daily show building fast, fearless, and repeatable.

- [x] **Structural & Mixer Undo/Redo (`⌘Z` / `⇧⌘Z`):** Wired `RackUndoManager` into `EngineController` (`persistentID`-based hybrid delta undo, max 40 steps) covering chain/bus add, delete (with feeder bus & Link restore), rename, color, reorder, duplicate; slot load/unload/move/swap/copy/bypass/power-off; routing edits & `Auto 1:1`; Link group & scope changes; Channel Preset apply; plus per-field mixer Undo/Redo (Trim/Mix drag coalescing, Phase/Bypass/Mute, live-safe in Show Mode), responder-chain forwarding for `TextField` undo, live state recapture before undo, confirmation on unreadable state, and atomic rollback on restore failures.
- [x] **Channel Strip Presets (`.stagechain`):** Save/load a channel's insert chain + Trim/Mix/Phase via `ChainActionsMenu` into `~/Library/Application Support/StageInsert/Presets/` (with strict state-read check, overwrite/replace confirmations, missing-plugin placeholder support, Undo round-trip, and Reveal in Finder).
- [x] **Session Templates:** `File -> Save as Template…` and `File -> New from Template` (4 built-in 8ch/16ch/32ch Mono USB 1:1 & 8ch Stereo FX/Bus templates + user templates in `Templates/`, audio device stripped, opens Untitled with dirty check & out-of-range I/O fallback).
- [x] **Quick Channel Search (`⌘F`):** Matte-graphite jump/highlight bar (`ChannelSearchBar.swift`) matching channel/bus numbers, names, and loaded plugins across `Strips` & `List` (`Enter`/`↓`/`↑`/`⌘G`/`⇧⌘G`, `Esc`, Show Mode safe) without hiding rack channels.
- [x] **Shortcuts & Gestures Reference (`⌘/`):** Compact two-column sheet (`ShortcutsReferenceView.swift`) listing all live keyboard shortcuts and mouse modifiers.

**Verify:** `./scripts/build.sh` + end-to-end test of Undo/Redo, Preset round-trip, Template creation, and Search jump.

---

## Stage R5 — Release Packaging, App Identity & Sparkle 2 Auto-Updates (No Developer ID)
**Goal:** Ship a proper macOS app bundle with icon, real versions, `.stageinsert` Finder integration, GPLv3 compliance, and 1-click EdDSA-verified in-app updates.

- [ ] **Legal & App Identity:**
  - Add full GPLv3 `LICENSE` file in repo root.
  - Add `About StageInsert` window showing version/build, license (GPLv3), source repo link, and third-party notices (JUCE 9, Sparkle 2).
  - Create and bundle a clean pro-audio `.icns` app icon (`CFBundleIconFile`).
- [ ] **Fix `Info.plist`, Build & DMG Pipeline (`scripts/build.sh`, `scripts/package-dmg.sh`, `App/Package.swift`):**
  - Inject `CFBundleShortVersionString` (from `--version` / git tag) and monotonic `CFBundleVersion` into `Info.plist`.
  - Register `.stageinsert` file type (`CFBundleDocumentTypes` + `UTExportedTypeDeclarations`) so double-clicking in Finder launches & opens the session.
  - Remove hardcoded build-machine `-rpath` from Release SwiftPM linkage; build C++ engine with `-DCMAKE_BUILD_TYPE=Release` when `./scripts/build.sh --release` is used.
  - Fix `package-dmg.sh` to always build fresh unless `--skip-build` is explicitly passed; verify `lipo` architecture on all 3 binaries (`StageInsert`, `libStageInsertEngine.dylib`, `StageInsertScanner`).
  - Implement **inside-out ad-hoc signing** (`codesign --force -s -` on helpers/frameworks first, then main app — **no `--deep`**, **no Hardened Runtime** on ad-hoc builds so embedded frameworks and third-party AU/VST3 load cleanly).
- [ ] **Sparkle 2 In-App Auto-Updater (EdDSA, no Developer ID):**
  - Add `Sparkle` (v2.x) to `App/Package.swift`, embed `Sparkle.framework` in `StageInsert.app/Contents/Frameworks/`, sign Sparkle internals inside-out.
  - Generate Ed25519 key pair once (`generate_keys`), embed `SUPublicEDKey` & `SUFeedURL` in `Info.plist`, store private key in GitHub Actions Secrets (`SPARKLE_EDDSA_PRIVATE_KEY`).
  - Wire `Check for Updates…` menu item + `Settings -> Updates` tab, with a **live-safety delegate guard** that defers/blocks automatic update prompts & relaunches whenever `showMode == true` or audio is actively running.
  - Update `.github/workflows/ci-release.yml` to build `.zip` (for Sparkle) + `.dmg` (for first install), sign `.zip` with EdDSA, generate & publish `appcast.xml` (GitHub Pages or Release asset), and attach clear Gatekeeper first-run instructions (`xattr -cr /Applications/StageInsert.app`) to every GitHub Release body.
- [ ] **Homebrew Cask template:** Add `Casks/stageinsert.rb` (or tap template + README snippet) using `--no-quarantine` / clean install instructions for frictionless terminal installation.

**Verify:** Clean local `--release` build -> inspect `otool -L` / `lipo -info` / `codesign --verify --deep --strict` -> test Finder `.stageinsert` double-click -> test real Sparkle update from test `v0.9.0` to `v0.9.1`.

---

## Stage R6 — Master Output/PFL Metering, First-Run Onboarding & Diagnostics
**Goal:** Final v1.0 polish so new users succeed in 60 seconds and issues are easy to debug.

- [ ] **Consolidated Hardware Output & PFL Master Meter:** Compact toggleable right-side drawer or meter bridge showing summed peak/clip levels for each active hardware output pair + PFL bus level, directly linked to `SAFE` clamp diagnostics.
- [ ] **First-Run Setup Assistant:** Minimal 3-step modal shown once on clean install: (1) macOS Audio Input permission check, (2) Audio Interface selection, (3) Initial AU/VST3 plugin scan.
- [ ] **Export Diagnostics… (`Help` menu):** One-click zip export containing `Load Log`, CoreAudio device list & active config, plugin count & blacklist, app version, and macOS/hardware version (no user audio or private paths leaked).
- [ ] **v1.0 Release Dry-Run:** Full pass through `ctest`, `./scripts/build.sh --release`, clean-user macOS test, Show Mode soak test, and public README update (screenshots, features, install via Homebrew / DMG + `xattr -cr`).
