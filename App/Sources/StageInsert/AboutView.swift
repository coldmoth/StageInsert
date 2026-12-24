import AppKit
import SwiftUI

extension Bundle {
    var stageInsertVersionLabel: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "Version \(version) (Build \(build))"
    }
}

struct AboutView: View {
    private let repository = URL(string: "https://github.com/coldmoth/StageInsert")!

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("StageInsert").font(.title2.weight(.semibold))
                    Text(Bundle.main.stageInsertVersionLabel).foregroundStyle(Desk.secondary)
                }
            }
            Text("Low-latency macOS AU/VST3 live audio insert host")
            VStack(alignment: .leading, spacing: 5) {
                Text("GNU General Public License v3.0 (GPLv3)")
                Link("StageInsert on GitHub", destination: repository)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("THIRD-PARTY NOTICES").font(Desk.label).foregroundStyle(Desk.secondary)
                    .accessibilityAddTraits(.isHeader)
                DeskDivider()
                Text("JUCE 9 (GPLv3)")
                Text("Sparkle 2 (MIT)")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.surface, in: RoundedRectangle(cornerRadius: Desk.Radius.card))
        }
        .padding(22)
        .frame(width: 420, height: 310)
        .background(Desk.canvas)
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(Desk.text)
        .tint(Desk.blue)
    }
}
