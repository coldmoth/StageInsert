import Foundation

enum AppPreferenceKeys {
    static let startupDeviceBehavior = "StageInsert.startupDeviceBehavior"
    static let lastInputDevice = "StageInsert.lastInputDevice"
    static let lastOutputDevice = "StageInsert.lastOutputDevice"
    static let lastSampleRate = "StageInsert.lastSampleRate"
    static let lastBufferSize = "StageInsert.lastBufferSize"
    static let defaultNewChainStereo = "StageInsert.defaultNewChainStereo"
    static let scanIncludeAU = "StageInsert.scanIncludeAU"
    static let scanIncludeVST3 = "StageInsert.scanIncludeVST3"
    static let scanTimeoutProfile = "StageInsert.scanTimeoutProfile"
    static let favoritePluginIDs = "StageInsert.favoritePluginIDs"
    static let pluginCategoryOverrides = "StageInsert.pluginCategoryOverrides"
    static let pluginPickerGroupMode = "StageInsert.pluginPickerGroupMode"
    static let singlePluginWindowMode = "StageInsert.singlePluginWindowMode"
    static let confirmOnDelete = "StageInsert.confirmOnDelete"
    static let autosaveIntervalSeconds = "StageInsert.autosaveIntervalSeconds"
    static let confirmShowModeQuit = "StageInsert.confirmShowModeQuit"
    static let confirmShowModeUnlock = "StageInsert.confirmShowModeUnlock"
    static let showCueSidebar = "StageInsert.showCueSidebar"
    static let showMasterMetersSidebar = "StageInsert.showMasterMetersSidebar"
    static let hasCompletedSetupAssistant = "StageInsert.hasCompletedSetupAssistant"
    static let showProjectHubOnStartup = "StageInsert.showProjectHubOnStartup"
    static let lastProjectLocationPath = "projectHub.lastLocationPath"
}

enum StartupDeviceBehavior: String, CaseIterable {
    case systemDefault
    case rememberLastDevice
}

enum ScanTimeoutProfile: String, CaseIterable {
    case standard
    case extended
    case long

    var timeouts: (au: TimeInterval, vst3: TimeInterval) {
        switch self {
        case .standard: (25, 45)
        case .extended: (60, 90)
        case .long: (120, 180)
        }
    }

    var title: String {
        "\(rawValue.capitalized) \(Int(timeouts.au))s/\(Int(timeouts.vst3))s"
    }
}

enum AutosaveIntervalOption: Int, CaseIterable {
    case off = 0
    case fifteenSeconds = 15
    case thirtySeconds = 30
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300

    var title: String {
        switch self {
        case .off: "Off"
        case .fifteenSeconds, .thirtySeconds, .oneMinute: "\(rawValue)s"
        case .twoMinutes, .fiveMinutes: "\(rawValue / 60)m"
        }
    }
}

enum AppPreferences {
    private static let defaults = UserDefaults.standard

    static var startupDeviceBehavior: StartupDeviceBehavior {
        StartupDeviceBehavior(rawValue: defaults.string(forKey: AppPreferenceKeys.startupDeviceBehavior) ?? "")
            ?? .systemDefault
    }

    static var defaultNewChainStereo: Bool { bool(AppPreferenceKeys.defaultNewChainStereo, default: false) }
    static var scanIncludeAU: Bool { bool(AppPreferenceKeys.scanIncludeAU, default: true) }
    static var scanIncludeVST3: Bool { bool(AppPreferenceKeys.scanIncludeVST3, default: true) }
    static var singlePluginWindowMode: Bool { bool(AppPreferenceKeys.singlePluginWindowMode, default: false) }
    static var confirmOnDelete: Bool { bool(AppPreferenceKeys.confirmOnDelete, default: true) }
    static var confirmShowModeQuit: Bool { bool(AppPreferenceKeys.confirmShowModeQuit, default: true) }
    static var confirmShowModeUnlock: Bool { bool(AppPreferenceKeys.confirmShowModeUnlock, default: false) }
    static var showCueSidebar: Bool { bool(AppPreferenceKeys.showCueSidebar, default: false) }
    static var showProjectHubOnStartup: Bool { bool(AppPreferenceKeys.showProjectHubOnStartup, default: true) }

    static var scanTimeoutProfile: ScanTimeoutProfile {
        ScanTimeoutProfile(rawValue: defaults.string(forKey: AppPreferenceKeys.scanTimeoutProfile) ?? "") ?? .standard
    }

    static var autosaveIntervalSeconds: Int {
        let seconds = defaults.object(forKey: AppPreferenceKeys.autosaveIntervalSeconds) as? Int
        return seconds.flatMap(AutosaveIntervalOption.init(rawValue:))?.rawValue
            ?? AutosaveIntervalOption.thirtySeconds.rawValue
    }

    static var lastDevice: (input: String, output: String, rate: Double, buffer: Int32)? {
        guard let input = defaults.object(forKey: AppPreferenceKeys.lastInputDevice) as? String,
              let output = defaults.object(forKey: AppPreferenceKeys.lastOutputDevice) as? String,
              !input.isEmpty || !output.isEmpty,
              let rate = defaults.object(forKey: AppPreferenceKeys.lastSampleRate) as? Double,
              rate.isFinite, rate > 0,
              let savedBuffer = defaults.object(forKey: AppPreferenceKeys.lastBufferSize) as? Int,
              let buffer = Int32(exactly: savedBuffer), buffer > 0 else { return nil }
        return (input, output, rate, buffer)
    }

    static func rememberDevice(input: String, output: String, rate: Double, buffer: Int32) {
        defaults.set(input, forKey: AppPreferenceKeys.lastInputDevice)
        defaults.set(output, forKey: AppPreferenceKeys.lastOutputDevice)
        defaults.set(rate, forKey: AppPreferenceKeys.lastSampleRate)
        defaults.set(Int(buffer), forKey: AppPreferenceKeys.lastBufferSize)
    }

    static var blacklistFileURL: URL {
        let override = ProcessInfo.processInfo.environment["STAGEINSERT_DATA_DIR"]
        let root = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("StageInsert", isDirectory: true)
        return root.appendingPathComponent("plugin_blacklist.txt")
    }

    static func readBlacklist() throws -> [String] {
        do {
            let contents = try String(contentsOf: blacklistFileURL, encoding: .utf8)
            var seen = Set<String>()
            return contents.split(whereSeparator: \.isNewline).compactMap { line in
                guard let separator = line.firstIndex(of: "\t"),
                      separator != line.startIndex, line.index(after: separator) != line.endIndex else { return nil }
                let entry = String(line)
                return seen.insert(entry).inserted ? entry : nil
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    private static func bool(_ key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }
}
