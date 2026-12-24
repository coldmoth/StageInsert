import AppKit
import CStageInsertEngine
import SwiftUI

enum PluginLoadPhase: Int32 {
    case idle = 0
    case queued = 1
    case creating = 2
    case preparing = 3
    case publishing = 4
    case openingEditor = 5
    case completed = 6
    case failed = 7
    case cancelled = 8
    case timedOut = 9

    var label: String {
        switch self {
        case .idle: "Idle"
        case .queued: "Queued"
        case .creating: "Creating"
        case .preparing: "Preparing"
        case .publishing: "Publishing"
        case .openingEditor: "Opening UI"
        case .completed: "OK"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .timedOut: "Timed Out"
        }
    }
}

struct PluginLoadDiagnostic: Identifiable, Equatable {
    let id: UInt64
    let chainID: Int32
    let slotIndex: Int32
    let pluginName: String
    let pluginIdentifier: String
    let format: String
    let phase: PluginLoadPhase
    let result: Int32
    let queueMs: Int32
    let createMs: Int32
    let prepareMs: Int32
    let publishMs: Int32
    let editorMs: Int32
    let totalMs: Int32
    let onMainThread: Bool
    let errorMessage: String

    init(_ raw: SIPluginLoadDiagnostic) {
        id = raw.request_id
        chainID = raw.chain_id
        slotIndex = raw.slot_index
        pluginName = cString(raw.plugin_name)
        pluginIdentifier = cString(raw.plugin_identifier)
        format = formatName(cString(raw.format))
        phase = PluginLoadPhase(rawValue: raw.phase) ?? .idle
        result = raw.result
        queueMs = raw.queue_ms
        createMs = raw.create_ms
        prepareMs = raw.prepare_ms
        publishMs = raw.publish_ms
        editorMs = raw.editor_ms
        totalMs = raw.total_ms
        onMainThread = raw.on_main_thread
        errorMessage = cString(raw.error_message)
    }

    var displayName: String { pluginName.isEmpty ? pluginIdentifier : pluginName }
    var threadName: String { onMainThread ? "Main" : "Background" }
    var isError: Bool { phase != .cancelled && (result != 0 || phase == .failed || phase == .timedOut) }
    var isSlow: Bool { phase == .completed && totalMs >= 1500 }

    var status: String {
        switch phase {
        case .timedOut: "TIMEOUT"
        case .cancelled: "CANCEL"
        default: isError ? "ERR" : isSlow ? "SLOW" : phase.label
        }
    }

    var statusColor: Color {
        if isError { return Desk.red }
        if phase == .cancelled { return Desk.secondary }
        if totalMs >= 5000 { return Desk.red }
        return isSlow ? Desk.amber : Desk.green
    }

    var tooltip: String {
        """
        \(displayName) · \(phase.label)
        Queue \(queueMs) ms · Create \(createMs) ms · Prep \(prepareMs) ms
        Publish \(publishMs) ms · UI \(editorMs) ms · Total \(totalMs) ms
        Main Thread: \(onMainThread ? "Yes" : "No")
        Error: \(errorMessage.isEmpty ? "—" : errorMessage)
        """
    }
}

struct ActiveSlotLoad: Equatable {
    let pluginName: String
    let phase: PluginLoadPhase
    let elapsedMs: Int32
}

extension EngineController {
    func cancelPluginLoad(at address: SlotAddress) {
        guard let handle, loadingSlots[address] != nil else { return }
        if si_engine_cancel_plugin_load(handle, address.chain, address.index) {
            clearLoadingSlot(address)
        }
        refreshLoadDiagnostics()
    }

    func refreshLoadDiagnostics() {
        guard let handle else { return }
        let count = max(0, si_engine_get_load_diagnostic_count(handle))
        let diagnostics: [PluginLoadDiagnostic] = (0..<count).compactMap { index in
            var raw = SIPluginLoadDiagnostic()
            guard si_engine_get_load_diagnostic(handle, index, &raw) else { return nil }
            return PluginLoadDiagnostic(raw)
        }
        if loadDiagnostics != diagnostics { loadDiagnostics = diagnostics }
    }

