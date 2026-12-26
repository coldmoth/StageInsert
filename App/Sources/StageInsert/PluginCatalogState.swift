import Combine
import Foundation

enum PluginGroupMode: String, CaseIterable, Identifiable {
    case all = "All"
    case vendor = "Vendor"
    case type = "Type"

    var id: Self { self }
}

enum PluginCategory: String, CaseIterable, Identifiable {
    case eq = "EQ"
    case dynamics = "Dynamics"
    case reverb = "Reverb"
    case delay = "Delay"
    case modulation = "Modulation"
    case saturation = "Saturation"
    case filter = "Filter"
    case pitch = "Pitch"
    case channelStrip = "Channel Strip"
    case spatial = "Spatial"
    case metering = "Metering & Utility"
    case other = "Other"

    var id: Self { self }

    var searchTerms: String {
        switch self {
        case .dynamics: return rawValue + " compressor limiter gate de-esser"
        case .saturation: return rawValue + " distortion"
        default: return rawValue
        }
    }
}

enum PluginCategoryClassifier {
    private static let metadataCategories: [String: PluginCategory] = [
        "eq": .eq, "equalizer": .eq, "equalization": .eq,
        "dynamics": .dynamics, "compressor": .dynamics, "limiter": .dynamics,
        "reverb": .reverb, "delay": .delay, "modulation": .modulation,
        "chorus": .modulation, "flanger": .modulation, "phaser": .modulation,
        "distortion": .saturation, "saturation": .saturation, "filter": .filter,
        "pitch shift": .pitch, "pitch shifter": .pitch, "pitch": .pitch,
        "channel strip": .channelStrip, "spatial": .spatial, "surround": .spatial,
        "analyzer": .metering, "analyser": .metering, "metering": .metering,
        "restoration": .metering, "mastering": .metering, "tools": .metering, "utility": .metering,
    ]

    // Specific product names and effect types precede broader terms such as "tape" and "stereo".
    // A trailing asterisk allows variants of a word while preserving its leading word boundary.
    private static let nameRules: [(PluginCategory, [String])] = [
        (.dynamics, ["g master", "ssl comp", "buss comp", "bus comp"]),
        (.channelStrip, ["channel strip", "scheps omni", "ssl e", "ssl g", "ssl 4000", "ssl 9000",
                         "console", "amek", "lindell", "api vision", "preamp", "pre 1973", "v76"]),
        (.delay, ["delay", "sampledelay", "echo*", "timeless*", "repeater", "slap*", "dub", "valhalladelay",
                  "super tap", "supertap"]),
        (.reverb, ["verb", "reverb*", "room", "hall", "plate*", "chamber*", "spring", "shimmer",
                   "vintageverb", "valhallaroom", "supermassive", "seventh heaven", "altiverb",
                   "rverb", "lexicon", "neoverb", "pro r", "raumm", "raum", "blackhole"]),
        (.eq, ["eq", "pro q", "pro q2", "pro q3", "pro q4", "pultec", "eqp*", "meq*", "1073", "f6", "q10",
               "q clone", "kirchhoff", "nova", "maag", "bax*", "gullfoss", "soothe*", "graphic*",
               "parametric*", "shelv*", "nbandeq", "highshelffilter", "lowshelffilter"]),
        (.dynamics, ["comp*", "limiter*", "pro c", "pro c2", "pro l", "pro l2", "pro mb", "pro g",
                     "pro ds", "la 2a", "la2a", "la 3a", "1176*", "cla 2a", "cla 76", "cla 3a", "distressor",
                     "arousor", "gate", "expander", "deess*", "de ess*", "sibilance", "transient",
                     "smack", "maximizer", "ozone", "l1", "l2", "l3", "rvox", "mv2", "c1", "c4", "c6",
                     "rcomp", "dbx", "160", "2500", "fairchild", "puigchild", "dyn*", "leveler",
                     "rider", "presswerk", "kotelnikov", "molot", "peaklimiter", "multibandcompressor"]),
        (.filter, ["filter*", "volcano", "simplon", "wah", "autofilter", "high pass", "highpass",
                   "low pass", "lowpass", "band pass", "bandpass"]),
        (.pitch, ["pitch", "tune", "autotune*", "auto tune*", "melodyne", "meta tune", "metatune",
                  "alterboy", "harmoniz*", "octaver", "formant", "shifter", "transpose", "vocalign"]),
        (.modulation, ["chorus", "flang*", "phaser", "tremolo", "vibrato", "rotary", "leslie",
                       "dimension", "microshift", "doubler", "ensemble", "auto pan", "autopan",
                       "panman", "mod"]),
        (.metering, ["meter*", "analyz*", "analys*", "span", "loudness", "lufs", "insight*", "youlean",
                     "levels", "spectrum", "oscilloscope", "tuner", "gain", "trim", "utility", "phase",
                     "align", "inphase", "polarity", "mono", "denoise", "de noise", "declick", "hum",
                     "rx", "ns1", "wns", "x noise", "z noise", "clarity"]),
        (.saturation, ["sat", "saturat*", "dist", "distort*", "drive", "overdrive", "fuzz", "tube", "tape",
                       "decapitator", "saturn", "black box", "hg 2*", "radiator", "devil loc", "j37",
                       "vtm", "thermal", "trash", "exciter", "vitamin", "warm", "clip*", "crusher",
                       "bitcrush*", "lo fi", "lofi", "amp", "cab", "guitar rig", "amplitube", "sansamp"]),
        (.spatial, ["imager", "stereo", "width", "wider", "mid side", "m s", "panner", "pan", "spatial",
                    "binaural", "surround", "s1", "center", "haas", "direction mixer"]),
        (.channelStrip, ["channel", "strip", "neve"]),
    ]

