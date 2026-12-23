import AppKit
import Combine
import CStageInsertEngine
import Darwin

private func cString<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

private func formatName(_ name: String) -> String {
    name == "AudioUnit" ? "AU" : name
}

struct AudioDevice: Identifiable {
    var id: String { name }
    let name: String
    let inputs: Int32
    let outputs: Int32
}

struct AudioDeviceCapabilities {
    let sampleRates: [Double]
    let bufferSizes: [Int32]
}

struct Plugin: Identifiable {
    let id: String
    let name: String
    let manufacturer: String
    let format: String
}

struct SlotAddress: Hashable, Identifiable {
    var id: Self { self }
    let chain: Int32
    let index: Int32
}

struct Slot {
    let name: String
    let format: String
    let bypassed: Bool
    let latency: Float
    let hasEditor: Bool
}

@MainActor
final class Chain: ObservableObject, Identifiable {
    let id: Int32
    @Published var name: String
    @Published var stereo = true
    @Published var input: Int32 = 0
    @Published var output: Int32 = 0
    @Published var trim: Float = 0
    @Published var mix: Float = 1
    @Published var inverted = false
    @Published var bypassed = false
    @Published var muted = false
    @Published var slots = Array<Slot?>(repeating: nil, count: Int(SI_MAX_SLOTS_PER_CHAIN))
    @Published var latencySamples: Int32 = 0
    @Published var latencyMS: Float = 0
    let inputMeter = MeterState()
    let outputMeter = MeterState()

    init(id: Int32, name: String) {
        self.id = id
        self.name = name
    }
}

@MainActor
final class EngineController: ObservableObject {
    private(set) var handle: OpaquePointer?
    private var timer: Timer?
    private struct ScanCandidate {
        let format: String
        let identifier: String
    }

    private struct ScanRun {
        let process: Process
        let output: Pipe
        let startIndex: Int
        var completed: Int
        var pendingOutput = Data()
        var timedOut = false
    }

    private var scanDirectory: URL?
    private var scanCandidates: [ScanCandidate] = []
    private var scanRun: ScanRun?
    private var scanWatchdog: Timer?
    private var scanKillTask: Task<Void, Never>?
    private lazy var windows = PluginWindowManager(engine: self)
    @Published private(set) var chains: [Chain] = []
    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var plugins: [Plugin] = []
    @Published private(set) var audio = SIAudioStatus()
    @Published private(set) var bypassed = false
    @Published private(set) var scanning = false
    @Published private(set) var scanStatus = ""
    @Published private(set) var blacklistedCount: Int32 = 0
    @Published private(set) var openEditors: Set<SlotAddress> = []
    @Published var error: String?
    @Published var picking: SlotAddress?

    var inputDevice: String { cString(audio.input_device) }
    var outputDevice: String { cString(audio.output_device) }

    func start() {
        guard handle == nil else { return }
        guard let engine = si_engine_create() else {
            error = "Could not initialize the audio engine."
            return
        }
        handle = engine
        si_engine_load_cached_plugins(engine)
        si_engine_scan_apple_aus_fast(engine)
        refreshPlugins()
        blacklistedCount = max(0, si_engine_get_blacklist_count(engine))
        refreshDevices()
        if !si_engine_start_default_device(engine) {
            error = "Could not start the default audio device."
        }
        addChain(named: "Vocal Insert")
        addChain(named: "Monitor EQ")
        poll()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        let process = scanRun?.process
        stopScanRun()
        if let process, process.isRunning {
            process.terminate()
            kill(process.processIdentifier, SIGKILL)
        }
        finishScan()
        windows.closeAll()
        if let handle { si_engine_destroy(handle) }
        handle = nil
    }

    private func poll() {
        guard let handle else { return }
        var status = SIAudioStatus()
        if si_engine_get_audio_status(handle, &status) { audio = status }
        let now = ProcessInfo.processInfo.systemUptime
        for chain in chains {
            var meter = SIChainMeter()
            guard si_engine_poll_chain_meter(handle, chain.id, &meter) else { continue }
            chain.inputMeter.update(meter.in_peak_l, meter.in_peak_r, clipped: meter.in_clip, now: now)
            chain.outputMeter.update(meter.out_peak_l, meter.out_peak_r, clipped: meter.out_clip, now: now)
            if chain.latencySamples != meter.total_latency_samples { chain.latencySamples = meter.total_latency_samples }
            if chain.latencyMS != meter.total_latency_ms { chain.latencyMS = meter.total_latency_ms }
        }
    }

