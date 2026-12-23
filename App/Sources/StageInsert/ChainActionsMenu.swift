import SwiftUI

@MainActor
func confirmReplacement(_ message: String, action: String = "Replace") -> Bool {
    let alert = NSAlert()
    alert.messageText = message
    alert.addButton(withTitle: action).hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}

struct ChainActionsMenu: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @Binding var renameRequest: Int

    var body: some View {
        Menu {
            Button("Rename…") { renameRequest += 1 }
            Menu("Channel Color") {
                Picker("Channel Color", selection: $chain.colorIndex) {
                    ForEach(Desk.channelColors.indices, id: \.self) { i in
                        Label {
                            Text(Desk.channelColors[i].0)
                        } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(Desk.channelColors[i].1)
                        }.tag(i)
                    }
                }.pickerStyle(.inline).labelsHidden()
            }
            Divider()
            Menu("Copy Inserts To") {
                ForEach(engine.chains.filter { $0 !== chain }) { other in
                    InsertDestination(source: chain, target: other, engine: engine)
                }
            }.disabled(engine.chains.count < 2)
            Button("Duplicate Channel") { engine.duplicateChain(chain) }
            Divider()
            Button("Delete Channel…", role: .destructive) {
                if chain.slots.allSatisfy({ $0 == nil }) ||
                    confirmReplacement("Delete channel \"\(chain.name)\" and its plugins?", action: "Delete") {
                    engine.remove(chain)
                }
            }
        } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
        .help("Channel actions")
    }
}

private struct InsertDestination: View {
    let source: Chain
    @ObservedObject var target: Chain
    let engine: EngineController

    var body: some View {
        let count = target.slots.compactMap { $0 }.count
        let label = String(format: "%02d", target.id) + " \(target.name) · \(count)/\(target.slots.count)"
        Button(label) {
            let revision = engine.graphRevision
            guard count == 0 || confirmReplacement("Replace \(count) plugins on \"\(target.name)\"?"),
                  revision == engine.graphRevision else { return }
            engine.copyChainSlots(from: source, to: target, replaceExisting: count > 0)
        }
    }
}
