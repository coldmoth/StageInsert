---
name: pro-audio-ui
description: >-
  Visual design system and anti-AI-slop UI contract for StageInsert on macOS (SwiftUI + AppKit).
  Use whenever creating or editing views, controls, meters, toolbars, or windows under App/.
---

# StageInsert Pro-Audio UI Design System

StageInsert is a live sound engineering tool. Every pixel must earn its place on a dark stage or FOH console laptop.

## Visual Direction
- **Language:** 100% English UI labels, concise pro-audio terminology (`IN`, `OUT`, `TRIM`, `Ø`, `BYP`, `PFL`, `BUS`, `PDC`, `SNAP`).
- **Aesthetic:** Matte dark studio hardware / Apple Logic Pro / FabFilter clarity. Flat, tactile controls, slots, and cards with subtle 3–5 pt corner radii. Use tonal contrast between recessed bays, strip surfaces, and elevated controls. Reserve hairlines for major dividers and interactive states.
- **Zero AI-Slop Policy (Strictly Forbidden):**
  - No neon purple/cyan/magenta gradients, glowing orbs, or rainbow accents.
  - No oversized rounded dashboard cards with excessive padding or decorative shadows.
  - No fake marketing hero headers, motivational empty-state illustrations, or emoji in production UI.
  - No jittering numbers — every numeric readout MUST use `.monospacedDigit()`.

## Color Tokens
- **Canvas Background:** `#0E1013`
- **Recessed Bay / Empty Slot:** `#111418`
- **Rack / Strip Surface:** `#16191E`
- **Elevated Slot / Control:** `#1F232A`
- **Hover / Active Surface:** `#282D36`
- **Hairline Border (1px):** `#2A2F38` (focused/selected: `#4A9EFF`)
- **Primary Text:** `#E6E9EF`
- **Secondary / Label Text:** `#8B93A1`
- **Muted / Disabled Text:** `#555D6B`
- **Signal Colors (Functional Only):**
  - Safe Signal Green: `#2FD170` (-60 dB to -12 dB)
  - Nominal / Warm Amber: `#F0B429` (-12 dB to -3 dB, also Bypass active indicator & Latency warning >= 5 ms)
  - Clip / Error / Dropout Red: `#F2495C` (> -1 dB, Clip hold, Audio dropout)
  - Selection / PFL Accent Blue: `#4A9EFF`

## Typography and density
- Use SF Pro medium labels at 11–13 pt, uppercase control labels at 10 pt, and semibold 15 pt List names. Keep inline rename height fixed, truncate long names and expose full names in tooltips.
- Use monospaced digits for every numeric value. List peak and level values use 12 pt. Use 24×24 pt minimum for channel switches and 28 pt hit height for level sliders.
- Keep the 48 pt toolbar calm and usable at 960 pt (compact below 1040 pt, narrow below 940 pt); keep `Strips`/`List`, `WIDTH`/`HEIGHT`, rack telemetry, autosave status, and `Cues` toggle in the 26 pt bottom status bar, and `Previews`/GPU settings in `Settings -> Interface` and `View` menu. Keep global bypass pinned right.
- Strips range from 168 to 384 pt, default 252. Compact ends at 207, Standard at 287, Wide at 351, XL at 384. Preserve the leading channel when zooming. Change density immediately.
- List rows are 84 pt or 116 pt with previews. Keep Channel (176), Input (184), Inserts (464 minimum), Output (184), Controls (150) aligned. Below 1206 pt scroll only the inserts horizontally. Center both 18 pt meters at y=24 and both level controls at y=59. Keep eight equal slots with 3 pt gaps and a 44 pt add row.

## Channel identity and signal
- Use a 4 pt strip top or row leading bar and a 12 pt dot opening a 5×2 picker. Cycle Steel, Sage, Sand, Lavender, Terracotta, Teal, Olive, Rose, Slate and Clay from Desk.channelColors only after successful creation. Deleting a channel preserves other assignments. Reserve signal colors for status.
- Draw meters in Canvas with a 700 ms falling hold line. Show independent latched IN and OUT maxima in dBFS, −∞ for silence, amber from −3 to below 0, red CLIP at or above 0 and signed positive overloads. Click a value to clear its side. Reset Peaks never clears XRUN.
- Shift-drag TRIM or MIX for 1:10 sensitivity, Option-click for unity or fully wet, double-click the number for inline entry. Only unmodified double-clicks on empty canvas create channels.
- Slot drags carry the source address. Move to an empty destination or swap occupied slots. Distinguish reorder and copy operations explicitly. Confirm destructive overwrites. Preserve instance identity across moves and use new identities for copies.

## Previews and editor ownership
- Previews default on. Reserve 32 pt in List slots. Enhanced GPU capture requires explicit Screen Recording opt-in and defaults off. Associate thumbnails with instance IDs, capture before editor teardown, and keep capture off the audio thread.
- Native dark panels have a separate 28 pt bar for names, bypass, live latency and pin. The plugin owns editor geometry. Apply constraints to editor content alone. Fixed editors allow internal zoom only. Anchor changes at top left and snap to actual size. Track sessions by instance ID, guard reentrant resize events and ignore closed sessions.
- When snapshotting a SwiftUI card/subview via AppKit on macOS 14+, never pass a sub-rect to `NSView.cacheDisplay` on `NSHostingView` (capture full `contentView.bounds` and crop via `CGImage.cropping`), and always intersect `view.visibleRect` with `view.bounds` (since `NSView.clipsToBounds` defaults to `false`, raw `visibleRect` expands to the enclosing `ScrollView` viewport).
