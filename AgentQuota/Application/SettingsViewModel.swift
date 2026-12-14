import Foundation
import Observation

/// Display model for a single registered agent in the Settings window.
nonisolated struct AgentSettingItem: Hashable, Sendable, Identifiable {
    let descriptor: AgentDescriptor
    let isEnabled: Bool
    /// User-configured CLI path, or `nil` when using automatic lookup.
    let executablePath: String?

    var id: AgentID {
        descriptor.id
    }

    var displayName: String {
        descriptor.displayName
    }

    var supportsExecutablePath: Bool {
        descriptor.supportsExecutablePath
    }

    var defaultExecutableName: String? {
        descriptor.defaultExecutableName
    }
}

/// Presentation state and actions for the Settings window.
///
/// Call ``reloadExternalState()`` when the Settings window opens or becomes active to pick up
/// external changes in System Settings or Claude Code's `settings.json`.
@Observable
final class SettingsViewModel {
    private(set) var loginItemStatus: LoginItemStatus
    private(set) var loginItemErrorMessage: String?
    private(set) var claudeIntegrationStatus: ClaudeIntegrationStatus
    private(set) var claudeIntegrationMessage: String?
    private(set) var isClaudeIntegrationError = false
    private(set) var isUpdatingClaudeIntegration = false

    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let descriptors: [AgentDescriptor]
    @ObservationIgnored private let descriptorsByID: [AgentID: AgentDescriptor]
    @ObservationIgnored private let loginItemController: any LoginItemControlling
    @ObservationIgnored private let claudeIntegration: any ClaudeIntegrationControlling
    @ObservationIgnored private let onClaudeIntegrationChanged: (@MainActor () async -> Void)?
    @ObservationIgnored private var claudeStateGeneration = 0

