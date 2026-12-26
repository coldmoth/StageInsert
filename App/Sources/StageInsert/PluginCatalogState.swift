import Combine
import Foundation

@MainActor
final class PluginCatalogState: ObservableObject {
    @Published var plugins: [Plugin] = []
    @Published private(set) var favoriteIDs = Set(
        UserDefaults.standard.stringArray(forKey: AppPreferenceKeys.favoritePluginIDs) ?? []
    )
    @Published var scanning = false
    @Published var scanCompleted = 0
    @Published var scanTotal = 0
    @Published var scanCurrentItem = ""
    @Published var scanStatus = ""
    @Published var blacklistedCount: Int32 = 0
    @Published var loadDiagnosticsCount = 0

    func isFavorite(_ id: String) -> Bool {
        favoriteIDs.contains(id)
    }

    func toggleFavorite(_ id: String) {
        if favoriteIDs.contains(id) {
            favoriteIDs.remove(id)
        } else {
            favoriteIDs.insert(id)
        }
        UserDefaults.standard.set(favoriteIDs.sorted(), forKey: AppPreferenceKeys.favoritePluginIDs)
    }

    static func filteredAndSorted(
        plugins: [Plugin], query: String, format: String, favoriteIDs: Set<String>
    ) -> [Plugin] {
        let filtered = format == "All" ? plugins : plugins.filter { $0.format == format }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)

        func favoriteThenName(_ lhs: Plugin, _ rhs: Plugin) -> Bool {
            let lhsFavorite = favoriteIDs.contains(lhs.id)
            let rhsFavorite = favoriteIDs.contains(rhs.id)
            if lhsFavorite != rhsFavorite { return lhsFavorite }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id < rhs.id
        }

        guard !query.isEmpty else { return filtered.sorted(by: favoriteThenName) }
        let scored: [(plugin: Plugin, score: Int)] = filtered.compactMap { plugin in
            guard let score = PluginFuzzyMatcher.score(
                query: query, name: plugin.name, manufacturer: plugin.manufacturer, format: plugin.format
            ) else { return nil }
            let favoriteBonus = favoriteIDs.contains(plugin.id) ? 15 : 0
            return (plugin, score + favoriteBonus)
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return favoriteThenName(lhs.plugin, rhs.plugin)
        }.map(\.plugin)
    }
}
