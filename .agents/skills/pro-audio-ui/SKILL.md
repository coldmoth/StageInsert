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
- **Aesthetic:** Matte dark studio hardware / Apple Logic Pro / FabFilter clarity. Flat, tactile, razor-sharp 1px borders, high legibility in low-light venues.
- **Zero AI-Slop Policy (Strictly Forbidden):**
  - No neon purple/cyan/magenta gradients, glowing orbs, or rainbow accents.
  - No oversized rounded dashboard cards with excessive padding or decorative shadows.
  - No fake marketing hero headers, motivational empty-state illustrations, or emoji in production UI.
  - No jittering numbers — every numeric readout MUST use `.monospacedDigit()`.

## Color Tokens
- **Canvas Background:** `#0E1013`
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

## Typography & Layout
- **UI Labels:** System `SF Pro` (`11pt`–`13pt`, Medium/Semibold for channel names, `10pt` uppercase tracked labels for `IN` / `OUT` / `TRIM`).
- **Numeric Readouts (dB, ms, samples, Hz, CPU%):** `SF Mono` or `.monospacedDigit()` (`10pt`–`11pt`).
- **Density:** Vertical strip width `176pt`–`200pt` (fits 6–8 insert strips cleanly on a 14" MacBook Pro). Horizontal row height `48pt`–`56pt` in compact list mode.
- **Metering:** Dedicated vertical stereo/mono bar meters drawn via SwiftUI `Canvas` (60fps max timer driven from atomic engine poll, smooth falloff, peak-hold line, clickable clip-reset).
- **Plugin Windows:** Native dark `NSWindow` / `NSPanel` hosting the plugin's `NSView`, with a minimal `28pt` top bar showing Chain Name, Plugin Name, Bypass toggle, Latency (`ms`), and Float-on-Top pin.
