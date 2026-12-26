import AppKit
import CStageInsertEngine
import SwiftUI

extension EngineController {
    var pflActiveChains: [Chain] { chains.filter(\.pfl) }

    @discardableResult
    func configurePFLBus(outputChannel: Int32, trimDB: Float) -> Bool {
        guard !showMode || isLoadingSession || outputChannel == pflOutputChannel else { return false }
        guard let handle, trimDB.isFinite else { return false }
        let trim = min(12, max(-48, trimDB))
        guard si_engine_set_pfl_bus(handle, outputChannel, trim) else { return false }
        if pflOutputChannel != outputChannel || pflTrimDB != trim {
            pflOutputChannel = outputChannel
            pflTrimDB = trim
            markDirty()
        }
        return true
    }

    func togglePFL(_ chain: Chain, exclusive: Bool = false) {
        guard let handle, chains.contains(where: { $0 === chain }) else { return }
        let enabled = exclusive || !chain.pfl
        objectWillChange.send()
        if exclusive {
            for other in pflActiveChains where other !== chain {
                guard si_engine_set_chain_pfl(handle, other.id, false) else {
                    error = "Could not clear PFL for \(other.name)."
                    return
                }
                other.pfl = false
                markDirty()
            }
        }
        guard si_engine_set_chain_pfl(handle, chain.id, enabled) else {
            error = "Could not change PFL for \(chain.name)."
            return
        }
        if chain.pfl != enabled {
            chain.pfl = enabled
            markDirty()
        }
    }

    func clearAllPFL() {
        guard let handle else { return }
        si_engine_clear_all_pfl(handle)
        let active = pflActiveChains
        guard !active.isEmpty else { return }
        objectWillChange.send()
        for chain in active { chain.pfl = false }
        markDirty()
    }
}

struct ChainPFLButton: View {
    @ObservedObject var chain: Chain
    let engine: EngineController

    var body: some View {
        Button {
            engine.togglePFL(chain, exclusive: NSEvent.modifierFlags.contains(.option))
        } label: {
            Text("PFL").frame(minWidth: 10, maxWidth: .infinity)
        }
        .buttonStyle(DeskButton(signal: chain.pfl ? Desk.blue : nil))
        .accessibilityValue(chain.pfl ? "On" : "Off")
        .help("Pre-Fader Listen (post-inserts, pre-mute) — Option-click for exclusive PFL")
    }
}

struct PFLTopBarControl: View {
    @ObservedObject var engine: EngineController
    @State private var showSettings = false

    var body: some View {
        let count = engine.pflActiveChains.count
        let hasOutput = engine.pflOutputChannel >= 0 && engine.pflOutputChannel < engine.audio.output_channels
        Button {
            if NSEvent.modifierFlags.contains(.option) {
                engine.clearAllPFL()
            } else {
                showSettings.toggle()
            }
        } label: {
            ZStack(alignment: .leading) {
                Text("PFL 99").hidden()
                Text(count == 0 ? "PFL" : "PFL \(count)")
            }
            .monospacedDigit()
        }
        .buttonStyle(DeskButton(signal: count == 0 ? nil : hasOutput ? Desk.blue : Desk.amber))
        .fixedSize()
        .background(PFLRightClickTarget { engine.clearAllPFL() })
        .help(count > 0 && !hasOutput
              ? "PFL active — assign a Listen output pair"
              : "Listen Bus settings — Option-click or right-click to clear all PFL")
        .popover(isPresented: $showSettings, arrowEdge: .bottom) {
            PFLSettingsPopover(engine: engine)
        }
    }
}

private struct PFLRightClickTarget: NSViewRepresentable {
    let clear: () -> Void

    func makeNSView(context: Context) -> TargetView { TargetView() }

    func updateNSView(_ view: TargetView, context: Context) { view.clear = clear }

    final class TargetView: NSView {
        var clear: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                self.clear?()
                return nil
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

private struct PFLSettingsPopover: View {
    @ObservedObject var engine: EngineController

    private var outputStarts: [Int32] {
        let outputs = engine.audio.output_channels
        if outputs < 2 { return outputs == 1 ? [0] : [] }
        return Array(stride(from: 0, through: outputs - 2, by: 2))
    }

    var body: some View {
        let options = outputStarts
        let active = engine.pflActiveChains
        VStack(alignment: .leading, spacing: 10) {
            Text("Listen Bus").font(.system(size: 13, weight: .semibold))
            Picker("Output", selection: Binding(
                get: { engine.pflOutputChannel },
                set: { engine.configurePFLBus(outputChannel: $0, trimDB: engine.pflTrimDB) }
            )) {
                Text("Off").tag(Int32(-1))
                ForEach(options, id: \.self) { output in
                    Text(engine.audio.output_channels == 1 ? "Out 1" : "Out \(output + 1)–\(output + 2)")
                        .tag(output)
                }
                if engine.pflOutputChannel >= 0 && !options.contains(engine.pflOutputChannel) {
                    Text("Out \(Int(engine.pflOutputChannel) + 1) (Unavailable)").tag(engine.pflOutputChannel)
                }
            }
            .disabled(engine.showMode)
            .fixedSize(horizontal: false, vertical: true)
            if engine.showMode {
                Text("Output routing locked in Show Mode").foregroundStyle(Desk.amber)
            }
            HStack(spacing: 8) {
                Text("Trim")
                ProFlatSlider(value: Binding(
                    get: { Double(engine.pflTrimDB) },
                    set: { engine.configurePFLBus(outputChannel: engine.pflOutputChannel, trimDB: Float($0)) }
                ), range: -48...12, step: 0.1, defaultValue: 0)
                .frame(height: 28)
                .accessibilityLabel("Listen trim")
                .accessibilityValue(Desk.db(engine.pflTrimDB))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment:
                        engine.configurePFLBus(outputChannel: engine.pflOutputChannel, trimDB: engine.pflTrimDB + 1)
                    case .decrement:
                        engine.configurePFLBus(outputChannel: engine.pflOutputChannel, trimDB: engine.pflTrimDB - 1)
                    @unknown default: break
                    }
                }
                Text(Desk.db(engine.pflTrimDB)).font(Desk.number.monospacedDigit())
                    .frame(width: 56, alignment: .trailing)
            }
            DeskDivider()
            HStack {
                Text("Active PFL").foregroundStyle(Desk.secondary)
                Spacer()
                Button("Clear All PFL") { engine.clearAllPFL() }
                    .buttonStyle(DeskButton())
                    .disabled(active.isEmpty)
            }
            if active.isEmpty {
                Text("No channels selected for PFL").foregroundStyle(Desk.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(active) { chain in
                            HStack {
                                Text(chain.name).lineLimit(1).help(chain.name)
                                Spacer()
                                Button("Off") { engine.togglePFL(chain) }
                                    .buttonStyle(DeskButton(signal: Desk.blue))
                                    .accessibilityLabel("Clear PFL for \(chain.name)")
                            }
                        }
                    }
                }
                .frame(height: min(CGFloat(active.count) * 27, 135))
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(12)
        .frame(width: 280)
        .background(Desk.surface)
    }
}
