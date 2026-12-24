import SwiftUI

struct IOMatrixView: View {
    private enum Tab: String, CaseIterable {
        case inputs = "Inputs → Chains"
        case outputs = "Outputs & Buses"
    }

    private enum Column: Equatable {
        case bus(Int32)
        case hardware(Int32)
    }

    private struct Hover: Equatable {
        var rowID: Int32? = nil
        var columnID: Column? = nil
    }

    @ObservedObject var engine: EngineController
    var onDismiss: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.inputs
    @State private var scrollOrigin = CGPoint.zero
    @State private var hovered: Hover?

    private let scrollSpace = "IOMatrixScroll"
    private let nameWidth: CGFloat = 142
    private let headerHeight: CGFloat = 36
    private let rowHeight: CGFloat = 28
    private let cellSpacing: CGFloat = 2
    private let hardwareWidth: CGFloat = 42
    private let busWidth: CGFloat = 78

    var body: some View {
        VStack(spacing: 0) {
            header
            DeskDivider()
            matrix.id(tab)
        }
        .frame(width: 820, height: 540)
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .preferredColorScheme(.dark)
        .engineAlert(engine)
        .onChange(of: tab) { _, _ in
            hovered = nil
            scrollOrigin = .zero
        }
    }

    private var header: some View {
        let required = engine.requiredAutoPatchChannels
        return HStack(spacing: 8) {
            Text("I/O Matrix")
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 10)
            Picker("Routing", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            Spacer(minLength: 10)
            if engine.showMode {
                Text("Show Mode — Read Only")
                    .font(Desk.label)
                    .foregroundStyle(Desk.amber)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(Desk.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
            } else {
                Button("+ Chain") { engine.addChain() }
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Add Chain")
                Button("+ Bus") { if !engine.showMode { engine.addBus() } }
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Add Bus")
                Button("Auto 1:1") { if !engine.showMode { engine.autoPatchOneToOne() } }
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .disabled(required == 0)
                    .help("Patch insert chains directly to matching hardware inputs and outputs in rack order. Requires \(required) channels in each direction.")
            }
            Button("Close") {
                if let onDismiss { onDismiss() } else { dismiss() }
            }
                .buttonStyle(DeskButton())
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .keyboardShortcut(.cancelAction)
        }
        .padding(12)
        .background(Desk.surface)
    }

    private var matrix: some View {
        let input = tab == .inputs
        let inserts = engine.insertChains
        let buses = input ? [] : engine.busChains
        let channels = 0..<max(0, input ? engine.audio.input_channels : engine.audio.output_channels)
        let rows = inserts + buses
        let hardwareCounts = hardwareAssignments(rows, input: input, channelCount: channels.upperBound)
        let busCounts = Dictionary(grouping: inserts.filter { $0.outputBusID != 0 }, by: \.outputBusID)

        return Group {
            if rows.isEmpty || (channels.isEmpty && buses.isEmpty) {
                Text(rows.isEmpty
                     ? (input ? "No insert chains." : "No chains or buses.")
                     : (input ? "No hardware inputs available." : "No hardware outputs available."))
                    .font(.system(size: 12))
                    .foregroundStyle(Desk.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: cellSpacing) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, chain in
                            HStack(spacing: cellSpacing) {
                                sourceLabel(chain, position: chain.isBus ? "B\(index - inserts.count + 1)" : "\(index + 1)",
                                            input: input)
                                    .offset(x: max(0, -scrollOrigin.x))
                                    .zIndex(1)
                                ForEach(buses) { bus in
                                    busCell(chain, bus: bus)
                                }
                                ForEach(channels, id: \.self) { channel in
                                    hardwareCell(chain, channel: channel, channelCount: channels.upperBound,
                                                 shared: input && hardwareCounts[channel, default: 0] > 1, input: input)
                                }
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.top, headerHeight + cellSpacing)
                    .overlay(alignment: .topLeading) {
                        // Keep pinned headers alive when their original row scrolls out of view.
                        matrixHeaders(input: input, buses: buses, channels: channels,
                                      hardwareCounts: hardwareCounts, busCounts: busCounts)
                            .offset(y: max(0, -scrollOrigin.y))
                    }
                    .background(alignment: .topLeading) {
                        GeometryReader { proxy in
                            let origin = proxy.frame(in: .named(scrollSpace)).origin
                            Color.clear.onChange(of: origin, initial: true) { _, newOrigin in
                                if abs(newOrigin.x - scrollOrigin.x) > 0.25 || abs(newOrigin.y - scrollOrigin.y) > 0.25 {
                                    scrollOrigin = newOrigin
                                }
                            }
                        }
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: scrollSpace)
                .defaultScrollAnchor(.topLeading)
                .onHover { inside in
                    if !inside { hovered = nil }
                }
                .padding(12)
            }
        }
        .font(Desk.label.monospacedDigit())
    }

    private func matrixHeaders(input: Bool, buses: [Chain], channels: Range<Int32>,
                               hardwareCounts: [Int32: Int], busCounts: [Int32: [Chain]]) -> some View {
        HStack(spacing: cellSpacing) {
            columnHeader(input ? "CHAIN" : "SOURCE", count: 0, width: nameWidth)
                .overlay(alignment: .trailing) { labelBorder }
                .background(alignment: .leading) { Desk.surface.frame(width: nameWidth + cellSpacing) }
                .offset(x: max(0, -scrollOrigin.x))
                .zIndex(1)
            ForEach(buses) { bus in
                columnHeader(bus.name, count: busCounts[bus.id]?.count ?? 0, width: busWidth,
                             bus: true, column: .bus(bus.id))
            }
            ForEach(channels, id: \.self) { channel in
                columnHeader("\(input ? "IN" : "OUT") \(channel + 1)",
                             count: input ? 0 : hardwareCounts[channel, default: 0], width: hardwareWidth,
                             column: .hardware(channel))
            }
        }
        .background(alignment: .top) {
            Desk.surface.frame(height: headerHeight + cellSpacing)
                .allowsHitTesting(false)
        }
    }

    private var labelBorder: some View {
        Desk.border.frame(width: Desk.hairline)
            .allowsHitTesting(false)
    }

    private func updateHover(_ location: Hover, inside: Bool) {
        if inside {
            hovered = location
        } else if hovered == location {
            hovered = nil
        }
    }

    private func cellHighlight(_ rowID: Int32, _ columnID: Column) -> Color {
        if hovered?.columnID == columnID { return Desk.blue.opacity(0.10) }
        if hovered?.rowID == rowID { return Desk.active.opacity(0.45) }
        return .clear
    }

    private func hardwareAssignments(_ rows: [Chain], input: Bool, channelCount: Int32) -> [Int32: Int] {
        var counts: [Int32: Int] = [:]
        for chain in rows where input || chain.outputBusID == 0 {
            let start = input ? chain.input : chain.output
            let width: Int32 = chain.stereo ? 2 : 1
            guard start >= 0, start <= channelCount - width else { continue }
            for channel in start..<(start + width) {
                counts[channel, default: 0] += 1
            }
        }
        return counts
    }

    private func columnHeader(_ title: String, count: Int, width: CGFloat,
                              bus: Bool = false, column: Column? = nil) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .lineLimit(1)
                .foregroundStyle(bus ? Desk.amber : Desk.secondary)
            if count > 1 {
                Text("×\(count)")
                    .foregroundStyle(Desk.amber)
                    .padding(.horizontal, 3)
                    .background(Desk.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("\(count) sources summed")
            }
        }
        .padding(.horizontal, 3)
        .frame(width: width, height: headerHeight)
        .background {
            Desk.surface
            if let column, hovered?.columnID == column {
                Desk.blue.opacity(0.10)
            }
        }
        .onHover { inside in
            if let column { updateHover(Hover(columnID: column), inside: inside) }
        }
        .help(title)
    }