    init(
        settingsStore: SettingsStore,
        descriptors: [AgentDescriptor],
        loginItemController: any LoginItemControlling,
        claudeIntegration: any ClaudeIntegrationControlling,
        initialClaudeIntegrationStatus: ClaudeIntegrationStatus = .notInstalled,
        initialLoginItemErrorMessage: String? = nil,
        initialClaudeIntegrationMessage: String? = nil,
        initialIsClaudeIntegrationError: Bool = false,
        onClaudeIntegrationChanged: (@MainActor () async -> Void)? = nil,
    ) {
        let descriptorIDs = Set(descriptors.map(\.id))
        precondition(descriptorIDs.count == descriptors.count, "Agent descriptors must have unique IDs")
        precondition(
            descriptorIDs == Set(settingsStore.registeredAgentIDs),
            "Descriptors must match SettingsStore registered agent IDs",
        )
        precondition(
            !initialIsClaudeIntegrationError || initialClaudeIntegrationMessage != nil,
            "An error state requires a non-nil claudeIntegrationMessage",
        )
        self.settingsStore = settingsStore
        self.descriptors = descriptors
        descriptorsByID = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.id, $0) })
        self.loginItemController = loginItemController
        self.claudeIntegration = claudeIntegration
        self.onClaudeIntegrationChanged = onClaudeIntegrationChanged
        loginItemStatus = loginItemController.status
        loginItemErrorMessage = initialLoginItemErrorMessage
        claudeIntegrationStatus = initialClaudeIntegrationStatus
        claudeIntegrationMessage = initialClaudeIntegrationMessage
        isClaudeIntegrationError = initialIsClaudeIntegrationError
    }

    convenience init(
        settingsStore: SettingsStore,
        coordinator: QuotaCoordinator,
        loginItemController: any LoginItemControlling,
        claudeIntegration: any ClaudeIntegrationControlling,
        initialClaudeIntegrationStatus: ClaudeIntegrationStatus = .notInstalled,
    ) {
        self.init(
            settingsStore: settingsStore,
            descriptors: coordinator.descriptors,
            loginItemController: loginItemController,
            claudeIntegration: claudeIntegration,
            initialClaudeIntegrationStatus: initialClaudeIntegrationStatus,
        ) { [weak coordinator] in
            await coordinator?.reloadPassiveSources()
        }
    }

    var isLaunchAtLoginEnabled: Bool {
        loginItemStatus == .enabled
    }

    var refreshInterval: RefreshInterval {
        settingsStore.settings.refreshInterval
    }

    /// All registered agents in configured display order.
    var agents: [AgentSettingItem] {
        let currentSettings = settingsStore.settings
        let orderedIDs = currentSettings.orderedRegisteredIDs(from: descriptors.map(\.id))
        return orderedIDs.compactMap { id in
            guard let descriptor = descriptorsByID[id] else { return nil }
            return AgentSettingItem(
                descriptor: descriptor,
                isEnabled: currentSettings.isEnabled(id),
                executablePath: descriptor.supportsExecutablePath ? currentSettings.executablePath(for: id) : nil,
            )
        }
    }

    /// Registered agents that support custom CLI executable path configuration, in configured display order.
    var cliAgents: [AgentSettingItem] {
        agents.filter(\.supportsExecutablePath)
    }

    func executablePath(for agentID: AgentID) -> String? {
        guard descriptorsByID[agentID]?.supportsExecutablePath == true else { return nil }
        return settingsStore.settings.executablePath(for: agentID)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemErrorMessage = nil
        do {
            if enabled {
                try loginItemController.register()
            } else {
                try loginItemController.unregister()
            }
        } catch {
            loginItemErrorMessage = error.localizedDescription
        }
        loginItemStatus = loginItemController.status
    }

    func openLoginItemsSettings() {
        loginItemController.openSystemSettings()
    }

    func setAgentEnabled(_ isEnabled: Bool, for agentID: AgentID) {
        settingsStore.setAgentEnabled(isEnabled, for: agentID)
    }

    func setAgentOrder(_ orderedAgentIDs: [AgentID]) {
        settingsStore.setAgentOrder(orderedAgentIDs)
    }

    func moveAgents(fromOffsets source: IndexSet, toOffset destination: Int) {
        settingsStore.moveAgents(fromOffsets: source, toOffset: destination)
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        settingsStore.setRefreshInterval(interval)
    }

    /// Updates the configured CLI path and immediately triggers a re-fetch if the agent is enabled.
    /// Call when the user commits an edit (submit or focus loss) rather than on every keystroke.
    func setExecutablePath(_ rawPath: String?, for agentID: AgentID) {
        guard descriptorsByID[agentID]?.supportsExecutablePath == true else { return }
        settingsStore.setExecutablePath(rawPath, for: agentID)
    }

    func enableClaudeIntegration() async {
        await performClaudeIntegrationUpdate {
            let status = try await claudeIntegration.install()
            return (status, nil)
        }
    }

    func disableClaudeIntegration() async {
        await performClaudeIntegrationUpdate {
            let result = try await claudeIntegration.uninstall()
            let status = await claudeIntegration.status()
            let message =
                switch result {
                case .restoredSettings:
                    "Claude statusLine integration was removed and settings.json was restored."
                case .cleanedUpWithoutModifyingSettings:
                    "Removed managed files without changing settings.json because statusLine was modified externally."
                }
            return (status, message)
        }
    }

    private func performClaudeIntegrationUpdate(
        _ operation: () async throws -> (status: ClaudeIntegrationStatus, message: String?)
    ) async {
        guard !isUpdatingClaudeIntegration else { return }
        claudeStateGeneration += 1
        isUpdatingClaudeIntegration = true
        claudeIntegrationMessage = nil
        isClaudeIntegrationError = false
        defer { isUpdatingClaudeIntegration = false }

        do {
            let outcome = try await operation()
            claudeIntegrationStatus = outcome.status
            claudeIntegrationMessage = outcome.message
        } catch {
            claudeIntegrationStatus = await claudeIntegration.status()
            claudeIntegrationMessage = error.localizedDescription
            isClaudeIntegrationError = true
        }
        await onClaudeIntegrationChanged?()
    }

    /// Re-reads OS login-item status and, when no Claude update is in flight, Claude `settings.json`
    /// integration status.
    ///
    /// Clears stale status messages when an external change is detected, discards results superseded by
    /// a newer update or reload, and always invokes `onClaudeIntegrationChanged` (reloading passive
    /// providers in `AppComposition`) once a non-superseded Claude status check finishes.
    func reloadExternalState() async {
        let refreshedLoginStatus = loginItemController.status
        if refreshedLoginStatus != loginItemStatus {
            loginItemErrorMessage = nil
        }
        loginItemStatus = refreshedLoginStatus

        guard !isUpdatingClaudeIntegration else { return }
        claudeStateGeneration += 1
        let generation = claudeStateGeneration
        let refreshedClaudeStatus = await claudeIntegration.status()
        guard !isUpdatingClaudeIntegration, generation == claudeStateGeneration else { return }
        if refreshedClaudeStatus != claudeIntegrationStatus {
            claudeIntegrationMessage = nil
            isClaudeIntegrationError = false
        }
        claudeIntegrationStatus = refreshedClaudeStatus
        await onClaudeIntegrationChanged?()
    }
}
