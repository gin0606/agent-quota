import Foundation
import Synchronization
import Testing

@testable import AgentQuota

final class MockLoginItemController: LoginItemControlling {
    private struct State {
        var status: LoginItemStatus
        var statusAfterRegister: LoginItemStatus
        var statusAfterUnregister: LoginItemStatus
        var registerError: (any Error)?
        var unregisterError: (any Error)?
        var registerCalls = 0
        var unregisterCalls = 0
        var openSettingsCalls = 0
    }

    private let state: Mutex<State>

    init(
        status: LoginItemStatus = .notRegistered,
        statusAfterRegister: LoginItemStatus = .enabled,
        statusAfterUnregister: LoginItemStatus = .notRegistered,
        registerError: (any Error)? = nil,
        unregisterError: (any Error)? = nil,
    ) {
        state = Mutex(
            State(
                status: status,
                statusAfterRegister: statusAfterRegister,
                statusAfterUnregister: statusAfterUnregister,
                registerError: registerError,
                unregisterError: unregisterError,
            )
        )
    }

    var status: LoginItemStatus {
        state.withLock { $0.status }
    }

    var registerCalls: Int {
        state.withLock { $0.registerCalls }
    }

    var unregisterCalls: Int {
        state.withLock { $0.unregisterCalls }
    }

    var openSettingsCalls: Int {
        state.withLock { $0.openSettingsCalls }
    }

    func setExternalStatus(_ newStatus: LoginItemStatus) {
        state.withLock { $0.status = newStatus }
    }

    func setRegisterError(_ error: (any Error)?) {
        state.withLock { $0.registerError = error }
    }

    func register() throws {
        try state.withLock { state in
            state.registerCalls += 1
            if let error = state.registerError {
                throw error
            }
            state.status = state.statusAfterRegister
        }
    }

    func unregister() throws {
        try state.withLock { state in
            state.unregisterCalls += 1
            if let error = state.unregisterError {
                throw error
            }
            state.status = state.statusAfterUnregister
        }
    }

    func openSystemSettings() {
        state.withLock { $0.openSettingsCalls += 1 }
    }
}

private final class ControlledClaudeIntegration: ClaudeIntegrationControlling {
    private struct State {
        var pendingStatus: [CheckedContinuation<ClaudeIntegrationStatus, Never>] = []
        var pendingInstall: [CheckedContinuation<ClaudeIntegrationStatus, any Error>] = []
        var statusCalls = 0
        var installCalls = 0
        var uninstallCalls = 0
    }

    private let state = Mutex(State())

    var pendingStatusCount: Int {
        state.withLock { $0.pendingStatus.count }
    }

    var pendingInstallCount: Int {
        state.withLock { $0.pendingInstall.count }
    }

    var statusCalls: Int {
        state.withLock { $0.statusCalls }
    }

    var installCalls: Int {
        state.withLock { $0.installCalls }
    }

    var uninstallCalls: Int {
        state.withLock { $0.uninstallCalls }
    }

    @concurrent
    func status() async -> ClaudeIntegrationStatus {
        await withCheckedContinuation { continuation in
            state.withLock { state in
                state.statusCalls += 1
                state.pendingStatus.append(continuation)
            }
        }
    }

    @concurrent
    func install() async throws -> ClaudeIntegrationStatus {
        try await withCheckedThrowingContinuation { continuation in
            state.withLock { state in
                state.installCalls += 1
                state.pendingInstall.append(continuation)
            }
        }
    }

    @concurrent
    func uninstall() async -> ClaudeIntegrationUninstallResult {
        state.withLock { $0.uninstallCalls += 1 }
        return .restoredSettings
    }

    func resolveStatus(with status: ClaudeIntegrationStatus, at index: Int = 0) {
        state.withLock { $0.pendingStatus.remove(at: index) }.resume(returning: status)
    }

