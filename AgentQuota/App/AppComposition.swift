import Foundation

/// Builds the app's object graph from concrete providers and infrastructure.
final class AppComposition {
    static let defaultRefreshInterval: Duration = .seconds(5 * 60)

    let coordinator: QuotaCoordinator
    let claudeIntegration: ClaudeStatusLineInstaller
    let isTestHost: Bool

    /// `makeProviders` builds the providers in their default order and is replaceable in tests.
    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        makeProviders: @MainActor (ExecutableLocator, ClaudeStatusLineInstaller) -> [any QuotaProvider] =
            AppComposition.liveProviders,
    ) {
        isTestHost = Self.isTestHost(environment: environment)
        let locator = ExecutableLocator(configuration: .live(environment: environment))
        let installer = ClaudeStatusLineInstaller.live(environment: environment)
        claudeIntegration = installer
        coordinator = QuotaCoordinator(registry: ProviderRegistry(providers: makeProviders(locator, installer)))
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

    /// Starts background refreshing, unless the app was launched only to host tests, where running
    /// the user's agent CLIs would be a side effect of the test run.
    func start() {
        guard !isTestHost else { return }
        coordinator.startAutoRefresh(every: Self.defaultRefreshInterval)
    }

    /// Whether the process was launched by Xcode to host a test bundle.
    nonisolated static func isTestHost(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }
}
