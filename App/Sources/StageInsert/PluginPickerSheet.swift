import SwiftUI

struct PluginPickerSheet: View {
    let engine: EngineController
    let address: SlotAddress?
    let onDismiss: (() -> Void)?
    @ObservedObject private var catalog: PluginCatalogState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @FocusState private var browserFocused: Bool
    @AppStorage(AppPreferenceKeys.pluginPickerGroupMode) private var groupMode: PluginGroupMode = .all
    @State private var search = ""
    @State private var format = "All"
    @State private var selection: PluginRowID?
    @State private var favoritesExpanded = true
    @State private var expandedGroups: Set<String> = []
    @State private var collapsedSearchGroups: Set<String> = []
    @State private var selectedTab: Tab = .plugins
    @State private var results: (favorites: [Plugin], groups: [PluginGroup]) = ([], [])
    @State private var alertError: String?

    init(engine: EngineController, address: SlotAddress?, onDismiss: (() -> Void)? = nil) {
        self.engine = engine
        self.address = address
        self.onDismiss = onDismiss
        _catalog = ObservedObject(wrappedValue: engine.pluginCatalog)
    }

    private enum Tab {
        case plugins
        case loadLog
    }

    private struct PluginRowID: Hashable {
        let section: String
        let pluginID: Plugin.ID
    }

    private let favoritesSection = "favorites"

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var showsLoadLog: Bool { address == nil && selectedTab == .loadLog }