    func resolveInstall(with result: Result<ClaudeIntegrationStatus, any Error>, at index: Int = 0) {
        let continuation = state.withLock { $0.pendingInstall.remove(at: index) }
        switch result {
        case .success(let status):
            continuation.resume(returning: status)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

private struct MockLoginError: LocalizedError {
    let descriptionText: String

    var errorDescription: String? {
        descriptionText
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsViewModelTests {
    private let agy = AgentID(rawValue: "agy")
    private let claude = AgentID(rawValue: "claude")
    private let codex = AgentID(rawValue: "codex")

    private func makeInstaller(in tempDir: TemporaryDirectory) -> ClaudeStatusLineInstaller {
        ClaudeStatusLineInstaller(
            claudeDirectoryURL: tempDir.url.appendingPathComponent(".claude", isDirectory: true),
            supportDirectoryURL: tempDir.url.appendingPathComponent("support", isDirectory: true),
        )
    }

    @Test func reflectsLoginItemAsSingleSourceOfTruthWithoutDuplicatingInUserDefaults() async throws {
        let tempDir = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsVM")

        let loginItem = MockLoginItemController(
            status: .notRegistered,
            statusAfterRegister: .requiresApproval,
            statusAfterUnregister: .notRegistered,
        )
        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        var storeChanges = 0
        let observerID = store.observeChanges { _ in storeChanges += 1 }
        defer { store.removeObserver(observerID) }
        let descriptors = [
            AgentDescriptor(id: agy, displayName: "agy", sourceKind: .polled, defaultExecutableName: "agy"),
            AgentDescriptor(id: claude, displayName: "Claude", sourceKind: .passive),
            AgentDescriptor(id: codex, displayName: "Codex", sourceKind: .polled, defaultExecutableName: "codex"),
        ]
        let viewModel = SettingsViewModel(
            settingsStore: store,
            descriptors: descriptors,
            loginItemController: loginItem,
            claudeIntegration: makeInstaller(in: tempDir),
        )

        #expect(viewModel.loginItemStatus == .notRegistered)
        #expect(!viewModel.isLaunchAtLoginEnabled)
        #expect(viewModel.loginItemErrorMessage == nil)

        viewModel.setLaunchAtLogin(true)
        #expect(loginItem.registerCalls == 1)
        #expect(viewModel.loginItemStatus == .requiresApproval)
        #expect(!viewModel.isLaunchAtLoginEnabled)
        #expect(viewModel.loginItemErrorMessage == nil)
        #expect(storage.defaults.persistentDomain(forName: storage.suiteName) == nil)

        viewModel.openLoginItemsSettings()
        #expect(loginItem.openSettingsCalls == 1)

        loginItem.setExternalStatus(.enabled)
        await viewModel.reloadExternalState()
        #expect(viewModel.loginItemStatus == .enabled)
        #expect(viewModel.isLaunchAtLoginEnabled)

        viewModel.setLaunchAtLogin(false)
        #expect(loginItem.unregisterCalls == 1)
        #expect(viewModel.loginItemStatus == .notRegistered)
        #expect(storage.defaults.persistentDomain(forName: storage.suiteName) == nil)
        #expect(storeChanges == 0)
    }

    @Test func surfacesLoginItemRegistrationErrorAndClearsOnRetryOrExternalChange() async throws {
        let tempDir = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsVM")

        let loginItem = MockLoginItemController(
            status: .notRegistered,
            statusAfterRegister: .notRegistered,
            registerError: MockLoginError(descriptionText: "Signing required for SMAppService"),
        )
        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy])
        let descriptor = AgentDescriptor(
            id: agy,
            displayName: "agy",
            sourceKind: .polled,
            defaultExecutableName: "agy",
        )
        let viewModel = SettingsViewModel(
            settingsStore: store,
            descriptors: [descriptor],
            loginItemController: loginItem,
            claudeIntegration: makeInstaller(in: tempDir),
        )

        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.loginItemStatus == .notRegistered)
        #expect(viewModel.loginItemErrorMessage == "Signing required for SMAppService")

        // Retrying successfully clears the prior error even if status stays unchanged.
        loginItem.setRegisterError(nil)
        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.loginItemErrorMessage == nil)

        // Failing again, then observing external approval clears the error.
        loginItem.setRegisterError(MockLoginError(descriptionText: "Approval pending"))
        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.loginItemErrorMessage == "Approval pending")

        loginItem.setExternalStatus(.enabled)
        await viewModel.reloadExternalState()
        #expect(viewModel.loginItemStatus == .enabled)
        #expect(viewModel.loginItemErrorMessage == nil)
    }

