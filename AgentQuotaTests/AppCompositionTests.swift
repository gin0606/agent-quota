import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct AppCompositionTests {
    @Test func detectsThatTheseTestsRunInsideATestHost() {
        #expect(AppComposition.isTestHost(environment: ProcessInfo.processInfo.environment))
    }

    @Test func doesNotTreatAnOrdinaryLaunchAsATestHost() {
        #expect(!AppComposition.isTestHost(environment: ["PATH": "/usr/bin:/bin", "HOME": "/Users/someone"]))
    }

    /// Providers that count their fetches instead of running a CLI.
    private func countingProviders(
        _ fetches: LockedValue<Int>
    ) -> @MainActor @Sendable (ExecutableLocator, ClaudeStatusLineInstaller) -> [any QuotaProvider] {
        { _, _ in
            [
                FakeProvider("agy") {
                    fetches.update { $0 += 1 }
                    return .failure(.notInstalled)
                }
            ]
        }
    }

    @Test func doesNotStartRefreshingInsideATestHost() async throws {
        let fetches = LockedValue(0)
        // Built with the default environment, as the app builds it.
        let composition = AppComposition(makeProviders: countingProviders(fetches))

        composition.start()

        #expect(composition.isTestHost)
        #expect(composition.coordinator.autoRefreshInterval == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetches.value == 0)
    }

    @Test func startsRefreshingOutsideATestHost() async throws {
        let home = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.AppComposition")

        let fetches = LockedValue(0)
        let composition = AppComposition(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            userDefaults: storage.defaults,
            makeProviders: countingProviders(fetches),
        )

        composition.start()

        #expect(composition.coordinator.autoRefreshInterval == .seconds(300))
        try await waitUntil("the first refresh runs") { fetches.value == 1 }
        composition.coordinator.stopAutoRefresh()
    }

    @Test func respectsPersistedManualRefreshIntervalOnStartAndLoadsInitialClaudeStatus() async throws {
        let home = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.AppComposition")

        let preInstalled = ClaudeStatusLineInstaller.live(environment: ["HOME": home.path])
        _ = try await preInstalled.install()

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [.agy])
        store.setRefreshInterval(.manual)

        let fetches = LockedValue(0)
        let composition = AppComposition(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            userDefaults: storage.defaults,
            makeProviders: countingProviders(fetches),
        )

        composition.start()

        #expect(composition.coordinator.autoRefreshInterval == nil)
        try await waitUntil("initial Claude integration status loads on start") {
            composition.settingsViewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: false)
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(fetches.value == 0)
    }

    @Test func wiresSettingsViewModelAndPopoverViewModelToSharedClaudeInstallerAndCoordinator() async throws {
        let home = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.AppComposition")

        let composition = AppComposition(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            userDefaults: storage.defaults,
        )

        #expect(composition.settingsViewModel.cliAgents.map(\.id) == [.agy, .codex])

        await composition.settingsViewModel.enableClaudeIntegration()
        #expect(composition.settingsViewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: false))
        #expect(composition.coordinator.states[.claude]?.issue == .waitingForData)
        #expect(composition.popoverViewModel.agentStates.first { $0.agentID == .claude }?.issue == .waitingForData)
        #expect(composition.coordinator.states[.agy]?.isAwaitingFirstResult == true)
        #expect(composition.coordinator.states[.codex]?.isAwaitingFirstResult == true)
    }

    @Test func registersDefaultProvidersWithSharedClaudeIntegration() async throws {
        let home = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.AppComposition")
        let composition = AppComposition(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            userDefaults: storage.defaults,
            variant: .release,
        )

        #expect(composition.coordinator.descriptors.map(\.id) == [.agy, .claude, .codex])
        #expect(composition.coordinator.descriptors.first { $0.id == .claude }?.sourceKind == .passive)
        #expect(composition.coordinator.descriptors.first { $0.id == .codex }?.sourceKind == .polled)

        let expectedClaudeDir = home.url.appendingPathComponent(".claude", isDirectory: true)
        let expectedSupportDir =
            home.url
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AgentQuota", isDirectory: true)
        #expect(
            composition.claudeIntegration.settingsFileURL == expectedClaudeDir.appendingPathComponent("settings.json")
        )
        #expect(
            composition.claudeIntegration.rateLimitsFileURL
                == expectedSupportDir.appendingPathComponent("claude-rate-limits.json")
        )

        await composition.coordinator.reloadPassiveSources()
        #expect(composition.coordinator.states[.claude]?.issue == .notConnected)

        _ = try await composition.claudeIntegration.install()
        #expect(FileManager.default.fileExists(atPath: expectedClaudeDir.appendingPathComponent("settings.json").path))
        #expect(
            FileManager.default.fileExists(
                atPath: expectedSupportDir.appendingPathComponent("claude-statusline-wrapper.sh").path
            )
        )
        #expect(
            FileManager.default.fileExists(
                atPath: expectedSupportDir.appendingPathComponent("claude-statusline-state.json").path
            )
        )

        await composition.coordinator.reloadPassiveSources()
        #expect(composition.coordinator.states[.claude]?.issue == .waitingForData)
    }

    @Test func developmentBuildLeavesTheReleaseClaudeIntegrationUntouched() async throws {
        let home = try TemporaryDirectory()
        let environment = ["HOME": home.path]
        let release = ClaudeStatusLineInstaller.live(environment: environment, variant: .release)
        let development = ClaudeStatusLineInstaller.live(environment: environment, variant: .development)
        _ = try await release.install()
        let releaseSettings = try Data(contentsOf: release.settingsFileURL)

        #expect(await development.status() == .notInstalled)
        _ = try await development.install()

        #expect(await development.status() == .installed(wrapsExistingCommand: false))
        #expect(await release.status() == .installed(wrapsExistingCommand: false))
        #expect(try Data(contentsOf: release.settingsFileURL) == releaseSettings)

        _ = try await development.uninstall()
        #expect(await release.status() == .installed(wrapsExistingCommand: false))
        #expect(try Data(contentsOf: release.settingsFileURL) == releaseSettings)
    }

    @Test func testsRunAsTheDevelopmentVariant() {
        #expect(AppVariant.current == .development)
        #expect(Bundle.main.bundleIdentifier == "me.gin0606.AgentQuota.dev")
    }

    @Test func sharesSingleClaudeInstallerInstanceAcrossCompositionAndProvider() throws {
        let home = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.AppComposition")

        let capturedInstaller = LockedValue<ClaudeStatusLineInstaller?>(nil)
        let capturedProvider = LockedValue<ClaudeQuotaProvider?>(nil)
        let wiredComposition = AppComposition(
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            userDefaults: storage.defaults,
        ) { locator, installer in
            capturedInstaller.set(installer)
            let providers = AppComposition.liveProviders(locator: locator, claudeIntegration: installer)
            capturedProvider.set(providers.first { $0.descriptor.id == .claude } as? ClaudeQuotaProvider)
            return providers
        }
        let passedInstaller = try #require(capturedInstaller.value)
        let claudeProvider = try #require(capturedProvider.value)
        let providerInstaller = try #require(claudeProvider.integration as? ClaudeStatusLineInstaller)
        #expect(passedInstaller.serializerID == wiredComposition.claudeIntegration.serializerID)
        #expect(providerInstaller.serializerID == wiredComposition.claudeIntegration.serializerID)
    }
}
