import Foundation
import Observation

nonisolated struct SettingsChange: Hashable, Sendable {
    let previous: AppSettings
    let current: AppSettings
}

/// Manages `AppSettings` in memory, reconciles stored preferences with registered agents, and
/// delegates storage to an optional `SettingsPersisting` boundary.
@Observable
final class SettingsStore {
    private(set) var settings: AppSettings

    @ObservationIgnored let registeredAgentIDs: [AgentID]
    @ObservationIgnored private let persistence: (any SettingsPersisting)?
    @ObservationIgnored private var observers: [UUID: @MainActor (SettingsChange) -> Void] = [:]

    init(
        persistence: any SettingsPersisting,
        registeredAgentIDs: [AgentID],
    ) {
        self.persistence = persistence
        self.registeredAgentIDs = registeredAgentIDs
        if let loaded = persistence.load() {
            settings = loaded.reconciled(with: registeredAgentIDs)
        } else {
            settings = AppSettings.defaultSettings(for: registeredAgentIDs)
        }
    }

    /// Creates an in-memory store for previews and tests without persisting to disk.
    init(
        registeredAgentIDs: [AgentID],
        initialSettings: AppSettings? = nil,
    ) {
        persistence = nil
        self.registeredAgentIDs = registeredAgentIDs
        if let initialSettings {
            settings = initialSettings.reconciled(with: registeredAgentIDs)
        } else {
            settings = AppSettings.defaultSettings(for: registeredAgentIDs)
        }
    }

    @discardableResult
    func observeChanges(_ handler: @escaping @MainActor (SettingsChange) -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func setAgentEnabled(_ isEnabled: Bool, for agentID: AgentID) {
        update { updated in
            updated.setEnabled(isEnabled, for: agentID)
        }
    }

    func setAgentOrder(_ orderedRegisteredIDs: [AgentID]) {
        update { updated in
            updated = updated.updatingOrder(of: registeredAgentIDs, to: orderedRegisteredIDs)
        }
    }

    func moveAgents(fromOffsets source: IndexSet, toOffset destination: Int) {
        var ordered = settings.orderedRegisteredIDs(from: registeredAgentIDs)
        let moving = source.sorted()
            .compactMap { index in
                ordered.indices.contains(index) ? ordered[index] : nil
            }
        guard !moving.isEmpty else { return }

        let clampedDestination = min(max(destination, 0), ordered.count)
        let removedBeforeDestination = source.count { $0 < clampedDestination }
        for index in source.sorted(by: >) where ordered.indices.contains(index) {
            ordered.remove(at: index)
        }
        let insertionIndex = min(max(clampedDestination - removedBeforeDestination, 0), ordered.count)
        ordered.insert(contentsOf: moving, at: insertionIndex)
        setAgentOrder(ordered)
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        update { updated in
            updated.refreshInterval = interval
        }
    }

    func setExecutablePath(_ rawPath: String?, for agentID: AgentID) {
        update { updated in
            updated.setExecutablePath(rawPath, for: agentID)
        }
    }

    private func update(_ mutate: (inout AppSettings) -> Void) {
        let previous = settings
        var next = previous
        mutate(&next)
        next = next.reconciled(with: registeredAgentIDs)
        guard next != previous else { return }
        settings = next
        persistence?.save(next)
        let change = SettingsChange(previous: previous, current: next)
        for observer in observers.values {
            observer(change)
        }
    }
}