    func refreshDevices() {
        guard let handle else { return }
        devices = (0..<max(0, si_engine_get_device_count(handle))).compactMap { index in
            var info = SIAudioDeviceInfo()
            guard si_engine_get_device_info(handle, index, &info) else { return nil }
            return AudioDevice(name: cString(info.name), inputs: info.input_channels, outputs: info.output_channels)
        }
    }

    func deviceCapabilities(input: String?, output: String?) -> AudioDeviceCapabilities {
        var caps = SIAudioDeviceCapabilities()
        guard let handle, optionalCString(input, { inputName in
            optionalCString(output) { outputName in
                si_engine_get_device_capabilities(handle, inputName, outputName, &caps)
            }
        }) else { return AudioDeviceCapabilities(sampleRates: [], bufferSizes: []) }

        func values<Tuple, Element>(_ tuple: Tuple, count: Int32, as type: Element.Type) -> [Element] {
            withUnsafeBytes(of: tuple) { bytes in
                let stride = MemoryLayout<Element>.stride
                return (0..<min(max(0, Int(count)), bytes.count / stride)).map {
                    bytes.loadUnaligned(fromByteOffset: $0 * stride, as: type)
                }
            }
        }

        return AudioDeviceCapabilities(
            sampleRates: values(caps.sample_rates, count: caps.sample_rate_count, as: Double.self),
            bufferSizes: values(caps.buffer_sizes, count: caps.buffer_size_count, as: Int32.self))
    }

    func selectDevice(input: String?, output: String?, rate: Double, buffer: Int32) -> Bool {
        guard let handle else { return false }
        let selected = optionalCString(input) { inputName in
            optionalCString(output) { outputName in
                si_engine_select_device(handle, inputName, outputName, rate, buffer)
            }
        }
        poll()
        for chain in chains { refreshSlots(chain) }
        if !selected { error = "Could not apply the requested device settings." }
        return selected
    }

