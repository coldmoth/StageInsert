import Combine
import Foundation
import Sparkle

@MainActor
final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = false {
        didSet {
            guard let updater = controller?.updater,
                  updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }
    @Published private(set) var isConfigured = false
    @Published private(set) var status: String?
    @Published private(set) var hasPostponedRelaunch = false
    @Published private(set) var hasAvailableUpdate = false
    private(set) var isInstalling = false

    weak var engine: EngineController?
    private var controller: SPUStandardUpdaterController?
    private var availability: AnyCancellable?
    private var postponedRelaunch: (() -> Void)?

    private var showMode: Bool {
        engine?.showMode == true
    }

    private var live: Bool {
        showMode || engine?.audio.is_running == true
    }

    func start() {
        guard controller == nil else { return }
        isConfigured = ["SUPublicEDKey", "SUFeedURL"].allSatisfy {
            guard let value = Bundle.main.object(forInfoDictionaryKey: $0) as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard isConfigured else { return }

        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: self)
        self.controller = controller
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        availability = controller.updater.publisher(for: \.canCheckForUpdates)
            .removeDuplicates()
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
        controller.startUpdater()
    }

    func checkForUpdates() {
        guard engine?.showMode != true else {
            status = "Updates are locked in Show Mode."
            return
        }
        guard canCheckForUpdates else { return }
        status = nil
        controller?.checkForUpdates(nil)
    }

    func resumeRelaunch() {
        guard !showMode, let install = postponedRelaunch else { return }
        postponedRelaunch = nil
        hasPostponedRelaunch = false
        status = nil
        install()
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try checkLiveSafety(for: updateCheck)
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        // Audio or Show Mode can become active while a background request is in flight.
        try checkLiveSafety(for: updateCheck)
    }

    private func checkLiveSafety(for updateCheck: SPUUpdateCheck) throws {
        if engine?.showMode == true || (updateCheck != .updates && live) {
            throw NSError(domain: "org.stageinsert.StageInsert.Updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Update check deferred while Show Mode or live audio is active."])
        }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard showMode else { return false }
        postponedRelaunch = installHandler
        hasPostponedRelaunch = true
        status = "Update ready. Unlock Show Mode to restart and install it."
        return true
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        isInstalling = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        isInstalling = false
        if hasPostponedRelaunch {
            postponedRelaunch = nil
            hasPostponedRelaunch = false
            status = nil
        }
        if updateCheck == .updates { status = error?.localizedDescription }
    }

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Sparkle can present scheduled alerts later, after the rack has gone live.
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                  forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        MainActor.assumeIsolated { hasAvailableUpdate = !handleShowingUpdate }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { hasAvailableUpdate = false }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { hasAvailableUpdate = false }
    }
}
