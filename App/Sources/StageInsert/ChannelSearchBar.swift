import AppKit
import SwiftUI

@MainActor
final class ChannelSearchState: ObservableObject {
    @Published var isPresented = false
    @Published var query = ""
    @Published private(set) var orderedMatches: [Int32] = []
    @Published private(set) var matchedIDs: Set<Int32> = []
    @Published private(set) var currentIndex = 0
    @Published var focusToken = 0

    var activeMatchID: Int32? {
        guard isFilteringVisuals, orderedMatches.indices.contains(currentIndex) else { return nil }
        return orderedMatches[currentIndex]
    }

    var isFilteringVisuals: Bool {
        isPresented && !trimmedQuery.isEmpty
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func open() {
        isPresented = true
        focusToken &+= 1
    }

    func close() {
        isPresented = false
        query = ""
        updateMatches([])
    }

    func recompute(chains: [Chain]) {
        let term = trimmedQuery
        guard !term.isEmpty else {
            updateMatches([])
            return
        }

        let inserts = chains.filter { !$0.isBus }
        let buses = chains.filter { $0.isBus }
        let insertMatches = inserts.enumerated().compactMap { index, chain in
            matchingID(for: chain, number: index + 1, term: term)
        }
        let busMatches = buses.enumerated().compactMap { index, chain in
            matchingID(for: chain, number: index + 1, term: term)
        }
        updateMatches(insertMatches + busMatches)
    }

    func nextMatch() -> Int32? {
        moveMatch(by: 1)
    }

    func previousMatch() -> Int32? {
        moveMatch(by: -1)
    }

    private func matchingID(for chain: Chain, number: Int, term: String) -> Int32? {
        let displayNumbers = chain.isBus ? ["b\(number)", "bus \(number)"] : ["\(number)"]
        if displayNumbers.contains(term.lowercased()) || chain.name.localizedCaseInsensitiveContains(term) {
            return chain.id
        }
        if chain.slots.compactMap({ $0 }).contains(where: {
            $0.name.localizedCaseInsensitiveContains(term) || $0.pluginIdentifier.localizedCaseInsensitiveContains(term)
        }) {
            return chain.id
        }
        return chain.missingSlots.values.contains {
            $0.pluginName.localizedCaseInsensitiveContains(term)
        } ? chain.id : nil
    }

    private func updateMatches(_ matches: [Int32]) {
        let previousID = activeMatchID
        orderedMatches = matches
        matchedIDs = Set(matches)
        currentIndex = previousID.flatMap { matches.firstIndex(of: $0) } ?? 0
    }

    private func moveMatch(by offset: Int) -> Int32? {
        guard activeMatchID != nil else { return nil }
        let count = orderedMatches.count
        currentIndex = (currentIndex + offset + count) % count
        return activeMatchID
    }
}

@MainActor
struct ChannelSearchBar: View {
    @ObservedObject var search: ChannelSearchState
    let chains: [Chain]
    let onJump: (Int32) -> Void
    @FocusState private var queryFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Desk.secondary)
                .accessibilityHidden(true)
            queryField
            if !search.query.isEmpty {
                DeskRemoveButton(size: 24, title: "Clear Search") {
                    search.query = ""
                    queryFocused = true
                }
            }
            if search.isFilteringVisuals {
                matchCounter
            }
            matchButton("Previous Match", symbol: "chevron.up") { search.previousMatch() }
            matchButton("Next Match", symbol: "chevron.down") { search.nextMatch() }
            Text("Enter · Esc")
                .font(.system(size: 11))
                .foregroundStyle(Desk.muted)
                .fixedSize()
            DeskRemoveButton(size: 24, title: "Close Channel Search", action: search.close)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Desk.surface)
        .overlay(alignment: .bottom) {
            DeskDivider().allowsHitTesting(false)
        }
        .defaultFocus($queryFocused, true)
        .onAppear { focusQuery() }
        .onChange(of: search.focusToken) { focusQuery() }
        .onChange(of: queryFocused) {
            if queryFocused { selectQueryText() }
        }
        .onChange(of: search.query) {
            search.recompute(chains: chains)
            jump(to: search.activeMatchID)
        }
    }

    private var queryField: some View {
        TextField("Jump to channel, bus, or plugin…", text: $search.query)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Desk.text)
            .focused($queryFocused)
            .onKeyPress(keys: [.return, .downArrow, .upArrow, .escape]) { press in
                switch press.key {
                case .escape:
                    search.close()
                case .upArrow:
                    jump(to: search.previousMatch())
                case .downArrow:
                    jump(to: search.nextMatch())
                default:
                    jump(to: press.modifiers.contains(.shift) ? search.previousMatch() : search.nextMatch())
                }
                return .handled
            }
    }

    private var matchCounter: some View {
        let count = search.orderedMatches.count
        return Text(count == 0 ? "0 matches" : "\(search.currentIndex + 1) / \(count)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(count == 0 ? Desk.amber : Desk.secondary)
            .fixedSize()
    }

    private func matchButton(_ title: String, symbol: String, move: @escaping () -> Int32?) -> some View {
        Button {
            jump(to: move())
        } label: {
            Image(systemName: symbol)
                .frame(width: 10)
        }
        .buttonStyle(DeskButton())
        .disabled(search.activeMatchID == nil)
        .opacity(search.activeMatchID == nil ? 0.45 : 1)
        .accessibilityLabel(title)
        .help(title)
    }

    private func jump(to id: Int32?) {
        if let id { onJump(id) }
    }

    private func focusQuery() {
        if queryFocused {
            selectQueryText()
        } else {
            queryFocused = true
        }
    }

    private func selectQueryText() {
        // Wait for SwiftUI to install the AppKit field editor after a focus change.
        DispatchQueue.main.async {
            guard queryFocused, search.isPresented,
                  let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                  editor.isFieldEditor else { return }
            editor.selectAll(nil)
        }
    }
}
