import SwiftUI

extension Desk {
    static let channelColors: [(String, Color)] = [
        ("Cobalt", color(0x3B82F6)),
        ("Cyan", color(0x06B6D4)),
        ("Emerald", color(0x10B981)),
        ("Lime", color(0x84CC16)),
        ("Gold", color(0xF59E0B)),
        ("Tangerine", color(0xF97316)),
        ("Crimson", color(0xEF4444)),
        ("Rose", color(0xEC4899)),
        ("Violet", color(0x8B5CF6)),
        ("Slate", color(0x64748B))
    ]
}

extension Chain {
    var accent: Color { Desk.channelColors[colorIndex % Desk.channelColors.count].1 }
}

struct ChannelColorPicker: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Circle().fill(chain.accent).frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: Desk.hairline))
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Channel color")
        .popover(isPresented: $showing) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24)), count: 5), spacing: 6) {
                ForEach(Desk.channelColors.indices, id: \.self) { i in
                    Button { engine.setChainColor(chain, index: i); showing = false } label: {
                        Circle().fill(Desk.channelColors[i].1).frame(width: 22, height: 22)
                            .overlay {
                                if chain.colorIndex == i {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Desk.canvas)
                                }
                            }
                    }.buttonStyle(.plain).help(Desk.channelColors[i].0)
                }
            }.padding(10).background(Desk.surface)
        }
    }
}
