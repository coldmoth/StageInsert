import SwiftUI

extension Desk {
    static let channelColors: [(String, Color)] = [
        ("Steel", color(0x789CC0)), ("Sage", color(0x82AA94)), ("Sand", color(0xC2A477)),
        ("Lavender", color(0xA095C5)), ("Terracotta", color(0xC48D80)), ("Teal", color(0x70A9AA)),
        ("Olive", color(0xA7AF78)), ("Rose", color(0xB989A2)), ("Slate", color(0x8594AE)), ("Clay", color(0xAD927D))
    ]
}

extension Chain {
    var accent: Color { Desk.channelColors[colorIndex].1 }
}

struct ChannelColorPicker: View {
    @ObservedObject var chain: Chain
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Circle().fill(chain.accent).frame(width: 12, height: 12)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Channel color")
        .popover(isPresented: $showing) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24)), count: 5)) {
                ForEach(Desk.channelColors.indices, id: \.self) { i in
                    Button { chain.colorIndex = i; showing = false } label: {
                        Circle().fill(Desk.channelColors[i].1).frame(width: 24, height: 24)
                            .overlay { if chain.colorIndex == i { Image(systemName: "checkmark").foregroundStyle(Desk.canvas) } }
                    }.buttonStyle(.plain).help(Desk.channelColors[i].0)
                }
            }.padding(10).background(Desk.surface)
        }
    }
}
