import AppKit
import SwiftUI

@main
struct StageInsertApp: App {
    @NSApplicationDelegateAdaptor(StageInsertDelegate.self) private var delegate

    var body: some Scene {
        Window("StageInsert", id: "rack") {
            RackView(engine: delegate.engine)
                .frame(minWidth: 960, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1120, height: 680)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class StageInsertDelegate: NSObject, NSApplicationDelegate {
    let engine = EngineController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
        engine.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.shutdown()
    }
}

private struct RackView: View {
    @ObservedObject var engine: EngineController
    @State private var layout = RackLayout.strips

    var body: some View {
        VStack(spacing: 0) {
            TopBarView(engine: engine, layout: $layout)
            if layout == .strips {
                GeometryReader { proxy in
                    let height = max(560, proxy.size.height - 20)
                    ScrollView([.horizontal, .vertical]) {
                        HStack(alignment: .top, spacing: 5) {
                            ForEach(engine.chains) { chain in
                                ChainStripView(chain: chain, engine: engine, inputs: engine.audio.input_channels,
                                               outputs: engine.audio.output_channels, height: height)
                            }
                            AddChainCard(height: height) { engine.addChain() }
                        }
                        .padding(10)
                        .frame(minWidth: proxy.size.width, alignment: .leading)
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(engine.chains) { chain in
                            ChainRowView(chain: chain, engine: engine, inputs: engine.audio.input_channels,
                                         outputs: engine.audio.output_channels)
                        }
                    }.padding(8)
                }
            }
        }
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .sheet(item: $engine.picking) { PluginPickerSheet(engine: engine, address: $0) }
        .engineAlert(engine, when: engine.picking == nil)
    }
}

private struct AddChainCard: View {
    let height: CGFloat
    let add: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: add) {
            Label("Add Chain", systemImage: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered ? Desk.text : Desk.secondary)
                .frame(width: 136, height: height)
                .background(hovered ? Desk.surface : Color.clear)
                .overlay {
                    Rectangle().inset(by: Desk.hairline / 2)
                        .stroke(hovered ? Desk.blue : Desk.border,
                                style: StrokeStyle(lineWidth: Desk.hairline, dash: [4, 3]))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