    private func sourceLabel(_ chain: Chain, position: String, input: Bool) -> some View {
        HStack(spacing: 5) {
            Rectangle().fill(chain.accent).frame(width: 3)
            Text(position).foregroundStyle(chain.isBus ? Desk.amber : Desk.secondary)
            Text(chain.name).lineLimit(1)
            Spacer(minLength: 0)
            Text(chain.stereo ? "ST" : "M")
                .foregroundStyle(Desk.secondary)
            MatrixSignalDot(meter: input ? chain.inputMeter : chain.outputMeter, stereo: chain.stereo)
                .padding(.trailing, 6)
        }
        .frame(width: nameWidth, height: rowHeight)
        .background(alignment: .topLeading) {
            Desk.surface
                .overlay {
                    if hovered?.rowID == chain.id { Desk.active.opacity(0.45) }
                }
                .frame(width: nameWidth + cellSpacing, height: rowHeight + cellSpacing)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) { labelBorder }
        .onHover { updateHover(Hover(rowID: chain.id), inside: $0) }
        .help(chain.name)
    }

    private func hardwareCell(_ chain: Chain, channel: Int32, channelCount: Int32, shared: Bool,
                              input: Bool) -> some View {
        let start = input ? chain.input : chain.output
        let end = channelCount - (chain.stereo ? 2 : 1)
        let active = coversHardwareChannel(chain, channel: channel, lastStart: end, input: input)
        let left = channel == start
        let target = channelRoutingLabel(channel, stereo: chain.stereo)
        let help: String
        if active {
            help = "Unassign \(chain.name) \(input ? "input" : "output")"
        } else if channel <= end {
            help = "Patch \(chain.name) \(input ? "from hardware input" : "to hardware output") \(target)"
        } else {
            help = "No adjacent channel for the stereo pair"
        }
        let column = Column.hardware(channel)
        return MatrixPatchCell(width: hardwareWidth, height: rowHeight, active: active, shared: active && shared,
                               enabled: !engine.showMode && (active || channel <= end),
                               label: active ? (chain.stereo ? (left ? "L" : "R") : "●") : "",
                               help: help, highlight: cellHighlight(chain.id, column)) {
            guard !engine.showMode else { return }
            let clear = coversHardwareChannel(chain, channel: channel, lastStart: end, input: input)
            guard clear || channel <= end else { return }
            if input {
                engine.route(chain, stereo: chain.stereo, input: clear ? -1 : channel, output: chain.output)
            } else if clear {
                engine.unassignOutput(for: chain)
            } else {
                engine.routeToHardware(chain, output: channel)
            }
        }
        .onHover { updateHover(Hover(rowID: chain.id, columnID: column), inside: $0) }
    }

