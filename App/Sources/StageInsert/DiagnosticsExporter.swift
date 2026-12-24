import AppKit
import UniformTypeIdentifiers

@MainActor
enum DiagnosticsExporter {
    static func export(engine: EngineController) {
        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyyMMdd-HHmmss"

        let panel = NSSavePanel()
        panel.title = "Export Diagnostics"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "StageInsert-Diagnostics-\(timestamp.string(from: Date())).zip"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        do {
            try writeArchive(engine: engine, to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            engine.error = "Could not export diagnostics: \(error.localizedDescription)"
        }
    }

    private static func writeArchive(engine: EngineController, to destination: URL) throws {
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temporary) }

        let json = try JSONSerialization.data(withJSONObject: diagnostics(engine),
                                              options: [.prettyPrinted, .sortedKeys])
        try json.write(to: temporary.appendingPathComponent("diagnostics.json"))

        engine.refreshDevices()
        let devices = engine.devices.map { "\($0.name)\tin: \($0.inputs)\tout: \($0.outputs)" }
        let loads = engine.loadDiagnostics.map { entry in
            """
            #\(entry.id) Chain \(entry.chainID) Slot \(entry.slotIndex + 1) \(entry.format) \(entry.pluginName) [\(entry.pluginIdentifier)]
              \(entry.phase.label) (\(entry.result)) | queue \(entry.queueMs) ms | create \(entry.createMs) ms | prepare \(entry.prepareMs) ms | publish \(entry.publishMs) ms | editor \(entry.editorMs) ms | total \(entry.totalMs) ms | main thread: \(entry.onMainThread)
              \(entry.errorMessage)
            """
        }
        let blacklistURL = AppPreferences.blacklistFileURL
        let blacklist = files.fileExists(atPath: blacklistURL.path)
            ? try String(contentsOf: blacklistURL, encoding: .utf8) : "No blacklisted plugins.\n"
        for (name, contents) in [
            ("devices.txt", devices.joined(separator: "\n") + "\n"),
            ("load_log.txt", loads.joined(separator: "\n\n") + "\n"),
            ("blacklist.txt", blacklist)
        ] {
            try sanitized(contents).write(to: temporary.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let archive = temporary.appendingPathComponent("diagnostics.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = temporary
        zip.arguments = ["-q", "-j", archive.path, "diagnostics.json", "devices.txt", "load_log.txt", "blacklist.txt"]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else {
            throw NSError(domain: "StageInsert.Diagnostics", code: Int(zip.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "zip exited with status \(zip.terminationStatus)."])
        }
        try Data(contentsOf: archive).write(to: destination, options: .atomic)
    }

    private static func diagnostics(_ engine: EngineController) -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let process = ProcessInfo.processInfo
        let audio = engine.audio
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
        #endif

        return [
            "appVersion": sanitized(info["CFBundleShortVersionString"] as? String ?? "Unknown"),
            "appBuild": sanitized(info["CFBundleVersion"] as? String ?? "Unknown"),
            "macOS": sanitized(process.operatingSystemVersionString),
            "hardware": [
                "architecture": architecture,
                "cores": process.processorCount,
                "ramBytes": process.physicalMemory
            ],
            "audio": [
                "running": audio.is_running,
                "deviceDisconnected": audio.device_disconnected,
                "inputDevice": sanitized(engine.inputDevice),
                "outputDevice": sanitized(engine.outputDevice),
                "sampleRateHz": finite(audio.sample_rate),
                "bufferSamples": audio.buffer_size,
                "inputChannels": audio.input_channels,
                "outputChannels": audio.output_channels,
                "cpuLoad": finite(Double(audio.cpu_load)),
                "peakCPULoad": finite(Double(audio.peak_cpu_load)),
                "inputLatencySamples": audio.input_latency_samples,
                "inputLatencyMs": finite(engine.latencyMs(samples: audio.input_latency_samples)),
                "outputLatencySamples": audio.output_latency_samples,
                "outputLatencyMs": finite(engine.latencyMs(samples: audio.output_latency_samples)),
                "maxPluginLatencySamples": audio.max_plugin_latency_samples,
                "maxPluginLatencyMs": finite(engine.maxPluginLatencyMs),
                "roundTripLatencySamples": engine.totalRTLSamples,
                "roundTripLatencyMs": finite(engine.totalRTLMs),
                "dropouts": audio.dropout_count,
                "safetyClamps": engine.safetyClampCount,
                "multicoreEnabled": audio.multicore_enabled,
                "multicoreWorkers": audio.multicore_worker_count,
                "workgroupStalls": audio.workgroup_stall_count
            ],
            "pluginCount": engine.plugins.count,
            "blacklistCount": engine.blacklistedCount,
            "chainCount": engine.chains.count { !$0.isBus },
            "busCount": engine.chains.count { $0.isBus },
            "slotCount": engine.chains.reduce(0) { count, chain in
                count + chain.slots.compactMap { $0 }.count + chain.missingSlots.count
            }
        ]
    }

    private static func finite(_ value: Double) -> Any {
        value.isFinite ? value as Any : NSNull()
    }

    private static func sanitized(_ text: String) -> String {
        let home = NSHomeDirectory()
        let userPath = "/Users/\(NSUserName())"
        var result = text
        for path in Set([home, userPath]) where !path.isEmpty {
            result = result.replacingOccurrences(of: path, with: "~", options: .caseInsensitive)
            if let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), encoded != path {
                result = result.replacingOccurrences(of: encoded, with: "~", options: .caseInsensitive)
            }
        }
        return result.replacingOccurrences(of: #"/Users/[^/\r\n"'<>]+"#, with: "~", options: .regularExpression)
    }
}