    private func optionalCString<T>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let value else { return body(nil) }
        return value.withCString { body($0) }
    }

    func toggleBypass() {
        guard let handle else { return }
        si_engine_set_global_bypass(handle, !bypassed)
        bypassed = si_engine_get_global_bypass(handle)
    }

    func resetDropouts() {
        guard let handle else { return }
        si_engine_reset_dropouts(handle)
        poll()
    }

    func addChain(named name: String? = nil) {
        guard let handle else { return }
        let title = name ?? "Insert \(chains.count + 1)"
        let id = si_engine_add_chain(handle, title, true, 0, 0)
        guard id > 0 else { error = "Could not add the chain."; return }
        chains.append(Chain(id: id, name: title))
    }

    func remove(_ chain: Chain) {
        guard let handle else { return }
        windows.close(chain: chain.id)
        guard si_engine_remove_chain(handle, chain.id) else { error = "Could not delete the chain."; return }
        chains.removeAll { $0.id == chain.id }
    }

    func rename(_ chain: Chain, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let handle, !title.isEmpty, title != chain.name else { return }
        if si_engine_set_chain_name(handle, chain.id, title) { chain.name = title }
        else { error = "Could not rename the chain." }
    }

    func route(_ chain: Chain, stereo: Bool, input: Int32, output: Int32) {
        guard let handle else { return }
        guard si_engine_set_chain_routing(handle, chain.id, stereo, input, output) else {
            error = "Could not change chain routing."
            return
        }
        chain.stereo = stereo
        chain.input = input
        chain.output = output
        refreshSlots(chain)
    }

    func setParams(_ chain: Chain, trim: Float? = nil, mix: Float? = nil, inverted: Bool? = nil,
                   bypassed: Bool? = nil, muted: Bool? = nil) {
        guard let handle else { return }
        guard si_engine_set_chain_params(handle, chain.id, trim ?? chain.trim, inverted ?? chain.inverted,
                                         muted ?? chain.muted, bypassed ?? chain.bypassed, mix ?? chain.mix) else {
            error = "Could not change chain controls."
            return
        }
        if let trim { chain.trim = trim }
        if let mix { chain.mix = mix }
        if let inverted { chain.inverted = inverted }
        if let bypassed { chain.bypassed = bypassed }
        if let muted { chain.muted = muted }
    }

    func resetClips(_ chain: Chain) {
        guard let handle else { return }
        si_engine_reset_chain_clips(handle, chain.id)
        poll()
    }

    private func refreshSlots(_ chain: Chain) {
        guard let handle else { return }
        chain.slots = chain.slots.indices.map { index in
            var info = SISlotInfo()
            guard si_engine_get_slot_info(handle, chain.id, Int32(index), &info), info.occupied else { return nil }
            return Slot(name: cString(info.plugin_name), format: formatName(cString(info.format)),
                        bypassed: info.bypassed, latency: info.latency_ms, hasEditor: info.has_editor)
        }
    }

    func load(_ plugin: Plugin, into address: SlotAddress) -> Bool {
        guard let handle, let chain = chains.first(where: { $0.id == address.chain }) else { return false }
        var message = [CChar](repeating: 0, count: 512)
        let result = si_engine_load_plugin(handle, address.chain, address.index, plugin.id, &message, Int32(message.count))
        guard result == 0 else {
            error = message[0] == 0 ? "Could not load \(plugin.name)." : String(cString: message)
            return false
        }
        refreshSlots(chain)
        return true
    }

    func unload(_ address: SlotAddress, chain: Chain) {
        guard let handle else { return }
        windows.close(address)
        if si_engine_unload_plugin(handle, address.chain, address.index) { refreshSlots(chain) }
        else { error = "Could not unload the plugin." }
    }

    func setSlotBypass(_ address: SlotAddress, chain: Chain, bypassed: Bool) {
        guard let handle else { return }
        if si_engine_set_slot_bypass(handle, address.chain, address.index, bypassed) { refreshSlots(chain) }
        else { error = "Could not change plugin bypass." }
    }

    func toggleEditor(_ address: SlotAddress, chain: Chain) {
        if openEditors.contains(address) {
            windows.close(address)
        } else {
            openEditorIfAvailable(address, in: chain)
        }
    }

    func openEditorIfAvailable(_ address: SlotAddress) {
        guard let chain = chains.first(where: { $0.id == address.chain }) else { return }
        openEditorIfAvailable(address, in: chain)
    }

    private func openEditorIfAvailable(_ address: SlotAddress, in chain: Chain) {
        let index = Int(address.index)
        guard chain.slots.indices.contains(index), chain.slots[index]?.hasEditor == true else { return }
        if !windows.open(address, chain: chain) { error = "Could not open the plugin editor." }
    }

    func editorDidChange(_ address: SlotAddress, isOpen: Bool) {
        if isOpen { openEditors.insert(address) }
        else { openEditors.remove(address) }
    }

    private func refreshPlugins() {
        guard let handle else { return }
        plugins = (0..<max(0, si_engine_get_plugin_count(handle))).compactMap { index in
            var info = SIPluginInfo()
            guard si_engine_get_plugin_info(handle, index, &info), !info.is_instrument else { return nil }
            return Plugin(id: cString(info.identifier), name: cString(info.name),
                          manufacturer: cString(info.manufacturer), format: formatName(cString(info.format)))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func scan(rescanAll: Bool = false) {
        guard let handle, !scanning else { return }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/StageInsertScanner")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            finishScan(error: "The StageInsertScanner helper is missing or not executable.")
            return
        }
        if rescanAll {
            guard si_engine_clear_plugin_blacklist(handle) else {
                finishScan(error: "Could not clear the plugin blacklist.")
                return
            }
            blacklistedCount = max(0, si_engine_get_blacklist_count(handle))
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stageinsert-\(UUID())", isDirectory: true)
        scanDirectory = directory
        let manifest = directory.appendingPathComponent("manifest.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let count = si_engine_write_scan_manifest(handle, true, true, rescanAll, manifest.path)
            guard count >= 0 else {
                finishScan(error: "Could not create the plugin scan manifest.")
                return
            }
            if count == 0 {
                reloadScanResults(handle)
                finishScan()
                return
            }
            let contents = try String(contentsOf: manifest, encoding: .utf8)
            scanCandidates = contents.components(separatedBy: "\n").filter { !$0.isEmpty }.compactMap { rawLine in
                let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
                let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                guard fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
                return ScanCandidate(format: String(fields[0]), identifier: String(fields[1]))
            }
            guard scanCandidates.count == Int(count) else {
                finishScan(error: "The plugin scan manifest is invalid.")
                return
            }
            scanning = true
            launchScanner(helper, at: 0)
        } catch {
            finishScan(error: error.localizedDescription)
        }
    }

    private func launchScanner(_ helper: URL, at index: Int) {
        guard let directory = scanDirectory else { return }
        let progress = directory.appendingPathComponent("progress.txt")
        let process = Process()
        let pipe = Pipe()
        process.executableURL = helper
        process.arguments = ["--scan-range", directory.appendingPathComponent("manifest.txt").path,
                             String(index), progress.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async { [weak self] in self?.scannerExited(process, helper: helper, progress: progress) }
        }
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] reader in
            let data = reader.availableData
            if data.isEmpty {
                reader.readabilityHandler = nil
            } else if let process {
                DispatchQueue.main.async { [weak self] in self?.receiveScanOutput(data, from: process) }
            }
        }
        scanRun = ScanRun(process: process, output: pipe, startIndex: index, completed: index)
        scanStatus = "Scanning \(index)/\(scanCandidates.count)…"
        do {
            try process.run()
            armScanWatchdog(for: process)
        } catch {
            stopScanRun()
            finishScan(error: "Could not start the plugin scanner: \(error.localizedDescription)")
        }
    }

    private func receiveScanOutput(_ data: Data, from process: Process) {
        guard var run = scanRun, run.process === process, !run.timedOut else { return }
        run.pendingOutput.append(data)
        let previous = run.completed
        while let newline = run.pendingOutput.firstIndex(of: 10) {
            let line = String(decoding: run.pendingOutput[..<newline], as: UTF8.self)
            run.pendingOutput.removeSubrange(...newline)
            let fields = line.split(separator: " ", maxSplits: 3)
            if fields.count >= 3, fields[0] == "PROGRESS",
               let done = Int(fields[1]), let total = Int(fields[2]),
               total == scanCandidates.count, done > run.completed, done <= total {
                run.completed = done
            }
        }
        scanRun = run
        if run.completed > previous {
            scanStatus = "Scanning \(run.completed)/\(scanCandidates.count)…"
            armScanWatchdog(for: process)
        }
    }

    private func armScanWatchdog(for process: Process) {
        scanWatchdog?.invalidate()
        let watchdog = Timer(timeInterval: 20, repeats: false) { [weak self, weak process] _ in
            MainActor.assumeIsolated {
                guard let self, let process, self.scanRun?.process === process, process.isRunning else { return }
                self.scanRun?.timedOut = true
                process.terminate()
                self.scanKillTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, process.isRunning else { return }
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        scanWatchdog = watchdog
        RunLoop.main.add(watchdog, forMode: .common)
    }

    private func scannerExited(_ process: Process, helper: URL, progress: URL) {
        guard let run = scanRun, run.process === process else { return }
        stopScanRun()
        guard let handle else { finishScan(); return }
        if !run.timedOut, process.terminationReason == .exit, process.terminationStatus == 0 {
            reloadScanResults(handle)
            finishScan()
            return
        }

        let marker = (try? String(contentsOf: progress, encoding: .utf8)) ?? ""
        let fields = marker.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2,
              let marked = Int(fields[1]),
              marked >= run.startIndex,
              scanCandidates.indices.contains(marked),
              marked + 1 >= run.completed,
              fields[0] == "TRY" || fields[0] == "OK" else {
            reloadScanResults(handle)
            let reason = fields.first == "ERR"
                ? "Could not save the scanned plugin cache."
                : "The plugin scanner failed before checking the next plugin."
            finishScan(error: reason)
            return
        }

        if fields[0] == "TRY" {
            let candidate = scanCandidates[marked]
            guard si_engine_blacklist_plugin(handle, candidate.format, candidate.identifier) else {
                reloadScanResults(handle)
                finishScan(error: "Could not save the plugin blacklist.")
                return
            }
        }
        reloadScanResults(handle)
        if marked + 1 < scanCandidates.count { launchScanner(helper, at: marked + 1) }
        else { finishScan() }
    }

    private func reloadScanResults(_ handle: OpaquePointer) {
        si_engine_load_cached_plugins(handle)
        refreshPlugins()
        blacklistedCount = max(0, si_engine_get_blacklist_count(handle))
    }

    private func stopScanRun() {
        scanWatchdog?.invalidate()
        scanWatchdog = nil
        scanKillTask?.cancel()
        scanKillTask = nil
        scanRun?.output.fileHandleForReading.readabilityHandler = nil
        scanRun?.process.terminationHandler = nil
        scanRun = nil
    }

    private func finishScan(error message: String? = nil) {
        if let scanDirectory { try? FileManager.default.removeItem(at: scanDirectory) }
        scanDirectory = nil
        scanCandidates = []
        scanning = false
        if let message {
            scanStatus = "Scan failed."
            error = message
        } else {
            scanStatus = blacklistedCount > 0
                ? "\(plugins.count) effects (\(blacklistedCount) skipped)"
                : "\(plugins.count) effects available"
        }
    }
}
