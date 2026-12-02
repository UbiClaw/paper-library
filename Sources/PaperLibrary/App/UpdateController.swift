import AppKit
#if canImport(AppUpdates)
import AppUpdates
#endif
import Combine
import Sparkle

@MainActor
final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdateController()

    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = true
    private var started = false
    private var observers: Set<AnyCancellable> = []
    private var installationTask: Task<Void, Never>?
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )

    var isPackagedApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String
    }

    func start() {
        guard !started else { return }
        started = true
        let updater = updaterController.updater
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        guard isPackagedApp else { return }
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &observers)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.automaticallyChecksForUpdates = $0 }
            .store(in: &observers)
        do {
            try UpdatePolicy.start(updater)
        } catch {
            observers.removeAll()
            started = false
        }
    }

    func checkForUpdates() {
        start()
        guard started, isPackagedApp else { return }
        updaterController.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updaterController.updater.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postponeInstallationIfBusy(installHandler)
    }

    func postponeInstallationIfBusy(_ installHandler: @escaping () -> Void) -> Bool {
        // Finish in-app edits/setup before Sparkle replaces the running app.
        guard hasActiveLibraryTask else { return false }
        installationTask?.cancel()
        installationTask = Task { [weak self] in
            while let self, self.hasActiveLibraryTask, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            installHandler()
        }
        return true
    }

    private var hasActiveLibraryTask: Bool {
        let library = LibraryStore.shared
        return library.isSettingUpAutomation || library.isRunningLibraryCommand || library.isLoading
    }
}
