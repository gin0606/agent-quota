import AppKit
import Foundation

/// Builds the app's object graph from concrete providers and infrastructure.
final class AppComposition {
    let settingsStore: SettingsStore
    let coordinator: QuotaCoordinator
    let claudeIntegration: ClaudeStatusLineInstaller
    let loginItemController: any LoginItemControlling
    let popoverViewModel: PopoverViewModel
    let settingsViewModel: SettingsViewModel
    let isTestHost: Bool

    /// `makeProviders` builds the providers in their default order and is replaceable in tests.
    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        userDefaults: UserDefaults? = nil,
        loginItemController: any LoginItemControlling = LoginItemController(),
        clock: any WallClock = SystemWallClock(),
        variant: AppVariant = .current,
        makeProviders: @MainActor (ExecutableLocator, ClaudeStatusLineInstaller) -> [any QuotaProvider] =
            AppComposition.liveProviders,
        onQuit: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) },
    ) {
        let runningInTestHost = Self.isTestHost(environment: environment)
        isTestHost = runningInTestHost

        let locator = ExecutableLocator(configuration: .live(environment: environment))
        let installer = ClaudeStatusLineInstaller.live(environment: environment, clock: clock, variant: variant)
        claudeIntegration = installer
        self.loginItemController = loginItemController

        let registry = ProviderRegistry(providers: makeProviders(locator, installer))
        let registeredIDs = registry.descriptors.map(\.id)

        let resolvedUserDefaults: UserDefaults? =
            if let userDefaults {
                userDefaults
            } else if runningInTestHost {
                nil
            } else {
                .standard
            }

        if let resolvedUserDefaults {
            settingsStore = SettingsStore(userDefaults: resolvedUserDefaults, registeredAgentIDs: registeredIDs)
        } else {
            settingsStore = SettingsStore(registeredAgentIDs: registeredIDs)
        }

        coordinator = QuotaCoordinator(
            registry: registry,
            settingsStore: settingsStore,
            clock: clock,
        )
        let selectedAgentPersistence = resolvedUserDefaults.map { defaults in
            UserDefaultsSelectedAgentPersistence(userDefaults: defaults)
        }
        popoverViewModel = PopoverViewModel(
            coordinator: coordinator,
            clock: clock,
            selectedAgentPersistence: selectedAgentPersistence,
            onQuit: onQuit,
        )
        settingsViewModel = SettingsViewModel(
            settingsStore: settingsStore,
            coordinator: coordinator,
            loginItemController: loginItemController,
            claudeIntegration: installer,
        )
    }

    static func liveProviders(
        locator: ExecutableLocator,
        claudeIntegration: ClaudeStatusLineInstaller,
    ) -> [any QuotaProvider] {
        [
            AgyQuotaProvider(locator: locator),
            ClaudeQuotaProvider(installer: claudeIntegration),
            CodexQuotaProvider(locator: locator),
        ]
    }

    /// Starts background refreshing according to persisted settings and loads initial external
    /// integration state, unless the app was launched only to host tests.
    func start() {
        guard !isTestHost else { return }
        coordinator.startAutoRefresh()
        Task { [weak settingsViewModel] in
            await settingsViewModel?.reloadExternalState()
        }
    }

    /// Whether the process was launched by Xcode to host a test bundle.
    nonisolated static func isTestHost(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }
}
