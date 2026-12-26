import AppKit
import SwiftUI

struct SnapshotSidebarView: View {
    @ObservedObject var engine: EngineController
    let onClose: () -> Void

    var body: some View {
        SnapshotCueBoard(engine: engine, docked: true, onHeaderAction: onClose)
    }
}

struct SnapshotCueBoard: View {
    private enum Field: Hashable {
        case name(UUID)
        case notes(UUID)
    }

    @ObservedObject var engine: EngineController
    let docked: Bool
    let onHeaderAction: () -> Void

    @State private var editing = false
    @State private var scopeExpanded = false
    @State private var editedField: Field?
    @State private var draft = ""
    @State private var suspendedDraft: (field: Field, text: String)?
    @FocusState private var focusedField: Field?

    private var canEdit: Bool { editing && !engine.showMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            let warning = engine.snapshotRecallWarning
            warningBanner(warning ?? "")
                .opacity(warning == nil ? 0 : 1)
                .allowsHitTesting(warning != nil)
                .disabled(warning == nil)
                .accessibilityHidden(warning == nil)
            if !engine.showMode, let pending = suspendedDraft {
                suspendedDraftBanner(pending)
            }
            recallScope
            DeskDivider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if engine.snapshots.isEmpty {
                        Text("No snapshots")
                            .foregroundStyle(Desk.secondary)
                            .padding(6)
                    }
                    ForEach(Array(engine.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                        row(snapshot, index: index)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            DeskDivider()
            HStack(spacing: 4) {
                navigationButton("Prev", shortcut: "⌥⌘[", delta: -1)
                navigationButton("Next", shortcut: "⌥⌘]", delta: 1)
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.surface)
        .onChange(of: focusedField) { previous, current in
            if let previous, previous != current, editedField == previous {
                commitField()
            }
        }
        .onChange(of: engine.showMode) { _, locked in
            if locked {
                if let field = editedField {
                    suspendedDraft = (field, draft)
                }
                editing = false
                clearField()
            }
        }
        .onDisappear {
            commitField()
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("CUES")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("Edit") {
                if canEdit { commitField() }
                editing.toggle()
            }
            .buttonStyle(DeskButton(signal: canEdit ? Desk.blue : nil))
            .accessibilityValue(canEdit ? "On" : "Off")
            .disabled(engine.showMode)
            action(docked ? "+" : "+ Capture", help: "Capture snapshot") {
                commitField()
                engine.captureSnapshot()
            }
            .disabled(engine.showMode || engine.handle == nil)
            action(docked ? "×" : "Dock", help: docked ? "Close cue sidebar" : "Dock cue sidebar") {
                commitField()
                onHeaderAction()
            }
        }
    }

    private func warningBanner(_ warning: String) -> some View {
        HStack(spacing: 6) {
            Text(warning)
                .foregroundStyle(Desk.amber)
                .lineLimit(2, reservesSpace: true)
                .help(warning)
            Spacer(minLength: 0)
            action("×", help: "Dismiss recall warning") { engine.snapshotRecallWarning = nil }
        }
        .padding(4)
        .background(Desk.bay)
    }

    private func suspendedDraftBanner(_ pending: (field: Field, text: String)) -> some View {
        HStack(spacing: 4) {
            Text("Unsaved cue edit")
                .foregroundStyle(Desk.amber)
                .lineLimit(1)
            Spacer(minLength: 0)
            action("Apply", help: "Apply unsaved cue edit") {
                switch pending.field {
                case .name(let id): engine.renameSnapshot(id, name: pending.text)
                case .notes(let id): engine.updateSnapshotNotes(id: id, notes: pending.text)
                }
                suspendedDraft = nil
            }
            action("×", help: "Discard unsaved cue edit") {
                suspendedDraft = nil
            }
        }
        .padding(4)
        .background(Desk.bay)
    }

    private var recallScope: some View {
        DisclosureGroup("Recall Scope", isExpanded: $scopeExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    scopeButton("Params", binding: $engine.snapshotRecallScope.chainParams)
                    scopeButton("Slot Byp", binding: $engine.snapshotRecallScope.slotBypass)
                }
                HStack(spacing: 4) {
                    scopeButton("Plugin State", binding: $engine.snapshotRecallScope.pluginStates)
                    scopeButton("Global Byp", binding: $engine.snapshotRecallScope.globalBypass)
                }
            }
            .padding(.top, 4)
        }
        .tint(Desk.secondary)
        .font(Desk.label)
    }

    private func scopeButton(_ label: String, binding: Binding<Bool>) -> some View {
        Button(label) { binding.wrappedValue.toggle() }
            .buttonStyle(DeskButton(signal: binding.wrappedValue ? Desk.blue : nil))
            .accessibilityValue(binding.wrappedValue ? "On" : "Off")
    }

