import SwiftUI

struct PluginPickerSheet: View {
    @ObservedObject var engine: EngineController
    let address: SlotAddress
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var format = "All"
    @State private var selection: Plugin.ID?

    private var matches: [Plugin] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return engine.plugins.filter { plugin in
            (format == "All" || plugin.format == format) &&
                (query.isEmpty || plugin.name.localizedStandardContains(query) ||
                 plugin.manufacturer.localizedStandardContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Plugin").font(.system(size: 13, weight: .semibold))
            HStack {
                TextField("Search plugins", text: $search)
                    .focused($searchFocused)
                    .onSubmit(addSelection)
                Picker("Format", selection: $format) {
                    ForEach(["All", "AU", "VST3"], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            Table(matches, selection: $selection) {
                TableColumn("Plugin") { (plugin: Plugin) in
                    Text(plugin.name)
                        .onTapGesture(count: 2) { add(plugin) }
                }
                TableColumn("Manufacturer", value: \.manufacturer)
                TableColumn("Format", value: \.format).width(62)
            }
            .scrollContentBackground(.hidden)
            .background(Desk.canvas)
            .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
            .overlay {
                if matches.isEmpty { Text("No matching plugins").foregroundStyle(Desk.secondary).allowsHitTesting(false) }
            }
            HStack {
                Button("Scan") { engine.scan() }.buttonStyle(DeskButton()).disabled(engine.scanning)
                Button("Full Rescan") { engine.scan(rescanAll: true) }
                    .buttonStyle(DeskButton()).disabled(engine.scanning)
                    .help("Clear blacklist and rescan all AU and VST3 plugins")
                if engine.scanning { ProgressView().controlSize(.small) }
                Text(engine.scanStatus).foregroundStyle(Desk.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(DeskButton()).keyboardShortcut(.cancelAction)
                Button("Add") { addSelection() }
                    .buttonStyle(DeskButton(signal: Desk.blue))
                    .disabled(!matches.contains { $0.id == selection })
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(12)
        .frame(width: 610, height: 430)
        .background(Desk.surface)
        .defaultFocus($searchFocused, true)
        .engineAlert(engine)
    }

    private func addSelection() {
        if let plugin = matches.first(where: { $0.id == selection }) { add(plugin) }
    }

    private func add(_ plugin: Plugin) {
        guard engine.load(plugin, into: address) else { return }
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            engine.openEditorIfAvailable(address)
        }
    }
}

extension View {
    func engineAlert(_ engine: EngineController, when enabled: Bool = true) -> some View {
        alert("StageInsert", isPresented: Binding(
            get: { enabled && engine.error != nil },
            set: { if !$0 && enabled { engine.error = nil } }
        )) {
            Button("OK") { engine.error = nil }
        } message: {
            Text(engine.error ?? "")
        }
    }
}
