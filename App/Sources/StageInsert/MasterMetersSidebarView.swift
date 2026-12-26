import SwiftUI

struct MasterMetersSidebarView: View {
    @ObservedObject var engine: EngineController
    let onClose: () -> Void
    @State private var showAll = false

    private var meters: MasterMeterState { engine.masterMeters }
    private var pairs: [Int] { Array(stride(from: 0, to: meters.outputCount, by: 2)) }

    private func pairChannels(_ first: Int) -> Range<Int> {
        first..<min(first + 2, max(2, meters.outputCount))
    }

    private func pairName(_ first: Int) -> String {
        pairChannels(first).count == 1 ? "Out \(first + 1)" : "Out \(first + 1)–\(first + 2)"
    }

    private func hasFlag(_ flags: [Bool], at first: Int) -> Bool {
        flags.dropFirst(first).prefix(2).contains(true)
    }

    private var visiblePairs: [Int] {
        if showAll { return pairs }
        var routedChannels = Set<Int>()
        for chain in engine.chains where chain.outputBusID == 0 && chain.output >= 0 {
            let first = Int(chain.output)
            routedChannels.insert(first)
            if chain.stereo { routedChannels.insert(first + 1) }
        }
        if engine.pflOutputChannel >= 0 {
            let first = Int(engine.pflOutputChannel)
            routedChannels.insert(first)
            routedChannels.insert(first + 1)
        }
        let active = pairs.filter { first in
            pairChannels(first).contains { routedChannels.contains($0) || meters.outputPeaks[$0] > 0.001 }
                || hasFlag(meters.outputClips, at: first) || hasFlag(meters.outputClamped, at: first)
        }
        return active.isEmpty ? [0] : active
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("MASTER METERS").font(Desk.label).foregroundStyle(Desk.secondary)
                Spacer()
                Button("Reset", action: engine.resetMasterPeaks)
                    .buttonStyle(DeskButton())
                    .help("Reset master peak and clip holds")
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Master Meters")
            }
            if engine.safetyClampCount > 0 || meters.anyOutputClamped {
                clampWarning
            }
            listenBus
            DeskDivider()
            HStack(spacing: 6) {
                Text("Hardware Outputs").fontWeight(.semibold)
                Spacer()
                Picker("Output Scope", selection: $showAll) {
                    Text("Active").tag(false)
                    Text("All").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 100)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(visiblePairs, id: \.self) { first in
                        outputRow(first)
                    }
                    if visiblePairs.isEmpty {
                        Text("No hardware outputs").foregroundStyle(Desk.secondary)
                    }
                }
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Desk.surface)
    }

    private var clampWarning: some View {
        let affected = pairs.filter { hasFlag(meters.outputClamped, at: $0) }.map(pairName)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("SAFE \(engine.safetyClampCount)").fontWeight(.semibold)
                Spacer()
                Button("Reset Clamps", action: engine.resetSafetyClamps)
                    .buttonStyle(DeskButton(signal: Desk.amber))
            }
            Text(affected.joined(separator: ", "))
                .lineLimit(1, reservesSpace: true)
                .help(affected.joined(separator: ", "))
        }
        .foregroundStyle(Desk.amber)
        .padding(6)
        .background(Desk.bay, in: RoundedRectangle(cornerRadius: 4))
    }

    private var listenBus: some View {
        let output = Int(engine.pflOutputChannel)
        let route = switch output {
        case ..<0: "Unassigned"
        case 0 where engine.audio.output_channels == 1: "Out 1"
        default: "Out \(output + 1)–\(output + 2)"
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("PFL / Listen Bus").fontWeight(.semibold)
                Spacer()
                let hasActivePFL = !engine.pflActiveChains.isEmpty
                Button("Clear", action: engine.clearAllPFL)
                    .buttonStyle(DeskButton(signal: Desk.blue))
                    .opacity(hasActivePFL ? 1 : 0)
                    .disabled(!hasActivePFL)
                    .allowsHitTesting(hasActivePFL)
                    .accessibilityHidden(!hasActivePFL)
                    .help("Clear PFL on all chains")
            }
            MasterMeterReadout(engine: engine, firstOutput: nil, stereo: true, label: "PFL")
            Text("\(route)  ·  Trim \(Desk.db(engine.pflTrimDB))")
                .foregroundStyle(Desk.secondary)
        }
        .padding(6)
        .background(Desk.bay, in: RoundedRectangle(cornerRadius: 4))
    }

    private func outputRow(_ first: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(pairName(first)).fontWeight(.semibold)
                Spacer()
                let clamped = hasFlag(meters.outputClamped, at: first)
                Text("SAFE")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Desk.amber)
                    .opacity(clamped ? 1 : 0)
                    .accessibilityHidden(!clamped)
            }
            MasterMeterReadout(engine: engine, firstOutput: first,
                               stereo: pairChannels(first).count == 2, label: pairName(first))
        }
        .padding(6)
        .background(Desk.bay, in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct MasterMeterReadout: View {
    let engine: EngineController
    let firstOutput: Int?
    let stereo: Bool
    let label: String
    @StateObject private var state = MeterState()

    private var peakDB: Float { state.maximum > 0 ? 20 * log10(state.maximum) : -.infinity }
    private var clipped: Bool { state.clipped || peakDB >= 0 }
    private var value: String { peakDB.isFinite ? String(format: peakDB > 0 ? "+%.1f" : "%.1f", peakDB) : "−∞" }

    var body: some View {
        HStack(spacing: 6) {
            bars.frame(height: 14)
            Text("CLIP")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Desk.red)
                .padding(.horizontal, 4)
                .background(Desk.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
                .opacity(clipped ? 1 : 0)
                .accessibilityHidden(!clipped)
            Button(action: engine.resetMasterPeaks) {
                Text(value)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(clipped ? Desk.red : peakDB >= -3 ? Desk.amber : Desk.text)
                    .frame(width: 42, height: 24, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset master peaks, \(label) peak \(value) dBFS")
            .help("\(label) peak: \(value) dBFS. Click to reset master peaks.")
        }
        .onReceive(engine.$masterMeters, perform: update)
    }

    private var bars: some View {
        Canvas { context, size in
            let count = stereo ? 2 : 1
            let height = (size.height - CGFloat(count - 1) * 2) / CGFloat(count)
            func position(_ db: Float) -> CGFloat { CGFloat((db + 60) / 60) * size.width }

            for channel in 0..<count {
                let y = CGFloat(channel) * (height + 2)
                func rect(_ low: CGFloat, _ high: CGFloat) -> Path {
                    Path(CGRect(x: low, y: y, width: high - low, height: height))
                }
                context.fill(rect(0, size.width), with: .color(Desk.control))
                for (low, high, color): (Float, Float, Color) in [
                    (-60, -12, Desk.green), (-12, -3, Desk.amber), (-3, 0, Desk.red)
                ] where state.peaks[channel] > low {
                    context.fill(rect(position(low), position(min(high, state.peaks[channel]))), with: .color(color))
                }
                if state.holds[channel] > -60 {
                    let end = max(1, position(state.holds[channel]))
                    context.fill(rect(end - 1, end), with: .color(Desk.text))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func update(_ meters: MasterMeterState) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let firstOutput else {
            state.update(meters.pflPeakL, meters.pflPeakR,
                         maximum: max(meters.pflPeakHoldL, meters.pflPeakHoldR), clipped: meters.pflClip, now: now)
            return
        }
        let peaks = meters.outputPeaks.dropFirst(firstOutput).prefix(stereo ? 2 : 1)
        let holds = meters.outputPeakHolds.dropFirst(firstOutput).prefix(stereo ? 2 : 1)
        let clips = meters.outputClips.dropFirst(firstOutput).prefix(stereo ? 2 : 1)
        state.update(peaks.first ?? 0, peaks.dropFirst().first ?? 0,
                     maximum: holds.max() ?? 0, clipped: clips.contains(true), now: now)
    }
}
