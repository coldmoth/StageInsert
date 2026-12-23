---
description: Strict real-time audio thread safety invariants for StageInsert Engine (C++20 / CoreAudio / JUCE).
---

# Real-Time Audio Thread Safety Rules

Every function reachable from `audioDeviceIOCallbackWithContext` / `processBlock` executes on a macOS real-time CoreAudio thread with strict deadlines (down to 32 samples @ 48 kHz = 0.67 ms).

## Forbidden on the Audio Thread
1. **Zero heap allocations/deallocations:** No `new`, `delete`, `malloc`, `free`, `std::vector::push_back`, `std::string`, `std::function` captures that allocate, or `juce::String` construction.
2. **Zero blocking synchronization:** No `std::mutex::lock`, `juce::CriticalSection`, `dispatch_sync`, semaphores, or condition variables.
3. **Zero OS / I/O / Objective-C / Swift calls:** No logging (`printf`, `std::cout`, `DBG`, `os_log`), no file I/O, no `NSObject` message sends, no Swift callbacks.
4. **Zero unbounded loops or plugin lifecycle mutations:** Never instantiate, destroy, or call `prepareToPlay` on a plugin inside the audio callback.

## Required Patterns
- **Parameter updates (UI -> Audio):** `std::atomic<float>` / `std::atomic<bool>` with `memory_order_relaxed`, smoothed per-sample or per-block using `juce::SmoothedValue` (never raw step jumps that click).
- **Clickless True Bypass:** Crossfade dry/wet over 10 ms (`~480` samples @ 48 kHz) before suspending plugin `processBlock` when bypassed.
- **Graph / Chain topology swaps (UI -> Audio):** Prepare the new immutable snapshot/graph on the non-RT thread, swap pointer atomically (RCU / double-buffer / epoch reclamation), and free old nodes strictly on a background/message thread after audio thread release.
- **Metering & Telemetry (Audio -> UI):** Write peak/RMS levels, clip flags, and xrun/dropout counters into pre-allocated `std::atomic<float>` / `std::atomic<uint64_t>` slots polled by the UI at 30–60 Hz.
- **Denormal & NaN Protection:** Use `juce::ScopedNoDenormals` at the top of the audio callback; sanitize and clamp final hardware output buffers AFTER summing all chains (`!std::isfinite(s) ? 0.0f : std::clamp(s, -4.0f, 4.0f)`) so neither a single buggy plugin nor summed chains can blast speakers on stage.