    private func navigationButton(_ label: String, shortcut: String, delta: Int) -> some View {
        Button {
            commitField()
            engine.recallAdjacentSnapshot(delta: delta)
        } label: {
            HStack(spacing: 6) {
                Text(label)
                Text(shortcut).foregroundStyle(Desk.muted)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(DeskButton(signal: Desk.blue))
        .disabled(!engine.canRecallAdjacentSnapshot(delta: delta))
        .accessibilityLabel(delta < 0 ? "Previous Snapshot" : "Next Snapshot")
    }

    private func row(_ snapshot: GlobalSnapshot, index: Int) -> some View {
        let active = engine.activeSnapshotID == snapshot.id
        return VStack(alignment: .leading, spacing: 4) {
            if canEdit {
                HStack(spacing: 6) {
                    indexLabel(index, active: active)
                    editableField(.name(snapshot.id), placeholder: "Snapshot name", value: snapshot.name)
                }
                editableField(.notes(snapshot.id), placeholder: "Notes", value: snapshot.notes)
                HStack(spacing: 3) {
                    action("↑", help: "Move snapshot up") { move(snapshot.id, delta: -1) }
                        .disabled(index == 0)
                    action("↓", help: "Move snapshot down") { move(snapshot.id, delta: 1) }
                        .disabled(index == engine.snapshots.count - 1)
                    action("Dup", help: "Duplicate snapshot") { duplicate(snapshot.id) }
                    action("Update", help: "Update from current rack state") { confirmChange(snapshot.id, deleting: false) }
                    action("Delete", help: "Delete snapshot") { confirmChange(snapshot.id, deleting: true) }
                }
            } else {
                Button { engine.recallSnapshot(snapshot.id) } label: {
                    HStack(alignment: .top, spacing: 6) {
                        indexLabel(index, active: active)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snapshot.name)
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .lineLimit(1)
                            if !snapshot.notes.isEmpty {
                                Text(snapshot.notes)
                                    .foregroundStyle(Desk.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .padding(4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(snapshot.notes.isEmpty ? snapshot.name : "\(snapshot.name)\n\(snapshot.notes)")
            }
        }
        .padding(canEdit ? 4 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? Desk.blue.opacity(0.10) : Desk.bay, in: RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(active ? Desk.blue.opacity(0.65) : Desk.border, lineWidth: Desk.hairline)
                .allowsHitTesting(false)
        }
        .contextMenu {
            if !engine.showMode {
                Button("Rename") { beginEditing(.name(snapshot.id), value: snapshot.name) }
                Button("Edit Notes") { beginEditing(.notes(snapshot.id), value: snapshot.notes) }
                Button("Update from Current State") { confirmChange(snapshot.id, deleting: false) }
                Button("Move Up") { move(snapshot.id, delta: -1) }.disabled(index == 0)
                Button("Move Down") { move(snapshot.id, delta: 1) }.disabled(index == engine.snapshots.count - 1)
                Button("Duplicate") { duplicate(snapshot.id) }
                Button("Delete", role: .destructive) { confirmChange(snapshot.id, deleting: true) }
            }
        }
    }

    private func indexLabel(_ index: Int, active: Bool) -> some View {
        Text(String(format: "%02d", index + 1))
            .font(Desk.number.monospacedDigit())
            .foregroundStyle(active ? Desk.blue : Desk.secondary)
            .frame(minWidth: 22)
    }

    @ViewBuilder
    private func editableField(_ field: Field, placeholder: String, value: String) -> some View {
        Group {
            if editedField == field {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: field)
                    .onAppear { focusedField = field }
                    .onSubmit { commitField() }
                    .onExitCommand { clearField() }
            } else {
                Button { beginEditing(field, value: value) } label: {
                    Text(value.isEmpty ? placeholder : value)
                        .foregroundStyle(value.isEmpty ? Desk.secondary : Desk.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(value.isEmpty ? placeholder : value)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .background(Desk.control, in: RoundedRectangle(cornerRadius: 4))
    }

    private func beginEditing(_ field: Field, value: String) {
        guard !engine.showMode else { return }
        commitField()
        suspendedDraft = nil
        editing = true
        draft = value
        editedField = field
    }

    private func clearField() {
        editedField = nil
        focusedField = nil
    }

    private func commitField() {
        let field = editedField
        clearField()
        guard canEdit else { return }
        switch field {
        case .name(let id): engine.renameSnapshot(id, name: draft)
        case .notes(let id): engine.updateSnapshotNotes(id: id, notes: draft)
        case nil: break
        }
    }

    private func move(_ id: UUID, delta: Int) {
        commitField()
        engine.moveSnapshot(id, delta: delta)
    }

    private func duplicate(_ id: UUID) {
        commitField()
        engine.duplicateSnapshot(id)
    }

    private func confirmChange(_ id: UUID, deleting: Bool) {
        commitField()
        guard !engine.showMode, let snapshot = engine.snapshots.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = deleting ? "Delete snapshot \"\(snapshot.name)\"?"
            : "Update \"\(snapshot.name)\" with the current rack state?"
        alert.addButton(withTitle: deleting ? "Delete" : "Update").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if deleting { engine.deleteSnapshot(id) } else { engine.updateSnapshot(id) }
    }

    private func action(_ label: String, help: String, perform: @escaping () -> Void) -> some View {
        Button(label, action: perform)
            .buttonStyle(DeskButton())
            .fixedSize()
            .accessibilityLabel(help)
            .help(help)
    }
}