    static func classify(plugin: Plugin) -> PluginCategory {
        for tag in plugin.category.split(separator: "|") {
            if let category = metadataCategories[normalize(String(tag))] { return category }
        }

        var normalizedName = normalize(plugin.name)
        if plugin.format == "AU", normalize(plugin.manufacturer) == "apple", normalizedName.hasPrefix("au") {
            normalizedName.removeFirst(2)
        }
        let name = " " + normalizedName + " "
        for (category, patterns) in nameRules {
            if patterns.contains(where: { matches($0, in: name) }) { return category }
        }
        return .other
    }

    private static func matches(_ pattern: String, in name: String) -> Bool {
        if pattern.hasSuffix("*") { return name.contains(" " + pattern.dropLast()) }
        return name.contains(" " + pattern + " ")
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}

struct PluginGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let plugins: [Plugin]
}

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

    @Published private(set) var categoryOverrides: [String: PluginCategory] =
        (UserDefaults.standard.dictionary(forKey: AppPreferenceKeys.pluginCategoryOverrides) ?? [:])
            .compactMapValues { ($0 as? String).flatMap(PluginCategory.init(rawValue:)) }

    func category(for plugin: Plugin) -> PluginCategory {
        categoryOverrides[plugin.id] ?? PluginCategoryClassifier.classify(plugin: plugin)
    }

    func hasCategoryOverride(for id: String) -> Bool {
        categoryOverrides[id] != nil
    }

    func setCategoryOverride(_ category: PluginCategory?, for id: String) {
        categoryOverrides[id] = category
        UserDefaults.standard.set(
            categoryOverrides.mapValues(\.rawValue), forKey: AppPreferenceKeys.pluginCategoryOverrides
        )
    }

    func groupedPlugins(query: String, format: String, mode: PluginGroupMode) -> (favorites: [Plugin], groups: [PluginGroup]) {
        let matches = filteredAndSorted(query: query, format: format)
        let favorites = matches.filter { isFavorite($0.id) }

        switch mode {
        case .all:
            let remaining = matches.filter { !isFavorite($0.id) }
            let groups = remaining.isEmpty ? [] : [PluginGroup(id: "all", title: "ALL PLUGINS", plugins: remaining)]
            return (favorites, groups)
        case .vendor:
            let byVendor = Dictionary(grouping: matches) { plugin in
                let vendor = plugin.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
                return vendor.isEmpty ? "Unknown" : vendor
            }
            let groups = byVendor.map { PluginGroup(id: "vendor:" + $0.key, title: $0.key, plugins: $0.value) }
                .sorted { lhs, rhs in
                    let order = lhs.title.localizedStandardCompare(rhs.title)
                    return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
                }
            return (favorites, groups)
        case .type:
            let byType = Dictionary(grouping: matches, by: category(for:))
            let groups = PluginCategory.allCases.compactMap { category in
                byType[category].map { PluginGroup(id: "type:" + category.rawValue, title: category.rawValue, plugins: $0) }
            }
            return (favorites, groups)
        }
    }

    private func filteredAndSorted(query: String, format: String) -> [Plugin] {
        let filtered = format == "All" ? plugins : plugins.filter { $0.format == format }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)

        func byName(_ lhs: Plugin, _ rhs: Plugin) -> Bool {
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id < rhs.id
        }

        guard !query.isEmpty else { return filtered.sorted(by: byName) }
        let scored: [(plugin: Plugin, score: Int)] = filtered.compactMap { plugin in
            PluginFuzzyMatcher.score(
                query: query, name: plugin.name, manufacturer: plugin.manufacturer,
                format: plugin.format, category: category(for: plugin).searchTerms
            ).map { (plugin, $0) }
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return byName(lhs.plugin, rhs.plugin)
        }.map(\.plugin)
    }
}