    @Test func exposesOnlyCLICapableAgentsForExecutablePathsAndIgnoresPassiveAgents() throws {
        let tempDir = try TemporaryDirectory()
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsVM")

        let descriptors = [
            AgentDescriptor(id: agy, displayName: "agy", sourceKind: .polled, defaultExecutableName: "agy"),
            AgentDescriptor(id: claude, displayName: "Claude", sourceKind: .passive),
            AgentDescriptor(id: codex, displayName: "Codex", sourceKind: .polled, defaultExecutableName: "codex"),
        ]
        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: descriptors.map(\.id))
        let viewModel = SettingsViewModel(
            settingsStore: store,
            descriptors: descriptors,
            loginItemController: MockLoginItemController(),
            claudeIntegration: makeInstaller(in: tempDir),
        )

        #expect(viewModel.cliAgents.map(\.id) == [agy, codex])
        #expect(viewModel.cliAgents.map(\.displayName) == ["agy", "Codex"])
        #expect(viewModel.cliAgents.map(\.defaultExecutableName) == ["agy", "codex"])

        viewModel.setExecutablePath("/custom/codex", for: codex)
        viewModel.setExecutablePath("/ignored/claude", for: claude)
        #expect(viewModel.executablePath(for: codex) == "/custom/codex")
        #expect(viewModel.executablePath(for: claude) == nil)
        #expect(store.settings.executablePath(for: claude) == nil)

        viewModel.setAgentEnabled(false, for: agy)
        viewModel.setAgentOrder([codex, claude, agy])
        viewModel.moveAgents(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        viewModel.setRefreshInterval(.fifteenMinutes)

        #expect(viewModel.agents.map(\.id) == [agy, codex, claude])
        #expect(viewModel.agents.first { $0.id == agy }?.isEnabled == false)
        #expect(viewModel.refreshInterval == .fifteenMinutes)
    }

    @Test func preventsReEntryWhileUpdatingAndDiscardsStaleReloadExternalStateResults() async throws {
        let integration = ControlledClaudeIntegration()
        let store = SettingsStore(registeredAgentIDs: [claude])
        let callbackCalls = LockedValue(0)
        let viewModel = SettingsViewModel(
            settingsStore: store,
            descriptors: [AgentDescriptor(id: claude, displayName: "Claude", sourceKind: .passive)],
            loginItemController: MockLoginItemController(),
            claudeIntegration: integration,
        ) {
            callbackCalls.update { $0 += 1 }
        }

        let staleReload = Task { await viewModel.reloadExternalState() }
        try await waitUntil("stale reload enters status()") { integration.pendingStatusCount == 1 }

        let failingInstall = Task { await viewModel.enableClaudeIntegration() }
        try await waitUntil("install enters updating state") {
            integration.pendingInstallCount == 1 && viewModel.isUpdatingClaudeIntegration
        }

        await viewModel.enableClaudeIntegration()
        await viewModel.disableClaudeIntegration()
        await viewModel.reloadExternalState()
        #expect(integration.installCalls == 1)
        #expect(integration.uninstallCalls == 0)
        #expect(integration.statusCalls == 1)

        integration.resolveInstall(with: .failure(MockLoginError(descriptionText: "Broken settings.json")))
        try await waitUntil("install catch calls status()") { integration.pendingStatusCount == 2 }
        integration.resolveStatus(with: .externallyModified(currentCommand: "echo broken"), at: 1)
        await failingInstall.value

        #expect(!viewModel.isUpdatingClaudeIntegration)
        #expect(viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: "echo broken"))
        #expect(viewModel.claudeIntegrationMessage == "Broken settings.json")
        #expect(viewModel.isClaudeIntegrationError)
        #expect(callbackCalls.value == 1)

        integration.resolveStatus(with: .notInstalled)
        await staleReload.value

        #expect(viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: "echo broken"))
        #expect(viewModel.claudeIntegrationMessage == "Broken settings.json")
        #expect(viewModel.isClaudeIntegrationError)
        #expect(callbackCalls.value == 1)

        let freshReload = Task { await viewModel.reloadExternalState() }
        try await waitUntil("fresh reload enters status()") { integration.pendingStatusCount == 1 }
        integration.resolveStatus(with: .installed(wrapsExistingCommand: false))
        await freshReload.value

        #expect(viewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: false))
        #expect(viewModel.claudeIntegrationMessage == nil)
        #expect(!viewModel.isClaudeIntegrationError)
        #expect(callbackCalls.value == 2)
    }
}
