import AppKit
import Combine
import CStageInsertEngine
import Darwin

func cString<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

func formatName(_ name: String) -> String {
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

struct MasterMeterState {
    var outputCount = 0
    var outputPeaks: [Float] = []
    var outputPeakHolds: [Float] = []
    var outputClips: [Bool] = []
    var outputClamped: [Bool] = []
    var pflPeakL: Float = 0
    var pflPeakR: Float = 0
    var pflPeakHoldL: Float = 0
    var pflPeakHoldR: Float = 0
    var pflClip = false

    var anyOutputClipped: Bool { outputClips.contains(true) }
    var anyOutputClamped: Bool { outputClamped.contains(true) }

    init() {}

    init(_ raw: SIMasterMeters) {
        outputCount = min(Int(SI_MAX_OUTPUT_METERS), max(0, Int(raw.output_count)))
        func channels<Tuple, Value>(_ tuple: Tuple, as type: Value.Type) -> [Value] {
            withUnsafeBytes(of: tuple) { bytes in
                Array(bytes.bindMemory(to: type).prefix(outputCount))
            }
        }
        outputPeaks = channels(raw.output_peaks, as: Float.self)
        outputPeakHolds = channels(raw.output_peak_holds, as: Float.self)
        outputClips = channels(raw.output_clips, as: Bool.self)
        outputClamped = channels(raw.output_clamped, as: Bool.self)
        pflPeakL = raw.pfl_peak_l
        pflPeakR = raw.pfl_peak_r
        pflPeakHoldL = raw.pfl_peak_hold_l
        pflPeakHoldR = raw.pfl_peak_hold_r
        pflClip = raw.pfl_clip
    }
}

struct Plugin: Identifiable, Equatable {
    let id: String
    let name: String
    let manufacturer: String
    let format: String
    let category: String
}

struct SlotAddress: Hashable, Identifiable {
    var id: Self { self }
    let chain: Int32
    let index: Int32
}

private final class AsyncLoadBox {
    weak var engine: EngineController?
    let address: SlotAddress
    let pluginName: String
    let oldInstanceID: UInt64?
    let oldPluginIdentifier: String?
    let propagatePlugin: Plugin?
    let openEditor: Bool
    let token = UUID()
    let undoBatch: RackLoadUndo?
    let undoBefore: RackSlotSnapshot?

    init(engine: EngineController, address: SlotAddress, pluginName: String,
         oldInstanceID: UInt64?, oldPluginIdentifier: String?, propagatePlugin: Plugin?, openEditor: Bool,
         undoBatch: RackLoadUndo?, undoBefore: RackSlotSnapshot?) {
        self.engine = engine
        self.address = address
        self.pluginName = pluginName
        self.oldInstanceID = oldInstanceID
        self.oldPluginIdentifier = oldPluginIdentifier
        self.propagatePlugin = propagatePlugin
        self.openEditor = openEditor
        self.undoBatch = undoBatch
        self.undoBefore = undoBefore
    }
}

struct Slot {
    let pluginIdentifier: String
    let name: String
    let format: String
    let bypassed: Bool
    var deactivated: Bool = false
    let instanceID: UInt64
    var latencySamples: Int32
    var latencyMs: Float
    var latency: Float { latencyMs }
    let hasEditor: Bool
}

@MainActor
final class Chain: ObservableObject, Identifiable {
    let id: Int32
    let persistentID: UUID
    let isBus: Bool
    @Published var outputBusID: Int32
    @Published var name: String
    @Published var stereo = false
    @Published var input: Int32 = 0
    @Published var output: Int32 = 0
    @Published var trim: Float = 0
    @Published var mix: Float = 1
    @Published var inverted = false
    @Published var bypassed = false
    @Published var muted = false
    @Published var pfl = false
    @Published var slots = Array<Slot?>(repeating: nil, count: Int(SI_MAX_SLOTS_PER_CHAIN))
    @Published var missingSlots: [Int: SessionSlot] = [:]
    @Published var latencySamples: Int32 = 0
    @Published var latencyMS: Float = 0
    @Published var colorIndex = 0
    var inPeakHoldLinear: Float { inputMeter.maximum }
    var outPeakHoldLinear: Float { outputMeter.maximum }
    var inPeakClipped: Bool { inputMeter.clipped }
    var outPeakClipped: Bool { outputMeter.clipped }
    let inputMeter = MeterState()
    let outputMeter = MeterState()

    init(id: Int32, name: String, isBus: Bool = false, outputBusID: Int32 = 0, persistentID: UUID = UUID()) {
        self.id = id
        self.persistentID = persistentID
        self.name = name
        self.isBus = isBus
        self.outputBusID = outputBusID
    }
}

@MainActor
final class EngineController: ObservableObject {
    private static let multicorePreferenceKey = "StageInsert.multicoreEnabled"
    private let activityGuard = AppActivityGuard()
    private(set) var handle: OpaquePointer?
    private var timer: Timer?
    private var smoothedCPULoad: Float = 0
    private var lastCPUDisplayUpdate: TimeInterval = 0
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
    private var lastLiveScanReload: TimeInterval = 0
    let previews = PluginPreviewStore()
    let pluginCatalog = PluginCatalogState()
    let sessionUUID = UUID()
    private(set) var graphRevision: UInt64 = 0
    var nextColorIndex = 0
    private var latencyTick = 0
    private(set) lazy var windows = PluginWindowManager(engine: self)
    @Published private(set) var chains: [Chain] = []
    @Published private(set) var selectedChainIDs: Set<Int32> = []
    private(set) var selectionAnchorID: Int32?
    @Published var linkGroups = (0..<Int(SI_MAX_LINK_GROUPS)).map { ChannelLinkGroup(index: $0) }
    @Published var lastUsedLinkGroupIndex = 0 {
        didSet {
            let clamped = min(max(0, lastUsedLinkGroupIndex), max(0, linkGroups.count - 1))
            if clamped != lastUsedLinkGroupIndex { lastUsedLinkGroupIndex = clamped }
        }
    }
    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var plugins: [Plugin] = [] {
        didSet {
            if pluginCatalog.plugins != plugins { pluginCatalog.plugins = plugins }
        }
    }
    @Published private(set) var audio = SIAudioStatus() {
        didSet {
            if oldValue.is_running != audio.is_running {
                activityGuard.update(audioRunning: audio.is_running, showMode: showMode)
            }
        }
    }
    @Published private(set) var displayedCPULoad: Float = 0
    @Published private(set) var displayedPeakCPULoad: Float = 0
    @Published private(set) var multicoreEnabled = UserDefaults.standard.object(
        forKey: EngineController.multicorePreferenceKey) as? Bool ?? true
    @Published private(set) var bypassed = false
    @Published var pflOutputChannel: Int32 = -1
    @Published var pflTrimDB: Float = 0
    @Published var snapshots: [GlobalSnapshot] = []
    @Published var activeSnapshotID: UUID?
    @Published var snapshotRecallScope = SnapshotRecallScope()
    @Published var snapshotRecallWarning: String?
    @Published private(set) var scanning = false {
        didSet {
            if pluginCatalog.scanning != scanning { pluginCatalog.scanning = scanning }
        }
    }
    @Published private(set) var scanCompleted = 0 {
        didSet {
            if pluginCatalog.scanCompleted != scanCompleted { pluginCatalog.scanCompleted = scanCompleted }
        }
    }
    @Published private(set) var scanTotal = 0 {
        didSet {
            if pluginCatalog.scanTotal != scanTotal { pluginCatalog.scanTotal = scanTotal }
        }
    }
    @Published private(set) var scanCurrentItem = "" {
        didSet {
            if pluginCatalog.scanCurrentItem != scanCurrentItem { pluginCatalog.scanCurrentItem = scanCurrentItem }
        }
    }
    @Published private(set) var scanStatus = "" {
        didSet {
            if pluginCatalog.scanStatus != scanStatus { pluginCatalog.scanStatus = scanStatus }
        }
    }
    @Published private(set) var blacklistedCount: Int32 = 0 {
        didSet {
            if pluginCatalog.blacklistedCount != blacklistedCount { pluginCatalog.blacklistedCount = blacklistedCount }
        }
    }
    @Published private(set) var openEditors: Set<SlotAddress> = []
    @Published private(set) var loadingSlots: [SlotAddress: String] = [:]
    @Published var activeSlotLoads: [SlotAddress: ActiveSlotLoad] = [:]
    @Published var loadDiagnostics: [PluginLoadDiagnostic] = [] {
        didSet {
            let count = loadDiagnostics.count
            if pluginCatalog.loadDiagnosticsCount != count { pluginCatalog.loadDiagnosticsCount = count }
        }
    }
    private var activeLoadTokens: [SlotAddress: UUID] = [:]
    private var pendingLoadContexts: [UUID: UnsafeMutableRawPointer] = [:]
    @Published var sessionURL: URL?
    @Published var showMode = false {
        didSet {
            if oldValue != showMode, handle != nil {
                activityGuard.update(audioRunning: audio.is_running, showMode: showMode)
            }
        }
    }
    @Published var showingProjectHub = false
    @Published var hasEnteredRack = false
    @Published private(set) var isOfflinePrep = false
    @Published var isDirty = false {
        didSet {
            if !isDirty { autosave.clear() }
        }
    }
    @Published private(set) var lastAutosaveDate: Date?
    @Published private(set) var autosaveIntervalSeconds = AppPreferences.autosaveIntervalSeconds
    let autosave = AutosaveManager()

    func setLastAutosaveDate(_ date: Date?) { lastAutosaveDate = date }
    func setAutosaveIntervalSeconds(_ seconds: Int) { autosaveIntervalSeconds = seconds }
    let dirtyTracker = PluginDirtyTracker()
    let rackUndo = RackUndoManager()
    @Published var statusMessage: String?
    @Published var recentSessionURLs: [URL] = []
    var isLoadingSession = false {
        didSet {
            if isLoadingSession { snapshotRecallWarning = nil }
        }
    }
    var savedSessionUI = SessionUI.current

    var sessionTitle: String {
        sessionURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    func markDirty() {
        guard !isLoadingSession else { return }
        if !isDirty { isDirty = true }
        autosave.markDirty()
    }

    func refreshPluginDirtyState() {
        dirtyTracker.refresh(in: self)
    }

    @Published var error: String?
    @Published var picking: SlotAddress?
    @Published var showingPluginManager = false
    @Published var showingIOMatrix = false
    @Published var showingSetupAssistant = false
    @Published private(set) var masterMeters = MasterMeterState()
    private(set) var hadCachedPluginsAtStartup = false

    var safetyClampCount: UInt64 { audio.safety_clamp_count }

    var inputDevice: String { cString(audio.input_device) }
    var outputDevice: String { cString(audio.output_device) }

    var disconnectedDeviceLabel: String {
        let input = inputDevice
        let output = outputDevice
        let names = [input, output == input ? "" : output].filter { !$0.isEmpty }
        return names.isEmpty ? "audio device" : names.joined(separator: " / ")
    }

    var hardwareRTLSamples: Int32 {
        Int32(clamping: Int64(audio.input_latency_samples) + Int64(audio.output_latency_samples))
    }
    var totalRTLSamples: Int32 {
        Int32(clamping: Int64(hardwareRTLSamples) + Int64(audio.max_plugin_latency_samples))
    }
    var hardwareRTLMs: Double { latencyMs(samples: hardwareRTLSamples) }
    var maxPluginLatencyMs: Double { latencyMs(samples: audio.max_plugin_latency_samples) }
    var totalRTLMs: Double { latencyMs(samples: totalRTLSamples) }

    func latencyMs(samples: Int32) -> Double {
        guard audio.sample_rate > 0 else { return 0 }
        return Double(samples) * 1_000 / audio.sample_rate
    }

    func start(openingSession: Bool = false) {
        guard handle == nil else { return }
        autosave.start(engine: self)
        guard let engine = si_engine_create() else {
            error = "Could not initialize the audio engine."
            return
        }
        handle = engine
        si_engine_set_multicore_enabled(engine, multicoreEnabled)
        previews.onCapture = { [weak self] id, frame in
            self?.propagateCapturedPreview(instanceID: id, image: frame)
        }
        windows.registerCallback(engine)
        si_engine_load_cached_plugins(engine)
        // The fast Apple AU scan also finds plugins on a clean install.
        hadCachedPluginsAtStartup = si_engine_get_plugin_count(engine) > 0
        si_engine_scan_apple_aus_fast(engine)
        refreshPlugins()
        blacklistedCount = max(0, si_engine_get_blacklist_count(engine))
        refreshDevices()
        var restoredDevice = false
        if !openingSession, AppPreferences.startupDeviceBehavior == .rememberLastDevice,
           let saved = AppPreferences.lastDevice {
            restoredDevice = si_engine_select_device(engine, saved.input, saved.output, saved.rate, saved.buffer)
        }
        if !restoredDevice && !si_engine_start_default_device(engine) {
            error = "Could not start the default audio device."
        }
        poll()
        isLoadingSession = true
        addDefaultSessionChains()
        isLoadingSession = false
        recentSessionURLs = SessionStore.recentURLs()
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
        activeLoadTokens.removeAll()
        loadingSlots.removeAll()
        activeSlotLoads.removeAll()
        if let handle { si_engine_destroy(handle) }
        handle = nil
        activityGuard.stop()
        audio = SIAudioStatus()
        smoothedCPULoad = 0
        lastCPUDisplayUpdate = 0
        displayedCPULoad = 0
        displayedPeakCPULoad = 0
        // The engine suppresses pending callbacks when it is destroyed.
        for context in pendingLoadContexts.values {
            Unmanaged<AsyncLoadBox>.fromOpaque(context).release()
        }
        pendingLoadContexts.removeAll()
        autosave.shutdown()
    }

    private func poll() {
        guard let handle else { return }
        pollActiveSlotLoads()
        if anyParamLinkActive { si_engine_pump_link_events(handle) }
        let now = ProcessInfo.processInfo.systemUptime
        var status = SIAudioStatus()
        if si_engine_get_audio_status(handle, &status) {
            let reconnected = audio.device_disconnected && !status.device_disconnected
            audio = status
            updateCPUReadout(status, now: now)
            if reconnected { refreshDevices() }
        }
        pollMasterMeters()
        latencyTick = (latencyTick + 1) % 8
        for chain in chains {
            var meter = SIChainMeter()
            guard si_engine_poll_chain_meter(handle, chain.id, &meter) else { continue }
            var hold = SIPeakHold()
            if si_engine_get_chain_peak_hold(handle, chain.id, &hold) {
                chain.inputMeter.update(meter.in_peak_l, meter.in_peak_r, maximum: hold.in_max, clipped: hold.in_clipped, now: now)
                chain.outputMeter.update(meter.out_peak_l, meter.out_peak_r, maximum: hold.out_max, clipped: hold.out_clipped, now: now)
            }
            if latencyTick == 0 || chain.latencySamples != meter.total_latency_samples || chain.latencyMS != meter.total_latency_ms {
                for index in chain.slots.indices {
                    var info = SISlotInfo()
                    guard var slot = chain.slots[index],
                          si_engine_get_slot_info(handle, chain.id, Int32(index), &info), info.occupied,
                          slot.latencySamples != info.latency_samples || slot.latencyMs != info.latency_ms || slot.deactivated != info.deactivated else { continue }
                    slot.deactivated = info.deactivated
                    slot.latencySamples = info.latency_samples
                    slot.latencyMs = info.latency_ms
                    chain.slots[index] = slot
                }
            }
            if chain.latencySamples != meter.total_latency_samples { chain.latencySamples = meter.total_latency_samples }
            if chain.latencyMS != meter.total_latency_ms { chain.latencyMS = meter.total_latency_ms }
        }
    }

    private func updateCPUReadout(_ status: SIAudioStatus, now: TimeInterval) {
        smoothedCPULoad = status.is_running
            ? smoothedCPULoad + 0.12 * (status.cpu_load - smoothedCPULoad)
            : 0
        let displayTick = now - lastCPUDisplayUpdate >= 0.35
        if displayTick {
            lastCPUDisplayUpdate = now
            if displayedCPULoad != smoothedCPULoad { displayedCPULoad = smoothedCPULoad }
        }
        if displayTick || status.peak_cpu_load > displayedPeakCPULoad + 0.005 {
            if displayedPeakCPULoad != status.peak_cpu_load {
                displayedPeakCPULoad = status.peak_cpu_load
            }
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
        guard !showMode else { return false }
        guard let handle else { return false }
        let selected = optionalCString(input) { inputName in
            optionalCString(output) { outputName in
                si_engine_select_device(handle, inputName, outputName, rate, buffer)
            }
        }
        poll()
        for chain in chains { refreshSlots(chain) }
        if selected {
            isOfflinePrep = input == "" && output == ""
            if !isOfflinePrep {
                AppPreferences.rememberDevice(input: inputDevice, output: outputDevice,
                                              rate: audio.sample_rate, buffer: audio.buffer_size)
            }
            if !showingProjectHub || hasEnteredRack || isDirty { markDirty() }
        } else {
            error = "Could not apply the requested device settings."
        }
        return selected
    }

    private func optionalCString<T>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let value else { return body(nil) }
        return value.withCString { body($0) }
    }

    func toggleBypass() { setGlobalBypass(!bypassed) }

    func setGlobalBypass(_ enabled: Bool) {
        guard let handle else { return }
        si_engine_set_global_bypass(handle, enabled)
        bypassed = si_engine_get_global_bypass(handle)
        markDirty()
    }

    func resetDropouts() {
        guard let handle else { return }
        si_engine_reset_dropouts(handle)
        poll()
    }

    func resetPeakCPU() {
        guard let handle else { return }
        si_engine_reset_peak_cpu(handle)
        displayedPeakCPULoad = 0
        poll()
    }

    private func pollMasterMeters() {
        guard let handle else { return }
        var raw = SIMasterMeters()
        if si_engine_poll_master_meters(handle, &raw) {
            masterMeters = MasterMeterState(raw)
        }
    }

    func resetMasterPeaks() {
        guard let handle else { return }
        si_engine_reset_master_peaks(handle)
        pollMasterMeters()
    }

    func resetSafetyClamps() {
        guard let handle else { return }
        si_engine_reset_safety_clamps(handle)
        poll()
    }

    func setMulticoreEnabled(_ enabled: Bool) {
        guard !showMode, enabled != multicoreEnabled else { return }
        multicoreEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.multicorePreferenceKey)
        if let handle {
            si_engine_set_multicore_enabled(handle, enabled)
            poll()
        }
    }

    @discardableResult
    func addChain(named name: String? = nil, stereo: Bool? = nil,
                  routing: (input: Int32, output: Int32)? = nil, persistentID: UUID = UUID()) -> Chain? {
        guard !showMode, let handle, chain(forPersistentID: persistentID) == nil else { return nil }
        let title: String
        if let name {
            title = name
        } else {
            let names = Set(chains.map(\.name))
            var number = 1
            while names.contains("Insert \(number)") { number += 1 }
            title = "Insert \(number)"
        }
        let isStereo = stereo ?? AppPreferences.defaultNewChainStereo
        let (input, output) = routing ?? freeRouting(stereo: isStereo)
        let id = si_engine_add_chain(handle, title, isStereo, input, output)
        guard id > 0 else { error = "Could not add the chain."; return nil }
        let chain = Chain(id: id, name: title, persistentID: persistentID)
        chain.stereo = isStereo
        chain.input = input
        chain.output = output
        append(chain)
        recordAddedChain(chain, title: "Add Chain")
        return chain
    }

    @discardableResult
    func addBus(name: String? = nil, stereo: Bool = true, output: Int32? = nil, persistentID: UUID = UUID()) -> Chain? {
        guard !showMode, let handle, chain(forPersistentID: persistentID) == nil else { return nil }
        let title = name ?? "Bus \(busChains.count + 1)"
        let channel = output ?? 0
        let id = si_engine_add_bus(handle, title, stereo, channel)
        guard id > 0 else {
            error = "Could not add the bus."
            return nil
        }
        let bus = Chain(id: id, name: title, isBus: true, persistentID: persistentID)
        bus.input = -1
        bus.stereo = stereo
        bus.output = channel
        append(bus)
        recordAddedChain(bus, title: "Add Bus")
        return bus
    }

    func append(_ chain: Chain) {
        chain.colorIndex = nextColorIndex % Desk.channelColors.count
        nextColorIndex += 1
        graphRevision &+= 1
        chains.append(chain)
        markDirty()
    }

    func clearAllChainsForSession() {
        guard let handle else { return }
        clearSelection()
        for group in linkGroups {
            setLinkGroup(group.index, members: [], scope: LinkScope(), markSessionDirty: false)
        }
        activeLoadTokens.removeAll()
        loadingSlots.removeAll()
        activeSlotLoads.removeAll()
        windows.closeAll()
        for chain in chains {
            chain.slots.compactMap { $0?.instanceID }.forEach(previews.invalidate)
            _ = si_engine_remove_chain(handle, chain.id)
        }
        chains.removeAll()
        nextColorIndex = 0
        graphRevision &+= 1
        windows.registerCallback(handle)
    }

    private func freeRouting(stereo: Bool) -> (Int32, Int32) {
        var usedInputs = Set<Int32>()
        var usedOutputs = Set<Int32>()
        for chain in chains {
            if !chain.isBus {
                usedInputs.insert(chain.input)
                if chain.stereo { usedInputs.insert(chain.input + 1) }
            }
            usedOutputs.insert(chain.output)
            if chain.stereo { usedOutputs.insert(chain.output + 1) }
        }
        var input: Int32 = 0
        while usedInputs.contains(input) || (stereo && usedInputs.contains(input + 1)) { input += 1 }
        var output: Int32 = stereo || input >= audio.output_channels || usedOutputs.contains(input) ? 0 : input
        while usedOutputs.contains(output) || (stereo && usedOutputs.contains(output + 1)) { output += 1 }
        return (input, output)
    }

    @discardableResult
    func duplicateChain(_ source: Chain) -> Chain? {
        guard !showMode else { return nil }
        guard let handle else { return nil }
        let (input, freeOutput) = source.isBus ? (0, source.output) : freeRouting(stereo: source.stereo)
        let usesFreeOutput = !source.isBus && source.outputBusID == 0
        let channels: Int32 = source.stereo ? 2 : 1
        let format = source.stereo ? "stereo" : "mono"
        guard source.isBus || input <= audio.input_channels - channels else {
            error = "No free \(format) input available."
            return nil
        }
        guard !usesFreeOutput || freeOutput <= audio.output_channels - channels else {
            error = "No free \(format) output available."
            return nil
        }
        let output = usesFreeOutput ? freeOutput : source.output
        let base = source.name + " Copy"
        var name = base
        var suffix = 2
        while chains.contains(where: { $0.name == name }) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        var message = [CChar](repeating: 0, count: 512)
        let id = si_engine_duplicate_chain(handle, source.id, name, input, output, &message, 512)
        guard id > 0 else { error = String(cString: message); return nil }
        let chain = Chain(id: id, name: name, isBus: source.isBus, outputBusID: source.outputBusID)
        chain.input = source.isBus ? -1 : input
        chain.output = output
        chain.stereo = source.stereo
        chain.trim = source.trim
        chain.mix = source.mix
        chain.inverted = source.inverted
        chain.bypassed = source.bypassed
        chain.muted = true
        refreshSlots(chain)
        chain.missingSlots = source.missingSlots.filter { chain.slots[$0.key] == nil }
        copyPreviews(source, chain)
        append(chain)
        recordAddedChain(chain, title: "Duplicate Chain")
        return chain
    }

    func remove(_ chain: Chain) {
        guard !showMode else { return }
        guard let handle else { return }
        let snapshot = rackUndo.isRecording(on: self) ? captureRemovedChain(chain) : nil
        if let snapshot, !allowRackDestruction(snapshot.slots, actionDescription: "Delete Channel") { return }
        windows.close(chain: chain.id)
        guard si_engine_remove_chain(handle, chain.id) else { error = "Could not delete the chain."; return }
        activeLoadTokens = activeLoadTokens.filter { $0.key.chain != chain.id }
        loadingSlots = loadingSlots.filter { $0.key.chain != chain.id }
        activeSlotLoads = activeSlotLoads.filter { $0.key.chain != chain.id }
        graphRevision &+= 1
        chain.slots.compactMap { $0?.instanceID }.forEach(previews.invalidate)
        chains.removeAll { $0.id == chain.id }
        if chain.isBus {
            for feeder in feeders(forBus: chain.id) {
                feeder.outputBusID = 0
                feeder.muted = true
            }
        }
        selectedChainIDs.remove(chain.id)
        if selectionAnchorID == chain.id { selectionAnchorID = nil }
        if let group = linkGroup(for: chain.id) {
            setLinkGroup(group.index, members: group.memberIDs.subtracting([chain.id]), markSessionDirty: false)
        }
        markDirty()
        if let snapshot {
            if snapshot.slots.contains(where: \.stateReadFailed) { rackUndo.discardRedo() }
            else { recordChainLifecycle("Delete Channel", id: chain.persistentID, removed: snapshot) }
        }
    }

    func selectChain(_ chain: Chain, modifiers: NSEvent.ModifierFlags) {
        let chains = insertChains + busChains
        guard let index = chains.firstIndex(where: { $0.id == chain.id }) else { return }
        if modifiers.contains(.shift) {
            let anchor = chains.firstIndex(where: { $0.id == selectionAnchorID }) ?? index
            selectionAnchorID = chains[anchor].id
            let range = Set(chains[min(anchor, index)...max(anchor, index)].map(\.id))
            selectedChainIDs = modifiers.contains(.command) ? selectedChainIDs.union(range) : range
        } else if modifiers.contains(.command) {
            if selectedChainIDs.remove(chain.id) == nil { selectedChainIDs.insert(chain.id) }
            selectionAnchorID = chain.id
        } else if selectedChainIDs == [chain.id] {
            clearSelection()
        } else {
            selectedChainIDs = [chain.id]
            selectionAnchorID = chain.id
        }
    }

    func selectChains(_ ids: Set<Int32>) {
        selectedChainIDs = ids
        selectionAnchorID = selectedChainsOrdered.first?.id
    }

    func clearSelection() {
        selectedChainIDs = []
        selectionAnchorID = nil
    }

    func moveChain(sourceID: Int32, targetID: Int32, insertAfter: Bool) -> Bool {
        guard !showMode else { return false }
        guard sourceID != targetID,
              let sourceIndex = chains.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = chains.firstIndex(where: { $0.id == targetID }),
              chains[sourceIndex].isBus == chains[targetIndex].isBus else { return false }

        let insertionIndex = targetIndex + (insertAfter ? 1 : 0)
        let destination = insertionIndex - (sourceIndex < insertionIndex ? 1 : 0)
        guard sourceIndex != destination else { return true }

        let before = rackUndo.isRecording(on: self) ? chains.map(\.persistentID) : nil
        var reordered = chains
        let source = reordered.remove(at: sourceIndex)
        reordered.insert(source, at: destination)
        graphRevision &+= 1
        chains = reordered
        markDirty()
        if let before {
            rackUndo.recordChanges("Reorder Channels", structural: true, before: [0: before],
                                   after: [0: chains.map(\.persistentID)]) { $0.applyChainOrder($2) }
        }
        return true
    }

    func placeRestoredChain(_ chain: Chain, at index: Int) {
        guard let current = chains.firstIndex(where: { $0 === chain }) else { return }
        var ordered = chains
        ordered.remove(at: current)
        ordered.insert(chain, at: min(index, ordered.count))
        chains = ordered
        graphRevision &+= 1
    }

    private func applyChainOrder(_ order: [UUID]) -> Bool {
        let desired = order.compactMap { chain(forPersistentID: $0) }
        guard desired.count == chains.count, desired.count == order.count else { return false }
        for isBus in [false, true] {
            let partition = desired.filter { $0.isBus == isBus }
            for (index, chain) in partition.enumerated() {
                let current = (isBus ? busChains : insertChains)[index]
                guard current !== chain else { continue }
                guard moveChain(sourceID: chain.id, targetID: current.id, insertAfter: false) else { return false }
            }
        }
        // The persisted rack order may interleave inserts and buses.
        if chains.map(\.persistentID) != order {
            chains = desired
            graphRevision &+= 1
        }
        return true
    }

    func setChainColor(_ chain: Chain, index: Int) {
        guard Desk.channelColors.indices.contains(index), index != chain.colorIndex else { return }
        let old = chain.colorIndex
        chain.colorIndex = index
        markDirty()
        if rackUndo.isRecording(on: self) {
            rackUndo.recordChanges("Channel Color", structural: false, before: [chain.persistentID: old],
                                   after: [chain.persistentID: index]) { engine, id, value in
                guard let target = engine.chain(forPersistentID: id) else { return false }
                engine.setChainColor(target, index: value)
                return target.colorIndex == value
            }
        }
    }

    func rename(_ chain: Chain, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let handle, !title.isEmpty, title != chain.name else { return }
        let old = chain.name
        if si_engine_set_chain_name(handle, chain.id, title) {
            chain.name = title
            markDirty()
            if rackUndo.isRecording(on: self) {
                rackUndo.recordChanges("Rename Channel", structural: false, before: [chain.persistentID: old],
                                       after: [chain.persistentID: title]) { engine, id, value in
                    guard let target = engine.chain(forPersistentID: id) else { return false }
                    engine.rename(target, to: value)
                    return target.name == value
                }
            }
        }
        else { error = "Could not rename the chain." }
    }

    func route(_ chain: Chain, stereo: Bool, input: Int32, output: Int32) {
        guard !showMode else { return }
        let before = routingUndoSnapshot()
        defer { recordRoutingUndo("Route Channel", before: before) }
        if applyRouting(chain, stereo: stereo, input: input, output: output) { markDirty() }
    }

    func setParams(_ chain: Chain, trim: Float? = nil, mix: Float? = nil, inverted: Bool? = nil,
                   bypassed: Bool? = nil, muted: Bool? = nil, propagateLink: Bool = true) {
        guard let handle else { return }
        let title: String
        if trim != nil { title = "Trim" }
        else if mix != nil { title = "Mix" }
        else if inverted != nil { title = "Polarity" }
        else if bypassed != nil { title = "Channel Bypass" }
        else { title = "Channel Mute" }
        let targets = propagateLink ? [chain] + linkedPeers(of: chain, when: { _ in true }) : [chain]
        let ownsEdit = rackUndo.captureMixerEdit(title: title, targets: targets, engine: self)
        defer { if ownsEdit { rackUndo.endCoalescedMixerEdit(engine: self) } }
        let oldTrim = chain.trim
        let oldMix = chain.mix
        let changedPolarity = inverted.flatMap { $0 == chain.inverted ? nil : $0 }
        let changedBypass = bypassed.flatMap { $0 == chain.bypassed ? nil : $0 }
        let changedMute = muted.flatMap { $0 == chain.muted ? nil : $0 }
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
        markDirty()
        if propagateLink, let scope = linkGroup(for: chain.id)?.scope {
            let trimDelta = scope.trim ? trim.map { $0 - oldTrim }.flatMap { $0 == 0 ? nil : $0 } : nil
            let mixDelta = scope.mix ? mix.map { $0 - oldMix }.flatMap { $0 == 0 ? nil : $0 } : nil
            let peerPolarity = scope.polarity ? changedPolarity : nil
            let peerBypass = scope.bypass ? changedBypass : nil
            let peerMute = scope.mute ? changedMute : nil
            guard trimDelta != nil || mixDelta != nil || peerPolarity != nil || peerBypass != nil || peerMute != nil else { return }
            for peer in linkedPeers(of: chain, when: { _ in true }) {
                let peerTrim = trimDelta.map { (min(12, max(-24, peer.trim + $0)) * 10).rounded() / 10 }
                let peerMix = mixDelta.map { (min(1, max(0, peer.mix + $0)) * 100).rounded() / 100 }
                setParams(peer, trim: peerTrim, mix: peerMix, inverted: peerPolarity,
                          bypassed: peerBypass, muted: peerMute, propagateLink: false)
            }
        }
    }

    func resetChainPeak(chainId: Int32, mask: UInt32) {
        guard let handle, si_engine_reset_chain_peaks(handle, chainId, mask) else { return }
        poll()
    }

    func resetAllPeaks() {
        guard let handle else { return }
        si_engine_reset_all_peaks(handle)
        si_engine_reset_master_peaks(handle)
        poll()
    }

    @discardableResult
    func reorderSlot(from: SlotAddress, to: SlotAddress) -> Bool {
        guard !showMode else { return false }
        let affectedIndices = min(from.index, to.index)...max(from.index, to.index)
        guard from != to, let handle, from.chain == to.chain,
              let chain = chains.first(where: { $0.id == from.chain }),
              chain.slots.indices.contains(Int(from.index)), chain.slots.indices.contains(Int(to.index)),
              !loadingSlots.keys.contains(where: { $0.chain == from.chain && affectedIndices.contains($0.index) })
        else { return false }
        let blocked = linkedOrderBlockedPeers(from: from, to: to, chain: chain, reorder: true)
        guard blocked.isEmpty else {
            error = "Wait for plugins to finish loading on \(blocked.joined(separator: ", "))."
            return false
        }
        guard si_engine_reorder_slot(handle, from.chain, from.index, to.index) else { return false }
        reorderMissingSlots(in: chain, from: Int(from.index), to: Int(to.index))
        refreshSlots(chain)
        let synced = syncLinkedSlotOrder(from: from, to: to, chain: chain, reorder: true)
        windows.reconcile()
        guard synced else { return false }
        markDirty()
        recordSlotOrderUndo(source: chain, destination: chain, from: from.index, to: to.index, reorder: true)
        return true
    }

    @discardableResult
    func copySlot(from: SlotAddress, to: SlotAddress, allowOverwrite: Bool) -> Bool {
        guard !showMode else { return false }
        guard let handle, from != to, loadingSlots[from] == nil, loadingSlots[to] == nil,
              let chain = chains.first(where: { $0.id == to.chain }) else { return false }
        guard let source = chains.first(where: { $0.id == from.chain }),
              source.slots.indices.contains(Int(from.index)), chain.slots.indices.contains(Int(to.index)) else { return false }
        if from.chain == to.chain, linkedPeers(of: chain, when: \.inserts).contains(where: {
            loadingSlots[SlotAddress(chain: $0.id, index: to.index)] != nil
        }) {
            error = "Wait for plugins to finish loading on linked channels."
            return false
        }
        guard allowOverwrite || linkedCopyOverwriteTargets(from: from, to: to).isEmpty else { return false }
        let targets = from.chain == to.chain ? [chain] + linkedPeers(of: chain, when: \.inserts) : [chain]
        let before = slotUndoSnapshot(targets, index: to.index)
        if let before, !allowRackDestruction(before.values, actionDescription: "Copy Plugin") { return false }
        let mixer = before == nil ? [:] : mixerSnapshots(for: targets.map(\.persistentID))
        defer { recordSlotUndo("Copy Plugin", before: before, mixer: mixer) }
        var message = [CChar](repeating: 0, count: 512)
        let old = chain.slots[Int(to.index)]
        let preview = source.slots[Int(from.index)].flatMap { previews.image($0.instanceID) }
        if allowOverwrite { windows.close(to) }
        guard si_engine_copy_slot(handle, from.chain, from.index, to.chain, to.index, allowOverwrite, &message, 512) == 0
        else { error = String(cString: message); return false }
        refreshSlots(chain)
        if let old { previews.invalidate(old.instanceID) }
        if let preview, let clone = chain.slots[Int(to.index)] {
            previews.storeShared(preview, for: clone.instanceID, pluginIdentifier: clone.pluginIdentifier)
        }
        if from.chain == to.chain {
            syncLinkedSlotCopies(from: from, to: to, chain: chain, preview: preview)
            windows.reconcile()
        }
        markDirty()
        return true
    }

    private func copyPreviews(_ source: Chain, _ target: Chain) {
        for (original, clone) in zip(source.slots, target.slots) { previews.copy(original, to: clone) }
    }

    @discardableResult
    func copyChainSlots(from: Chain, to: Chain, replaceExisting: Bool) -> Bool {
        guard !showMode else { return false }
        guard let handle, from !== to,
              !loadingSlots.keys.contains(where: { $0.chain == from.id || $0.chain == to.id }) else { return false }
        guard replaceExisting || to.missingSlots.isEmpty else {
            error = "Target channel contains missing plugin placeholders."
            return false
        }
        let before = slotUndoSnapshot([to])
        if let before, !allowRackDestruction(before.values, actionDescription: "Copy Channel Plugins") { return false }
        let mixer = before == nil ? [:] : [to.persistentID: ChainMixerSnapshot(to)]
        defer { recordSlotUndo("Copy Channel Plugins", before: before, mixer: mixer) }
        var message = [CChar](repeating: 0, count: 512)
        if replaceExisting { windows.close(chain: to.id) }
        guard si_engine_copy_chain_slots(handle, from.id, to.id, replaceExisting, &message, 512) == 0
        else { error = String(cString: message); return false }
        to.slots.compactMap { $0?.instanceID }.forEach(previews.invalidate)
        refreshSlots(to)
        to.missingSlots = from.missingSlots.filter { to.slots[$0.key] == nil }
        copyPreviews(from, to)
        markDirty()
        return true
    }

    func refreshSlots(_ chain: Chain) {
        guard let handle else { return }
        let previous = chain.slots.map { $0?.instanceID }
        chain.slots = chain.slots.indices.map { index in
            var info = SISlotInfo()
            guard si_engine_get_slot_info(handle, chain.id, Int32(index), &info), info.occupied else { return nil }
            return Slot(pluginIdentifier: cString(info.plugin_identifier), name: cString(info.plugin_name), format: formatName(cString(info.format)),
                        bypassed: info.bypassed, deactivated: info.deactivated, instanceID: si_engine_get_slot_instance_id(handle, chain.id, Int32(index)),
                        latencySamples: info.latency_samples, latencyMs: info.latency_ms, hasEditor: info.has_editor)
        }
        if !chain.missingSlots.isEmpty {
            let missing = chain.missingSlots.filter { chain.slots[$0.key] == nil }
            if missing.count != chain.missingSlots.count { chain.missingSlots = missing }
        }
        if previous != chain.slots.map({ $0?.instanceID }) { graphRevision &+= 1 }
    }

    func clearMissingSlot(_ chain: Chain, index: Int) {
        guard !showMode, chain.slots.indices.contains(index), chain.missingSlots[index] != nil,
              loadingSlots[SlotAddress(chain: chain.id, index: Int32(index))] == nil else { return }
        let before = slotUndoSnapshot([chain], index: Int32(index))
        defer { recordSlotUndo("Remove Missing Plugin", before: before) }
        chain.missingSlots.removeValue(forKey: index)
        markDirty()
    }

    func load(_ plugin: Plugin, into address: SlotAddress, reportError: Bool = true) -> Bool {
        guard !showMode else { return false }
        guard let handle, let chain = chains.first(where: { $0.id == address.chain }) else { return false }
        var message = [CChar](repeating: 0, count: 512)
        guard loadingSlots[address] == nil, chain.slots.indices.contains(Int(address.index)) else { return false }
        let before = slotUndoSnapshot([chain], index: address.index)
        if let before, !allowRackDestruction(before.values, actionDescription: "Load Plugin") { return false }
        defer { recordSlotUndo("Load Plugin", before: before) }
        let old = chain.slots[Int(address.index)]
        if old != nil { windows.close(address) }
        let result = si_engine_load_plugin(handle, address.chain, address.index, plugin.id, &message, Int32(message.count))
        defer { refreshLoadDiagnostics() }
        guard result == 0 else {
            if reportError { error = message[0] == 0 ? "Could not load \(plugin.name)." : String(cString: message) }
            return false
        }
        if let old { previews.invalidate(old.instanceID) }
        refreshSlots(chain)
        markDirty()
        return true
    }

    func loadAsync(_ plugin: Plugin, into address: SlotAddress, openEditor: Bool = true,
                   propagateLink: Bool = true) {
        let undoBatch = rackUndo.isRecording(on: self) ? RackLoadUndo() : nil
        startAsyncLoad(plugin, into: address, openEditor: openEditor, propagateLink: propagateLink, undoBatch: undoBatch)
    }

    private func startAsyncLoad(_ plugin: Plugin, into address: SlotAddress, openEditor: Bool,
                                propagateLink: Bool, undoBatch: RackLoadUndo?) {
        guard !showMode else { return }
        guard let handle, loadingSlots[address] == nil,
              let chain = chains.first(where: { $0.id == address.chain }),
              chain.slots.indices.contains(Int(address.index)) else { return }

        let oldSlot = chain.slots[Int(address.index)]
        let oldInstanceID = oldSlot?.instanceID
        let before = undoBatch.map { _ in captureRackSlot(chain, index: address.index) }
        if let before, before.stateReadFailed {
            reportRackWarnings(["Load cancelled: failed to read current state for \(oldSlot?.name ?? chain.name)."])
            return
        }
        if oldInstanceID != nil { windows.close(address) }
        let box = AsyncLoadBox(engine: self, address: address, pluginName: plugin.name,
                               oldInstanceID: oldInstanceID, oldPluginIdentifier: oldSlot?.pluginIdentifier,
                               propagatePlugin: propagateLink ? plugin : nil, openEditor: openEditor,
                               undoBatch: undoBatch,
                               undoBefore: before)
        let context = Unmanaged.passRetained(box).toOpaque()
        activeLoadTokens[address] = box.token
        pendingLoadContexts[box.token] = context
        loadingSlots[address] = plugin.name

        let accepted = si_engine_load_plugin_async(handle, address.chain, address.index, plugin.id, { context, _, _, result, message in
            guard let context else { return }
            let box = Unmanaged<AsyncLoadBox>.fromOpaque(context).takeRetainedValue()
            let errorMessage = message.map { String(cString: $0) } ?? ""
            MainActor.assumeIsolated {
                box.engine?.finishAsyncLoad(box, result: result, errorMessage: errorMessage)
            }
        }, context)
        if !accepted {
            pendingLoadContexts.removeValue(forKey: box.token)
            Unmanaged<AsyncLoadBox>.fromOpaque(context).release()
            activeLoadTokens.removeValue(forKey: address)
            clearLoadingSlot(address)
            refreshLoadDiagnostics()
            error = "Could not start loading \(plugin.name)."
            return
        }
    }

    private func finishAsyncLoad(_ box: AsyncLoadBox, result: Int32, errorMessage: String) {
        pendingLoadContexts.removeValue(forKey: box.token)
        defer { refreshLoadDiagnostics() }
        guard activeLoadTokens[box.address] == box.token else { return }
        activeLoadTokens.removeValue(forKey: box.address)
        clearLoadingSlot(box.address)

        guard result != -2 else { return }
        guard result == 0 else {
            error = errorMessage.isEmpty ? "Could not load \(box.pluginName)." : errorMessage
            return
        }
        if let oldID = box.oldInstanceID { previews.invalidate(oldID) }
        guard let chain = chains.first(where: { $0.id == box.address.chain }) else { return }
        refreshSlots(chain)
        markDirty()
        if let batch = box.undoBatch, let before = box.undoBefore {
            let address = PersistentSlotAddress(chain, box.address.index)
            batch.append((address, before, nil), title: "Load Plugin", engine: self)
        }
        if let plugin = box.propagatePlugin {
            let slotIndex = Int(box.address.index)
            for peer in linkedPeers(of: chain, when: \.inserts) {
                guard peer.slots.indices.contains(slotIndex) else { continue }
                let peerSlot = peer.slots[slotIndex]
                // Preserve missing placeholders and unrelated plugins on linked peers.
                let canPropagate = peer.missingSlots[slotIndex] == nil
                    && (peerSlot == nil || (box.oldPluginIdentifier != nil && peerSlot?.pluginIdentifier == box.oldPluginIdentifier))
                if canPropagate {
                    startAsyncLoad(plugin, into: SlotAddress(chain: peer.id, index: box.address.index),
                                   openEditor: false, propagateLink: false, undoBatch: box.undoBatch)
                }
            }
        }
        if box.openEditor, let instanceID = chain.slots[Int(box.address.index)]?.instanceID {
            DispatchQueue.main.async { [weak self, weak chain] in
                guard let self, let chain, self.chains.contains(where: { $0 === chain }),
                      chain.slots[Int(box.address.index)]?.instanceID == instanceID else { return }
                self.openEditorIfAvailable(box.address, in: chain)
            }
        }
    }

    func clearLoadingSlot(_ address: SlotAddress) {
        if loadingSlots[address] != nil { loadingSlots.removeValue(forKey: address) }
        if activeSlotLoads[address] != nil { activeSlotLoads.removeValue(forKey: address) }
    }

    func moveSlot(from: SlotAddress, to: SlotAddress) -> Bool {
        guard !showMode else { return false }
        guard from != to, let handle, loadingSlots[from] == nil, loadingSlots[to] == nil,
              let source = chains.first(where: { $0.id == from.chain }),
              let destination = chains.first(where: { $0.id == to.chain }),
              source.slots.indices.contains(Int(from.index)),
              source.slots[Int(from.index)] != nil,
              destination.slots.indices.contains(Int(to.index)) else { return false }
        if from.chain == to.chain {
            let blocked = linkedOrderBlockedPeers(from: from, to: to, chain: source, reorder: false)
            guard blocked.isEmpty else {
                error = "Wait for plugins to finish loading on \(blocked.joined(separator: ", "))."
                return false
            }
        }
        guard si_engine_move_slot(handle, from.chain, from.index, to.chain, to.index) else {
            error = "Could not move the plugin."
            return false
        }
        swapMissingSlots(from: source, fromIndex: Int(from.index), to: destination, toIndex: Int(to.index))
        refreshSlots(source)
        let synced: Bool
        if source === destination {
            synced = syncLinkedSlotOrder(from: from, to: to, chain: source, reorder: false)
        } else {
            refreshSlots(destination)
            synced = true
        }
        windows.reconcile()
        guard synced else { return false }
        markDirty()
        recordSlotOrderUndo(source: source, destination: destination, from: from.index, to: to.index, reorder: false)
        return true
    }

    func unload(_ address: SlotAddress, chain: Chain, propagateLink: Bool = true) {
        guard !showMode else { return }
        let index = Int(address.index)
        guard let handle, loadingSlots[address] == nil, chain.slots.indices.contains(index) else { return }
        let removed = chain.slots[index]
        if removed == nil, chain.missingSlots[index] != nil {
            clearMissingSlot(chain, index: index)
            return
        }
        let peers = propagateLink && removed != nil ? linkedPeers(of: chain, when: \.inserts).filter {
            $0.slots[index]?.pluginIdentifier == removed?.pluginIdentifier
        } : []
        let before = slotUndoSnapshot([chain] + peers, index: address.index)
        if let before, !allowRackDestruction(before.values, actionDescription: "Unload Plugin") { return }
        defer { recordSlotUndo("Unload Plugin", before: before) }
        windows.close(address)
        if si_engine_unload_plugin(handle, address.chain, address.index) {
            if let removed { previews.invalidate(removed.instanceID) }
            refreshSlots(chain)
            markDirty()
            rackUndo.withoutRecording {
                for peer in peers {
                    unload(SlotAddress(chain: peer.id, index: address.index), chain: peer, propagateLink: false)
                }
            }
        }
        else { error = "Could not unload the plugin." }
    }

    func clearSlots(in chain: Chain) {
        guard !showMode else { return }
        guard let handle, !loadingSlots.keys.contains(where: { $0.chain == chain.id }) else { return }
        let before = slotUndoSnapshot([chain])
        if let before, !allowRackDestruction(before.values, actionDescription: "Clear Plugins") { return }
        defer { recordSlotUndo("Clear Plugins", before: before) }
        windows.close(chain: chain.id)
        for index in chain.slots.indices where chain.slots[index] != nil {
            if let old = chain.slots[index] { previews.invalidate(old.instanceID) }
            if si_engine_unload_plugin(handle, chain.id, Int32(index)) { markDirty() }
        }
        if !chain.missingSlots.isEmpty {
            chain.missingSlots.removeAll()
            markDirty()
        }
        refreshSlots(chain)
    }

    func captureOpenPreviews() {
        windows.captureVisibleEditors()
    }

    func openPluginManager() {
        guard !showMode else { return }
        if picking == nil { showingPluginManager = true }
    }

    func setSlotBypass(_ address: SlotAddress, chain: Chain, bypassed: Bool, propagateLink: Bool = true) {
        let index = Int(address.index)
        guard let handle, loadingSlots[address] == nil, chain.slots.indices.contains(index) else { return }
        let pluginID = chain.slots[index]?.pluginIdentifier
        let before = slotControlSnapshot(chain, index: address.index, linked: propagateLink, power: false)
        defer { recordSlotControlUndo(before: before, power: false) }
        if si_engine_set_slot_bypass(handle, address.chain, address.index, bypassed) {
            refreshSlots(chain)
            markDirty()
            rackUndo.withoutRecording {
                if propagateLink, let pluginID {
                    for peer in linkedPeers(of: chain, when: \.inserts) where peer.slots[index]?.pluginIdentifier == pluginID {
                        setSlotBypass(SlotAddress(chain: peer.id, index: address.index), chain: peer,
                                      bypassed: bypassed, propagateLink: false)
                    }
                }
            }
        }
        else { error = "Could not change plugin bypass." }
    }

    func setSlotDeactivated(_ address: SlotAddress, chain: Chain, deactivated: Bool, propagateLink: Bool = true) {
        let index = Int(address.index)
        guard !showMode, let handle, loadingSlots[address] == nil, chain.slots.indices.contains(index),
              let pluginID = chain.slots[index]?.pluginIdentifier else { return }
        let before = slotControlSnapshot(chain, index: address.index, linked: propagateLink, power: true)
        defer { recordSlotControlUndo(before: before, power: true) }
        if si_engine_set_slot_deactivated(handle, address.chain, address.index, deactivated) {
            refreshSlots(chain)
            poll()
            markDirty()
            rackUndo.withoutRecording {
                if propagateLink {
                    for peer in linkedPeers(of: chain, when: \.inserts) where peer.slots[index]?.pluginIdentifier == pluginID {
                        setSlotDeactivated(SlotAddress(chain: peer.id, index: address.index), chain: peer,
                                           deactivated: deactivated, propagateLink: false)
                    }
                }
            }
        } else { error = "Could not change plugin power." }
    }

    func toggleEditor(_ address: SlotAddress, chain: Chain) {
        if openEditors.contains(address) {
            windows.closeInteractive(address)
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
        guard loadingSlots[address] == nil, chain.slots.indices.contains(index),
              chain.slots[index]?.hasEditor == true else { return }
        if !windows.open(address, chain: chain) { error = "Could not open the plugin editor." }
        refreshLoadDiagnostics()
    }

    func updateOpenEditors(_ addresses: Set<SlotAddress>) {
        if openEditors != addresses { openEditors = addresses }
    }

    private func refreshPlugins() {
        guard let handle else { return }
        plugins = (0..<max(0, si_engine_get_plugin_count(handle))).compactMap { index in
            var info = SIPluginInfo()
            guard si_engine_get_plugin_info(handle, index, &info), !info.is_instrument else { return nil }
            return Plugin(id: cString(info.identifier), name: cString(info.name),
                          manufacturer: cString(info.manufacturer), format: formatName(cString(info.format)),
                          category: cString(info.category))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func clearPluginBlacklist() -> Bool {
        guard !showMode, !scanning, let handle else { return false }
        guard si_engine_clear_plugin_blacklist(handle) else { return false }
        blacklistedCount = max(0, si_engine_get_blacklist_count(handle))
        return true
    }

    func scan(rescanAll: Bool = false) {
        guard !showMode else { return }
        guard let handle, !scanning else { return }
        let includeAU = AppPreferences.scanIncludeAU
        let includeVST3 = AppPreferences.scanIncludeVST3
        guard includeAU || includeVST3 else {
            finishScan(error: "Enable AudioUnit (AU) or VST3 in Settings before scanning.")
            return
        }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/StageInsertScanner")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            finishScan(error: "The StageInsertScanner helper is missing or not executable.")
            return
        }
        if rescanAll {
            guard clearPluginBlacklist() else {
                finishScan(error: "Could not clear the plugin blacklist.")
                return
            }
            guard si_engine_clear_plugin_cache(handle) else {
                finishScan(error: "Could not clear the plugin cache.")
                return
            }
            refreshPlugins()
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("stageinsert-\(UUID())", isDirectory: true)
        scanDirectory = directory
        let manifest = directory.appendingPathComponent("manifest.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let count = si_engine_write_scan_manifest(handle, includeAU, includeVST3, rescanAll, manifest.path)
            guard count >= 0 else {
                finishScan(error: "Could not create the plugin scan manifest.")
                return
            }
            if count == 0 {
                reloadScanResults(handle)
                finishScan()
                return
            }
            if !rescanAll {
                reloadScanResults(handle)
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
            scanCompleted = 0
            scanTotal = scanCandidates.count
            scanCurrentItem = scanCandidateLabel(at: 0)
            lastLiveScanReload = ProcessInfo.processInfo.systemUptime
            launchScanner(helper, at: 0)
        } catch {
            finishScan(error: error.localizedDescription)
        }
    }

    func stopScan() {
        guard scanning else { return }
        let done = scanCompleted
        let total = scanTotal
        let process = scanRun?.process
        stopScanRun()
        if let process, process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        if let handle { reloadScanResults(handle) }
        finishScan(stoppedAt: (done, total))
    }

    private func scanCandidateLabel(at index: Int) -> String {
        guard scanCandidates.indices.contains(index) else { return "" }
        let candidate = scanCandidates[index]
        let raw = candidate.identifier
        let tail = (raw as NSString).lastPathComponent
        let clean = tail.isEmpty ? raw : tail
        return "\(formatName(candidate.format)): \(clean)"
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
        scanCompleted = index
        scanTotal = scanCandidates.count
        scanCurrentItem = scanCandidateLabel(at: index)
        scanStatus = "Scanning \(index)/\(scanCandidates.count)"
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
            scanCompleted = run.completed
            scanTotal = scanCandidates.count
            scanCurrentItem = scanCandidateLabel(at: run.completed)
            scanStatus = "Scanning \(run.completed)/\(scanCandidates.count)"
            armScanWatchdog(for: process)
            let now = ProcessInfo.processInfo.systemUptime
            if let handle, now - lastLiveScanReload >= 0.45 || run.completed == scanCandidates.count {
                lastLiveScanReload = now
                reloadScanResults(handle)
            }
        }
    }

    private func scanWatchdogTimeout(for index: Int) -> TimeInterval {
        let timeouts = AppPreferences.scanTimeoutProfile.timeouts
        guard scanCandidates.indices.contains(index) else { return timeouts.au }
        let candidate = scanCandidates[index]
        guard candidate.format == "VST3" else { return timeouts.au }
        if candidate.identifier.localizedCaseInsensitiveContains("waveshell")
            || candidate.identifier.localizedCaseInsensitiveContains("shell") {
            return max(180, timeouts.vst3)
        }
        return timeouts.vst3
    }

    private func armScanWatchdog(for process: Process) {
        scanWatchdog?.invalidate()
        let timeout = scanWatchdogTimeout(for: scanRun?.completed ?? 0)
        let watchdog = Timer(timeInterval: timeout, repeats: false) { [weak self, weak process] _ in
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

    private func finishScan(error message: String? = nil, stoppedAt: (Int, Int)? = nil) {
        if let scanDirectory { try? FileManager.default.removeItem(at: scanDirectory) }
        scanDirectory = nil
        scanCandidates = []
        scanning = false
        scanCompleted = 0
        scanTotal = 0
        scanCurrentItem = ""
        if let message {
            scanStatus = "Scan failed."
            error = message
        } else if let (done, total) = stoppedAt {
            scanStatus = "Stopped at \(done)/\(total) — Scan New resumes"
        } else {
            scanStatus = blacklistedCount > 0
                ? "\(plugins.count) plugins (\(blacklistedCount) skipped)"
                : "\(plugins.count) plugins ready"
        }
    }
}
