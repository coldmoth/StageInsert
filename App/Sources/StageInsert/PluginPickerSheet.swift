import SwiftUI

struct PluginPickerSheet: View {
    @ObservedObject var engine: EngineController
    let address: SlotAddress?
    var onDismiss: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var format = "All"
    @State private var selection: Plugin.ID?
    @State private var selectedTab: Tab = .plugins

    private enum Tab {
        case plugins
        case loadLog
    }

    private var showsLoadLog: Bool { address == nil && selectedTab == .loadLog }

    private var formatFiltered: [Plugin] {
        format == "All" ? engine.plugins : engine.plugins.filter { $0.format == format }
    }

    private var matches: [Plugin] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return formatFiltered }
        let scored: [(plugin: Plugin, score: Int)] = formatFiltered.compactMap { plugin in
            guard let score = PluginFuzzyMatcher.score(query: query, name: plugin.name,
                                                       manufacturer: plugin.manufacturer, format: plugin.format)
            else { return nil }
            return (plugin, score)
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.plugin.name.localizedStandardCompare(rhs.plugin.name) == .orderedAscending
        }.map(\.plugin)
    }

    private var countSummary: String {
        let total = engine.plugins.count
        let shown = matches.count
        var parts = shown == total ? "\(total) plugins" : "\(shown) of \(total) plugins"
        if engine.blacklistedCount > 0 {
            parts += " · \(engine.blacklistedCount) skipped"
        }
        return parts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(address != nil ? "Add Plugin" : "Plugins & Scanner")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !showsLoadLog {
                    Text(countSummary)
                        .font(Desk.number.monospacedDigit())
                        .foregroundStyle(Desk.secondary)
                }
                if address == nil {
                    Picker("View", selection: $selectedTab) {
                        Text("Plugins").tag(Tab.plugins)
                        Text(engine.loadDiagnostics.isEmpty ? "Load Log" : "Load Log (\(engine.loadDiagnostics.count))")
                            .monospacedDigit()
                            .tag(Tab.loadLog)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Button("Close", action: close)
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .keyboardShortcut(.cancelAction)
                    .help(engine.scanning ? "Close window — scanning continues in the background" : "Close window")
            }
            if showsLoadLog {
                PluginLoadDiagnosticsView(engine: engine)
            } else {
                pluginContent
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(12)
        .frame(width: 640, height: 460)
        .background(Desk.surface)
        .defaultFocus($searchFocused, true)
        .onAppear {
            if address == nil { engine.refreshLoadDiagnostics() }
            selectFirstMatchIfNeeded()
        }
        .onChange(of: search) { selectFirstMatchIfNeeded() }
        .onChange(of: format) { selectFirstMatchIfNeeded() }
        .onChange(of: engine.plugins.count) { selectFirstMatchIfNeeded() }
        .engineAlert(engine)
    }

    @ViewBuilder
    private var pluginContent: some View {
        HStack {
            TextField("Search plugins (typo-tolerant)…", text: $search)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Desk.control, in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if searchFocused {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Desk.blue, lineWidth: Desk.hairline)
                            .allowsHitTesting(false)
                    }
                }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
                .onSubmit { if address != nil { addSelection() } }
            Picker("Format", selection: $format) {
                ForEach(["All", "AU", "VST3"], id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        Table(matches, selection: $selection) {
            TableColumn("Plugin") { (plugin: Plugin) in
                cell(plugin.name, plugin: plugin)
            }
            TableColumn("Manufacturer") { (plugin: Plugin) in
                cell(plugin.manufacturer, plugin: plugin)
            }
            TableColumn("Format") { (plugin: Plugin) in
                cell(plugin.format, plugin: plugin)
            }
            .width(62)
        }
        .scrollContentBackground(.hidden)
        .background(Desk.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay {
            if matches.isEmpty {
                Text(engine.scanning ? "Scanning plugins…" : "No matching plugins")
                    .foregroundStyle(Desk.secondary)
                    .allowsHitTesting(false)
            }
        }
        if engine.scanning {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView(value: Double(engine.scanCompleted), total: Double(max(1, engine.scanTotal)))
                        .progressViewStyle(.linear)
                        .tint(Desk.blue)
                    Text("\(engine.scanCompleted)/\(engine.scanTotal)")
                        .font(Desk.number.monospacedDigit())
                        .foregroundStyle(Desk.text)
                        .fixedSize()
                }
                if !engine.scanCurrentItem.isEmpty {
                    Text(engine.scanCurrentItem)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Desk.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        HStack(spacing: 6) {
            if engine.scanning {
                Button("Stop Scan") { engine.stopScan() }
                    .buttonStyle(DeskButton(signal: Desk.red))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .help("Stop scanning now — already scanned plugins are kept")
            } else {
                Button("Scan New") { engine.scan(rescanAll: false) }
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .help("Resume / scan only new plugins not yet cached")
                Button("Full Rescan") { engine.scan(rescanAll: true) }
                    .buttonStyle(DeskButton())
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .help("Clear blacklist and rescan all AU and VST3 plugins from scratch")
                if !engine.scanStatus.isEmpty {
                    Text(engine.scanStatus)
                        .font(Desk.number.monospacedDigit())
                        .foregroundStyle(Desk.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer()
            if address != nil {
                Button("Add") { addSelection() }
                    .buttonStyle(DeskButton(signal: Desk.blue))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!matches.contains { $0.id == selection })
            }
        }
    }

    private func cell(_ text: String, plugin: Plugin) -> some View {
        Text(text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if address != nil { add(plugin) }
            }
    }

    private func selectFirstMatchIfNeeded() {
        let results = matches
        if !results.contains(where: { $0.id == selection }) {
            selection = results.first?.id
        }
    }

    private func addSelection() {
        if let plugin = matches.first(where: { $0.id == selection }) { add(plugin) }
    }

    private func add(_ plugin: Plugin) {
        guard let address else { return }
        engine.loadAsync(plugin, into: address, openEditor: true)
        close()
    }

    private func close() {
        if let onDismiss { onDismiss() } else { dismiss() }
    }
}

enum PluginFuzzyMatcher {
    static func score(query: String, name: String, manufacturer: String, format: String) -> Int? {
        let normQuery = normalize(query)
        let tokens = normQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return 0 }

        let normName = normalize(name)
        let normMaker = normalize(manufacturer)
        let normFormat = normalize(format)
        let compactName = compact(normName)
        let compactMaker = compact(normMaker)
        let compactFull = compactName + compactMaker
        let nameWords = splitWords(normName)
        let makerWords = splitWords(normMaker)

        var total = 0
        for token in tokens {
            let compactToken = compact(token)
            guard let best = scoreToken(token, compactToken: compactToken,
                                        normName: normName, normMaker: normMaker, normFormat: normFormat,
                                        compactName: compactName, compactMaker: compactMaker, compactFull: compactFull,
                                        nameWords: nameWords, makerWords: makerWords) else {
                return nil
            }
            total += best
        }
        // Bonus when the full query is a direct prefix or substring of the plugin name.
        if normName.hasPrefix(normQuery) { total += 40 }
        else if normName.contains(normQuery) { total += 20 }
        return total
    }

    private static func scoreToken(
        _ token: String, compactToken: String,
        normName: String, normMaker: String, normFormat: String,
        compactName: String, compactMaker: String, compactFull: String,
        nameWords: [String], makerWords: [String]
    ) -> Int? {
        if normName.hasPrefix(token) { return 120 }
        if nameWords.contains(where: { $0.hasPrefix(token) }) { return 110 }
        if normName.contains(token) { return 95 }
        if !compactToken.isEmpty && compactName.contains(compactToken) { return 90 }
        if normMaker.hasPrefix(token) || makerWords.contains(where: { $0.hasPrefix(token) }) { return 85 }
        if normMaker.contains(token) || (!compactToken.isEmpty && compactMaker.contains(compactToken)) { return 75 }
        if normFormat == token { return 70 }
        if !compactToken.isEmpty && compactFull.contains(compactToken) { return 68 }

        // Ordered subsequence match (e.g. "pq3" -> "proq3", "176" -> "1176")
        if compactToken.count >= 2 {
            if let gap = subsequenceGap(needle: compactToken, haystack: compactName) {
                return max(48, 66 - gap)
            }
            if let gap = subsequenceGap(needle: compactToken, haystack: compactFull) {
                return max(40, 56 - gap)
            }
        }

        // Typo-tolerant Damerau-Levenshtein match on words and compact tokens
        let qChars = Array(compactToken.isEmpty ? token : compactToken)
        guard qChars.count >= 3 else { return nil }
        let maxDist = qChars.count >= 5 ? 2 : 1

        var bestDist = Int.max
        var inName = false
        for word in nameWords {
            let wChars = Array(word)
            let d = minEditDistance(qChars, wChars, maxDist: maxDist)
            if d < bestDist { bestDist = d; inName = true }
            if bestDist == 1 && inName { break }
        }
        if bestDist > 1 {
            let cChars = Array(compactName)
            let d = minEditDistance(qChars, cChars, maxDist: maxDist)
            if d < bestDist { bestDist = d; inName = true }
        }
        if bestDist > 1 {
            for word in makerWords {
                let wChars = Array(word)
                let d = minEditDistance(qChars, wChars, maxDist: maxDist)
                if d < bestDist { bestDist = d; inName = false }
            }
        }
        guard bestDist <= maxDist else { return nil }
        let base = inName ? 44 : 34
        return base - bestDist * 8
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func compact(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func splitWords(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func subsequenceGap(needle: String, haystack: String) -> Int? {
        var nIdx = needle.startIndex
        var hIdx = haystack.startIndex
        var firstMatch: String.Index?
        var lastMatch: String.Index?
        while nIdx < needle.endIndex && hIdx < haystack.endIndex {
            if needle[nIdx] == haystack[hIdx] {
                if firstMatch == nil { firstMatch = hIdx }
                lastMatch = hIdx
                nIdx = needle.index(after: nIdx)
            }
            hIdx = haystack.index(after: hIdx)
        }
        guard nIdx == needle.endIndex, let firstMatch, let lastMatch else { return nil }
        let span = haystack.distance(from: firstMatch, to: lastMatch) + 1
        return max(0, span - needle.count)
    }

    /// Computes Damerau-Levenshtein distance against the whole word or its matching-length prefix.
    private static func minEditDistance(_ a: [Character], _ b: [Character], maxDist: Int) -> Int {
        guard !b.isEmpty else { return Int.max }
        var best = Int.max
        if abs(a.count - b.count) <= maxDist {
            best = min(best, damerauLevenshtein(a, b, limit: maxDist))
        }
        if b.count > a.count {
            let prefixLen = min(b.count, a.count + maxDist)
            let d1 = damerauLevenshtein(a, Array(b.prefix(a.count)), limit: maxDist)
            best = min(best, d1)
            if prefixLen > a.count {
                let d2 = damerauLevenshtein(a, Array(b.prefix(prefixLen)), limit: maxDist)
                best = min(best, d2)
            }
        }
        return best
    }

    private static func damerauLevenshtein(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        let m = a.count, n = b.count
        if abs(m - n) > limit { return limit + 1 }
        if m == 0 { return n }
        if n == 0 { return m }

        var d = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { d[i][0] = i }
        for j in 0...n { d[0][j] = j }

        for i in 1...m {
            var rowMin = Int.max
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    value = min(value, d[i - 2][j - 2] + 1)
                }
                d[i][j] = value
                if value < rowMin { rowMin = value }
            }
            if rowMin > limit { return limit + 1 }
        }
        return d[m][n]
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