    func pollActiveSlotLoads() {
        guard !loadingSlots.isEmpty, let handle else { return }
        var loads: [SlotAddress: ActiveSlotLoad] = [:]
        for (address, name) in loadingSlots {
            var raw = SIPluginLoadDiagnostic()
            guard si_engine_get_slot_load_status(handle, address.chain, address.index, &raw) else { continue }
            let pluginName = cString(raw.plugin_name)
            loads[address] = ActiveSlotLoad(pluginName: pluginName.isEmpty ? name : pluginName,
                                            phase: PluginLoadPhase(rawValue: raw.phase) ?? .queued,
                                            elapsedMs: raw.total_ms)
        }
        if activeSlotLoads != loads { activeSlotLoads = loads }
    }

    func clearLoadDiagnostics() {
        guard let handle else { return }
        si_engine_clear_load_diagnostics(handle)
        refreshLoadDiagnostics()
    }

    func formatLoadDiagnosticsReport() -> String {
        let header = "Plugin\tFormat\tStatus\tQueue (ms)\tCreate (ms)\tPrep (ms)\tPublish (ms)\tUI (ms)\tTotal (ms)\tThread\tError"
        let rows = loadDiagnostics.map { load in
            let timings = [load.queueMs, load.createMs, load.prepareMs, load.publishMs, load.editorMs, load.totalMs]
            let fields = [load.displayName, load.format, load.status] + timings.map(String.init)
                + [load.threadName, load.errorMessage]
            return fields.map { $0.components(separatedBy: CharacterSet.newlines.union(.controlCharacters)).joined(separator: " ") }
                .joined(separator: "\t")
        }
        return ([header] + rows).joined(separator: "\n")
    }
}

struct PluginLoadDiagnosticsView: View {
    @ObservedObject var engine: EngineController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("Plugin").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Status").frame(width: 62, alignment: .leading)
                    ForEach(["Create", "Prep", "UI", "Total"], id: \.self) { title in
                        Text(title).frame(width: 66, alignment: .trailing)
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Desk.secondary)
                .padding(.horizontal, 10)
                .frame(height: 27)
                .background(Desk.control)
                Rectangle().fill(Desk.border).frame(height: Desk.hairline)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(engine.loadDiagnostics) { load in
                            row(load)
                            Rectangle().fill(Desk.border).frame(height: Desk.hairline)
                        }
                    }
                }
                .overlay {
                    if engine.loadDiagnostics.isEmpty {
                        Text("No plugin loads recorded")
                            .foregroundStyle(Desk.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
            .background(Desk.canvas)
            .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline).allowsHitTesting(false))
            footer
        }
        .onAppear { engine.refreshLoadDiagnostics() }
    }

    private func row(_ load: PluginLoadDiagnostic) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(load.displayName)
                    .lineLimit(1)
                    .layoutPriority(0)
                if !load.format.isEmpty {
                    Text(load.format)
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(Desk.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Desk.control)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(load.status)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(load.statusColor)
                .frame(width: 62, alignment: .leading)
            timing(load.createMs)
            timing(load.prepareMs)
            timing(load.editorMs)
            timing(load.totalMs)
        }
        .padding(.horizontal, 10)
        .frame(height: 27)
        .contentShape(Rectangle())
        .help(load.tooltip)
    }

    private func timing(_ milliseconds: Int32) -> some View {
        Text("\(milliseconds) ms")
            .font(Desk.number.monospacedDigit())
            .frame(width: 66, alignment: .trailing)
    }

    private var footer: some View {
        let loads = engine.loadDiagnostics
        let slowCount = loads.count(where: \.isSlow)
        let errorCount = loads.count(where: \.isError)
        return HStack(spacing: 6) {
            Text("\(loads.count) loads · \(slowCount) slow · \(errorCount) errors")
                .font(Desk.number.monospacedDigit())
                .foregroundStyle(Desk.secondary)
            Spacer()
            Button("Copy Report") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(engine.formatLoadDiagnosticsReport(), forType: .string)
            }
            .buttonStyle(DeskButton())
            .disabled(loads.isEmpty)
            Button("Clear") { engine.clearLoadDiagnostics() }
                .buttonStyle(DeskButton())
                .disabled(loads.isEmpty)
        }
    }
}
