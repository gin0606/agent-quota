import Foundation
import Testing

@testable import AgentQuota

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsViewModelClaudeIntegrationTests {
    private let agy = AgentID(rawValue: "agy")
    private let claude = AgentID(rawValue: "claude")
    private let codex = AgentID(rawValue: "codex")

    private struct IsolatedEnvironment {
        let tempDir: TemporaryDirectory
        let storage: IsolatedUserDefaults
        let installer: ClaudeStatusLineInstaller
        let coordinator: QuotaCoordinator
        let viewModel: SettingsViewModel
    }

    private func makeIntegratedEnvironment() throws -> IsolatedEnvironment {
        let tempDir = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsVMClaude")
        let installer = ClaudeStatusLineInstaller(
            claudeDirectoryURL: tempDir.url.appendingPathComponent(".claude", isDirectory: true),
            supportDirectoryURL: tempDir.url.appendingPathComponent("support", isDirectory: true),
        )
        let locator = ExecutableLocator(
            configuration: .init(
                environment: ["PATH": "/usr/bin:/bin", "HOME": tempDir.path],
                standardDirectories: [],
            )
        )
        let registry = ProviderRegistry(providers: [
            AgyQuotaProvider(locator: locator),
            ClaudeQuotaProvider(installer: installer),
            CodexQuotaProvider(locator: locator),
        ])
        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: registry.descriptors.map(\.id))
        let coordinator = QuotaCoordinator(registry: registry, settingsStore: store)
        let viewModel = SettingsViewModel(
            settingsStore: store,
            coordinator: coordinator,
            loginItemController: MockLoginItemController(),
            claudeIntegration: installer,
        )
        return IsolatedEnvironment(
            tempDir: tempDir,
            storage: storage,
            installer: installer,
            coordinator: coordinator,
            viewModel: viewModel,
        )
    }

    @Test func syncsClaudeInstallAndUninstallToCoordinatorWithoutPollingCLIs() async throws {
        let env = try makeIntegratedEnvironment()

        await env.viewModel.reloadExternalState()
        #expect(env.viewModel.claudeIntegrationStatus == .notInstalled)
        #expect(env.coordinator.states[claude]?.issue == .notConnected)
        #expect(env.coordinator.states[agy]?.isAwaitingFirstResult == true)
        #expect(env.coordinator.states[codex]?.isAwaitingFirstResult == true)

        await env.viewModel.enableClaudeIntegration()
        #expect(!env.viewModel.isUpdatingClaudeIntegration)
        #expect(env.viewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: false))
        #expect(env.viewModel.claudeIntegrationMessage == nil)
        #expect(env.coordinator.states[claude]?.issue == .waitingForData)
        #expect(env.coordinator.states[agy]?.isAwaitingFirstResult == true)
        #expect(env.coordinator.states[codex]?.isAwaitingFirstResult == true)

        await env.viewModel.disableClaudeIntegration()
        #expect(env.viewModel.claudeIntegrationStatus == .notInstalled)
        #expect(!env.viewModel.isClaudeIntegrationError)
        #expect(env.viewModel.claudeIntegrationMessage != nil)
        #expect(env.coordinator.states[claude]?.issue == .notConnected)
        #expect(env.coordinator.states[agy]?.isAwaitingFirstResult == true)
        #expect(env.coordinator.states[codex]?.isAwaitingFirstResult == true)
    }

    @Test func syncsExternallyModifiedClaudeCleanupAndReEnableToCoordinator() async throws {
        let env = try makeIntegratedEnvironment()

        await env.viewModel.enableClaudeIntegration()
        #expect(env.coordinator.states[claude]?.issue == .waitingForData)

        let externalJSON = #"{"statusLine":{"type":"command","command":"echo custom-line"},"theme":"dark"}"#
        try Data(externalJSON.utf8).write(to: env.installer.settingsFileURL)

        await env.viewModel.reloadExternalState()
        #expect(env.viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: "echo custom-line"))
        #expect(env.coordinator.states[claude]?.issue == .notConnected)

        await env.viewModel.disableClaudeIntegration()
        #expect(env.viewModel.claudeIntegrationStatus == .notInstalled)
        #expect(!env.viewModel.isClaudeIntegrationError)
        #expect(env.viewModel.claudeIntegrationMessage != nil)
        #expect(env.coordinator.states[claude]?.issue == .notConnected)
        let settingsAfterCleanup = try String(contentsOf: env.installer.settingsFileURL, encoding: .utf8)
        #expect(settingsAfterCleanup.contains("echo custom-line"))

        await env.viewModel.enableClaudeIntegration()
        #expect(env.viewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: true))
        #expect(env.coordinator.states[claude]?.issue == .waitingForData)

        let anotherExternalJSON = #"{"statusLine":{"type":"command","command":"echo v2-line"}}"#
        try Data(anotherExternalJSON.utf8).write(to: env.installer.settingsFileURL)
        await env.viewModel.reloadExternalState()
        #expect(env.viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: "echo v2-line"))
        #expect(env.coordinator.states[claude]?.issue == .notConnected)

        await env.viewModel.enableClaudeIntegration()
        #expect(env.viewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: true))
        #expect(env.coordinator.states[claude]?.issue == .waitingForData)
        #expect(env.coordinator.states[agy]?.isAwaitingFirstResult == true)
        #expect(env.coordinator.states[codex]?.isAwaitingFirstResult == true)
    }

    @Test func surfacesClaudeIntegrationErrorsWithoutStuckUpdatingFlag() async throws {
        let env = try makeIntegratedEnvironment()

        try FileManager.default.createDirectory(
            at: env.installer.claudeDirectoryURL,
            withIntermediateDirectories: true,
        )
        try Data("{corrupted-json".utf8).write(to: env.installer.settingsFileURL)

        await env.viewModel.enableClaudeIntegration()

        #expect(!env.viewModel.isUpdatingClaudeIntegration)
        #expect(env.viewModel.isClaudeIntegrationError)
        #expect(env.viewModel.claudeIntegrationMessage != nil)
        #expect(env.viewModel.claudeIntegrationStatus == .notInstalled)
    }

    @Test func surfacesClaudeUninstallErrorWhenManagedStateIsCorrupted() async throws {
        let env = try makeIntegratedEnvironment()

        await env.viewModel.enableClaudeIntegration()
        try Data("{corrupted-state".utf8).write(to: env.installer.stateFileURL)

        await env.viewModel.disableClaudeIntegration()

        #expect(!env.viewModel.isUpdatingClaudeIntegration)
        #expect(env.viewModel.isClaudeIntegrationError)
        #expect(env.viewModel.claudeIntegrationMessage != nil)
        #expect(
            env.viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: env.installer.wrapperCommand)
        )
        #expect(env.coordinator.states[claude]?.issue == .notConnected)
    }
}
