import AppKit
import CoreGraphics
import SwiftUI

struct ProFlatSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let defaultValue: Double
    @State private var hovered = false
    @State private var dragging = false

    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let thumbW: CGFloat = 8
            let trackW = max(1, width - thumbW)
            let thumbX = CGFloat(normalized) * trackW

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Desk.bay)
                    .frame(height: 4)

                Capsule()
                    .fill(dragging || hovered ? Desk.blue : Desk.blue.opacity(0.65))
                    .frame(width: thumbX + thumbW / 2, height: 4)

                RoundedRectangle(cornerRadius: Desk.Radius.control)
                    .fill(dragging ? Desk.blue : hovered ? Desk.text : Desk.secondary)
                    .frame(width: thumbW, height: 14)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if NSEvent.modifierFlags.intersection([.option, .command]).isEmpty == false {
                            value = defaultValue
                            return
                        }
                        dragging = true
                        let frac = min(1, max(0, (gesture.location.x - thumbW / 2) / trackW))
                        let raw = range.lowerBound + Double(frac) * (range.upperBound - range.lowerBound)
                        let snapped = step > 0 ? (raw / step).rounded() * step : raw
                        value = min(range.upperBound, max(range.lowerBound, snapped))
                    }
                    .onEnded { _ in dragging = false }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { value = defaultValue }
            )
            .onHover { hovered = $0 }
        }
        .focusable()
        .onKeyPress(.leftArrow) { adjust(by: -step) }
        .onKeyPress(.downArrow) { adjust(by: -step) }
        .onKeyPress(.rightArrow) { adjust(by: step) }
        .onKeyPress(.upArrow) { adjust(by: step) }
    }

    @discardableResult
    func adjust(by delta: Double) -> KeyPress.Result {
        value = min(range.upperBound, max(range.lowerBound, value + delta))
        return .handled
    }
}

@MainActor
struct StatusBarView: View {
    @ObservedObject var engine: EngineController
    @ObservedObject private var previews: PluginPreviewStore
    var prefs = RackPreferences()

    init(engine: EngineController) {
        self.engine = engine
        previews = engine.previews
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(rackCounts)
            separator
            ZStack(alignment: .leading) {
                Text("Autosave Paused").hidden()
                Text(autosaveStatus)
            }
            if prefs.previews && prefs.enhanced &&
                (!CGPreflightScreenCaptureAccess() || previews.screenCapturePermissionMissing) {
                Button {
                    previews.requestScreenCapturePermission()
                    previews.openScreenRecordingSettings()
                } label: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(Desk.amber)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Grant Screen Recording Permission")
                .help("Screen Recording permission required for GPU plugin previews")
            }
            Spacer(minLength: 8)
            layoutToggle
            sizeControl
            separator
            Button("Cues") { prefs.showCueSidebar.toggle() }
                .buttonStyle(DeskButton(signal: prefs.showCueSidebar ? Desk.blue : nil))
                .accessibilityAddTraits(prefs.showCueSidebar ? .isSelected : [])
                .help("Toggle Cue Sidebar (⌥⌘K)")
            Button {
                prefs.showMasterMetersSidebar.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text("Meters")
                    Circle()
                        .fill(engine.masterMeters.anyOutputClipped ? Desk.red : Desk.amber)
                        .frame(width: 5, height: 5)
                        .opacity(!prefs.showMasterMetersSidebar &&
                                 (engine.masterMeters.anyOutputClipped || engine.masterMeters.anyOutputClamped) ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(DeskButton(signal: prefs.showMasterMetersSidebar ? Desk.blue : nil))
            .accessibilityAddTraits(prefs.showMasterMetersSidebar ? .isSelected : [])
            .help("Toggle Master Meters Sidebar (⌥⌘M)")
        }
        .font(Desk.number.monospacedDigit())
        .foregroundStyle(Desk.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Desk.surface)
        .overlay(alignment: .top) { DeskDivider() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if prefs.previews && prefs.enhanced { previews.recheckScreenCapturePermission() }
        }
    }

    private static let autosaveTimeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func autosaveStatus(for engine: EngineController) -> String {
        if engine.autosaveIntervalSeconds == 0 { return "Autosave Off" }
        if engine.showMode { return "Autosave Paused" }
        guard let date = engine.lastAutosaveDate else { return "Autosave Ready" }
        return "Autosave \(autosaveTimeFormat.string(from: date))"
    }

    private var autosaveStatus: String { Self.autosaveStatus(for: engine) }

    private var rackCounts: String {
        let buses = engine.busChains.count
        let plugins = engine.chains.reduce(0) { count, chain in
            chain.slots.reduce(count) { $1 == nil ? $0 : $0 + 1 }
        }
        var counts = ["\(engine.chains.count - buses) ch"]
        if buses > 0 { counts.append("\(buses) bus") }
        counts.append("\(plugins) plugins")
        return counts.joined(separator: " · ")
    }

    private var separator: some View {
        DeskDivider()
            .frame(width: 12)
            .rotationEffect(.degrees(90))
            .frame(width: Desk.hairline, height: 12)
            .accessibilityHidden(true)
    }

    private var layoutToggle: some View {
        HStack(spacing: 0) {
            ForEach(RackLayout.allCases, id: \.self) { layout in
                Button {
                    prefs.layout = layout
                } label: {
                    Text(layout.rawValue)
                        .font(Desk.label)
                        .foregroundStyle(prefs.layout == layout ? Desk.blue : Desk.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(prefs.layout == layout ? Desk.active : Desk.control)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(prefs.layout == layout ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Desk.Radius.control))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rack Layout")
    }

    private var sizeControl: some View {
        let list = prefs.layout == .list
        let title = list ? "Channel row height" : "Channel strip width"
        let size = list ? prefs.listRowHeight : prefs.stripWidth
        let slider = ProFlatSlider(value: list ? prefs.$listHeight : prefs.$width,
                                   range: list ? 84...184 : 168...384,
                                   step: list ? 4 : 2, defaultValue: list ? 116 : 252)
        return HStack(spacing: 5) {
            ZStack(alignment: .trailing) {
                Text("HEIGHT").hidden()
                Text(list ? "HEIGHT" : "WIDTH")
            }
            .font(Desk.label)
            .accessibilityHidden(true)
            slider
                .frame(width: 88, height: 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int(size.rounded())) points")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: slider.adjust(by: slider.step)
                    case .decrement: slider.adjust(by: -slider.step)
                    @unknown default: break
                    }
                }
                .help("\(title) · double-click or Option-click to reset")
        }
    }
}