    private var countSummary: String {
        let total = catalog.plugins.count
        let groupedCount = results.groups.reduce(0) { $0 + $1.plugins.count }
        let shown = groupedCount + (groupMode == .all ? results.favorites.count : 0)
        var parts = shown == total ? "\(total) plugins" : "\(shown) of \(total) plugins"
        if catalog.blacklistedCount > 0 {
            parts += " · \(catalog.blacklistedCount) skipped"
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
                        Text(catalog.loadDiagnosticsCount == 0 ? "Load Log" : "Load Log (\(catalog.loadDiagnosticsCount))")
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
                    .help(catalog.scanning ? "Close window — scanning continues in the background" : "Close window")
            }
            if showsLoadLog {
                PluginLoadDiagnosticsView(engine: engine)
            } else {
                browserToolbar
                pluginBrowser
                if catalog.scanning { scanProgress }
                footer
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(12)
        .frame(width: 680, height: 500)
        .background(Desk.surface)
        .defaultFocus($searchFocused, true)
        .onAppear {
            if address == nil { engine.refreshLoadDiagnostics() }
            rebuildDisplayedPlugins()
        }
        .onChange(of: search) {
            collapsedSearchGroups.removeAll()
            rebuildDisplayedPlugins()
        }
        .onChange(of: groupMode) { rebuildDisplayedPlugins() }
        .onChange(of: catalog.categoryOverrides) { rebuildDisplayedPlugins() }
        .onChange(of: format) { rebuildDisplayedPlugins() }
        .onChange(of: catalog.plugins) { rebuildDisplayedPlugins() }
        .onChange(of: catalog.favoriteIDs) { rebuildDisplayedPlugins() }
        .onReceive(engine.$error.removeDuplicates()) { alertError = $0 }
        .alert("StageInsert", isPresented: Binding(
            get: { alertError != nil },
            set: { if !$0 { engine.error = nil } }
        )) {
            Button("OK") { engine.error = nil }
        } message: {
            Text(alertError ?? "")
        }
    }

    private var browserToolbar: some View {
        HStack(spacing: 8) {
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
                .onKeyPress(keys: [.upArrow, .downArrow, .escape], phases: [.down, .repeat]) {
                    handleBrowserKey($0)
                }
                .onSubmit { if address != nil { addSelection() } }
            Picker("Group By", selection: $groupMode) {
                ForEach(PluginGroupMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .help("Group plugins by vendor or type")
            Picker("Format", selection: $format) {
                ForEach(["All", "AU", "VST3"], id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private var pluginBrowser: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !results.favorites.isEmpty {
                        sectionHeader("FAVORITES", count: results.favorites.count,
                                      expanded: favoritesExpanded, favorite: true) {
                            favoritesExpanded.toggle()
                            selectVisibleRowIfNeeded()
                        }
                        if favoritesExpanded {
                            pluginRows(results.favorites, section: favoritesSection)
                        }
                        if !results.groups.isEmpty {
                            Desk.border.frame(height: Desk.hairline)
                                .padding(.vertical, 6)
                        }
                    }
                    ForEach(results.groups) { group in
                        if groupMode == .all {
                            sectionHeader(group.title, count: group.plugins.count)
                        } else {
                            sectionHeader(group.title, count: group.plugins.count,
                                          expanded: isExpanded(group)) {
                                toggleGroup(group)
                            }
                        }
                        if isExpanded(group) {
                            pluginRows(group.plugins, section: group.id)
                        }
                    }
                }
            }
            .focusable()
            .focused($browserFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: [.down, .repeat]) {
                handleBrowserKey($0)
            }
            .onChange(of: selection) {
                if let selection { proxy.scrollTo(selection) }
            }
        }
        .background(Desk.canvas)
        .clipShape(RoundedRectangle(cornerRadius: Desk.Radius.card))
        .overlay {
            if results.favorites.isEmpty && results.groups.isEmpty {
                Text(catalog.scanning ? "Scanning plugins…" : "No matching plugins")
                    .foregroundStyle(Desk.secondary)
                    .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if groupMode != .all && !results.groups.isEmpty {
                HStack(spacing: 10) {
                    Spacer()
                    Button("Expand All") { setAllGroups(expanded: true) }
                        .disabled(results.groups.allSatisfy(isExpanded))
                    Button("Collapse All") { setAllGroups(expanded: false) }
                        .disabled(!results.groups.contains(where: isExpanded))
                }
                .buttonStyle(.plain)
                .font(Desk.label)
                .foregroundStyle(Desk.secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
            }
        }
    }

    private func sectionHeader(
        _ title: String, count: Int, expanded: Bool? = nil, favorite: Bool = false,
        action: (() -> Void)? = nil
    ) -> some View {
        let label = HStack(spacing: 7) {
            if let expanded {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Desk.secondary)
                    .frame(width: 10)
            }
            if favorite {
                Image(systemName: "star.fill")
                    .foregroundStyle(Desk.amber)
            }
            Text(title)
                .lineLimit(1)
            Text(count.formatted())
                .font(Desk.number.monospacedDigit())
                .foregroundStyle(Desk.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Desk.bay, in: RoundedRectangle(cornerRadius: 3))
            Spacer(minLength: 0)
        }
        .font(Desk.label)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(favorite ? Desk.control : Desk.surface)
        .overlay(alignment: .bottom) {
            Desk.border.frame(height: Desk.hairline)
        }
        .contentShape(Rectangle())

        return Group {
            if let action {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded == true ? "Expanded" : "Collapsed")
            } else {
                label.accessibilityAddTraits(.isHeader)
            }
        }
    }

    private func pluginRows(_ plugins: [Plugin], section: String) -> some View {
        ForEach(plugins) { plugin in
            let row = PluginRowID(section: section, pluginID: plugin.id)
            pluginRow(plugin, id: row)
                .id(row)
        }
    }

    private func pluginRow(_ plugin: Plugin, id: PluginRowID) -> some View {
        let favorite = catalog.isFavorite(plugin.id)
        let category = catalog.category(for: plugin)
        let selected = selection == id

        return HStack(spacing: 0) {
            Button {
                catalog.toggleFavorite(plugin.id)
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(favorite ? Desk.amber : Desk.muted)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(favoriteActionTitle(isFavorite: favorite))
            .accessibilityLabel(favoriteActionTitle(isFavorite: favorite))

            HStack(spacing: 8) {
                Text(plugin.name)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Desk.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(plugin.manufacturer)
                    .frame(width: 130, alignment: .leading)
                Text(category.rawValue)
                    .frame(width: 112, alignment: .leading)
                Text(plugin.format)
                    .font(Desk.number.monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            }
            .foregroundStyle(Desk.secondary)
            .lineLimit(1)
            .padding(.trailing, 10)
            .frame(height: 26)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                select(id)
                if address != nil { add(plugin) }
            }
            .onTapGesture { select(id) }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { select(id) }
        }
        .background(selected ? Desk.active : Desk.canvas)
        .overlay(alignment: .leading) {
            if selected { Desk.blue.frame(width: 2).allowsHitTesting(false) }
        }
        .help(plugin.name)
        .contextMenu { rowMenu(plugin, category: category, favorite: favorite) }
    }

    @ViewBuilder
    private func rowMenu(_ plugin: Plugin, category: PluginCategory, favorite: Bool) -> some View {
        if address != nil {
            Button("Add Plugin") { add(plugin) }
        }
        Button(favoriteActionTitle(isFavorite: favorite)) { catalog.toggleFavorite(plugin.id) }
        Menu("Set Category") {
            ForEach(PluginCategory.allCases) { option in
                Button {
                    catalog.setCategoryOverride(option, for: plugin.id)
                } label: {
                    if option == category { Label(option.rawValue, systemImage: "checkmark") }
                    else { Text(option.rawValue) }
                }
            }
            Divider()
            let detected = PluginCategoryClassifier.classify(plugin: plugin)
            Button("Auto (\(detected.rawValue))") { catalog.setCategoryOverride(nil, for: plugin.id) }
                .disabled(!catalog.hasCategoryOverride(for: plugin.id))
        }
    }

    private var scanProgress: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProgressView(value: Double(catalog.scanCompleted), total: Double(max(1, catalog.scanTotal)))
                    .progressViewStyle(.linear)
                    .tint(Desk.blue)
                Text("\(catalog.scanCompleted)/\(catalog.scanTotal)")
                    .font(Desk.number.monospacedDigit())
                    .foregroundStyle(Desk.text)
                    .fixedSize()
            }
            if !catalog.scanCurrentItem.isEmpty {
                Text(catalog.scanCurrentItem)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Desk.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if catalog.scanning {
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
                if !catalog.scanStatus.isEmpty {
                    Text(catalog.scanStatus)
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
                    .disabled(selection == nil)
            }
        }
    }

    private func favoriteActionTitle(isFavorite: Bool) -> String {
        isFavorite ? "Remove from Favorites" : "Add to Favorites"
    }

    private func rebuildDisplayedPlugins() {
        results = catalog.groupedPlugins(query: search, format: format, mode: groupMode)
        selectVisibleRowIfNeeded()
    }

    private func isExpanded(_ group: PluginGroup) -> Bool {
        group.id == "all" || (isSearching ? !collapsedSearchGroups.contains(group.id) : expandedGroups.contains(group.id))
    }

    private func toggleGroup(_ group: PluginGroup) {
        if isSearching {
            if !collapsedSearchGroups.insert(group.id).inserted { collapsedSearchGroups.remove(group.id) }
        } else {
            if !expandedGroups.insert(group.id).inserted { expandedGroups.remove(group.id) }
        }
        selectVisibleRowIfNeeded()
    }

    private func setAllGroups(expanded: Bool) {
        let ids = results.groups.map(\.id)
        if isSearching {
            collapsedSearchGroups = expanded ? [] : Set(ids)
        } else if expanded {
            expandedGroups.formUnion(ids)
        } else {
            expandedGroups.subtract(ids)
        }
        selectVisibleRowIfNeeded()
    }

    private var visibleRows: [PluginRowID] {
        var rows = favoritesExpanded ? results.favorites.map {
            PluginRowID(section: favoritesSection, pluginID: $0.id)
        } : []
        for group in results.groups where isExpanded(group) {
            rows.append(contentsOf: group.plugins.map { PluginRowID(section: group.id, pluginID: $0.id) })
        }
        return rows
    }

    private func selectVisibleRowIfNeeded() {
        let rows = visibleRows
        if let selection, rows.contains(selection) { return }
        let pluginID = selection?.pluginID
        selection = rows.first(where: { $0.pluginID == pluginID }) ?? rows.first
    }

    private func select(_ row: PluginRowID) {
        selection = row
        browserFocused = true
    }

    private func handleBrowserKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape:
            close()
        case .return:
            guard address != nil else { return .ignored }
            if press.phase == .down { addSelection() }
        case .upArrow, .downArrow:
            let rows = visibleRows
            guard !rows.isEmpty else { return .handled }
            let direction = press.key == .upArrow ? -1 : 1
            if let selection, let index = rows.firstIndex(of: selection) {
                self.selection = rows[min(max(index + direction, 0), rows.count - 1)]
            } else {
                selection = direction < 0 ? rows.last : rows.first
            }
        default:
            return .ignored
        }
        return .handled
    }

    private func addSelection() {
        guard let selection else { return }
        let plugins = selection.section == favoritesSection ? results.favorites
            : results.groups.first(where: { $0.id == selection.section })?.plugins ?? []
        if let plugin = plugins.first(where: { $0.id == selection.pluginID }) { add(plugin) }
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
    static func score(query: String, name: String, manufacturer: String, format: String, category: String) -> Int? {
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
        let categoryWords = splitWords(normalize(category))

        var total = 0
        for token in tokens {
            let compactToken = compact(token)
            guard let best = scoreToken(token, compactToken: compactToken,
                                        normName: normName, normMaker: normMaker, normFormat: normFormat,
                                        compactName: compactName, compactMaker: compactMaker, compactFull: compactFull,
                                        nameWords: nameWords, makerWords: makerWords, categoryWords: categoryWords) else {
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
        nameWords: [String], makerWords: [String], categoryWords: [String]
    ) -> Int? {
        if normName.hasPrefix(token) { return 120 }
        if nameWords.contains(where: { $0.hasPrefix(token) }) { return 110 }
        if normName.contains(token) { return 95 }
        if !compactToken.isEmpty && compactName.contains(compactToken) { return 90 }
        if normMaker.hasPrefix(token) || makerWords.contains(where: { $0.hasPrefix(token) }) { return 85 }
        if normMaker.contains(token) || (!compactToken.isEmpty && compactMaker.contains(compactToken)) { return 75 }
        if normFormat == token { return 70 }
        if !compactToken.isEmpty && compactFull.contains(compactToken) { return 68 }

        if categoryWords.contains(token) { return 64 }
        if token.count >= 2 && categoryWords.contains(where: { $0.hasPrefix(token) }) { return 58 }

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