    private func coversHardwareChannel(_ chain: Chain, channel: Int32, lastStart: Int32, input: Bool) -> Bool {
        let start = input ? chain.input : chain.output
        guard (input || chain.outputBusID == 0), start >= 0, start <= lastStart else { return false }
        return channel == start || (chain.stereo && channel - start == 1)
    }

    private func busCell(_ chain: Chain, bus: Chain) -> some View {
        let active = chain.outputBusID == bus.id
        let help = chain.isBus ? "Bus-to-bus routing disabled to prevent feedback loops"
            : active ? "Unassign \(chain.name) output" : "Route \(chain.name) to \(bus.name)"
        let column = Column.bus(bus.id)
        return MatrixPatchCell(width: busWidth, height: rowHeight, active: active, shared: false,
                               enabled: !engine.showMode && !chain.isBus, hatched: chain.isBus,
                               label: active ? "●" : "", help: help, highlight: cellHighlight(chain.id, column)) {
            guard !engine.showMode, !chain.isBus else { return }
            if chain.outputBusID == bus.id {
                engine.unassignOutput(for: chain)
            } else {
                engine.setOutputBus(chain, busID: bus.id)
            }
        }
        .onHover { updateHover(Hover(rowID: chain.id, columnID: column), inside: $0) }
    }
}

private struct MatrixSignalDot: View {
    @ObservedObject var meter: MeterState
    let stereo: Bool

    var body: some View {
        let active = meter.peaks.prefix(stereo ? 2 : 1).contains { $0 > -48 }
        Circle()
            .fill(active ? Desk.green : Desk.muted)
            .frame(width: 6, height: 6)
            .accessibilityLabel(active ? "Signal present" : "Below −48 dBFS")
    }
}

private struct MatrixPatchCell: View {
    let width: CGFloat
    let height: CGFloat
    let active: Bool
    let shared: Bool
    let enabled: Bool
    var hatched = false
    let label: String
    let help: String
    let highlight: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .foregroundStyle(Desk.canvas)
                .frame(width: width, height: height)
                .background {
                    if active {
                        Desk.blue
                    } else {
                        (enabled ? Desk.control : Desk.surface).overlay(highlight)
                    }
                }
                .overlay {
                    if hatched {
                        Canvas { context, size in
                            var lines = Path()
                            for x in stride(from: -size.height, to: size.width, by: 6) {
                                lines.move(to: CGPoint(x: x, y: size.height))
                                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                            }
                            context.stroke(lines, with: .color(Desk.border), lineWidth: Desk.hairline)
                        }
                    }
                    if shared {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Desk.amber, lineWidth: 2 * Desk.hairline)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .contentShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(active ? (shared ? "Patched, shared input" : "Patched") : "")
    }
}
