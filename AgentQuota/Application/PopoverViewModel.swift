import Foundation
import Observation

protocol SelectedAgentPersisting {
    func loadSelectedAgentID() -> AgentID?
    func saveSelectedAgentID(_ agentID: AgentID?)
}

struct UserDefaultsSelectedAgentPersistence: SelectedAgentPersisting {
    static let defaultStorageKey = "agent_quota.selected_agent_id.v1"

    private let userDefaults: UserDefaults
    private let storageKey: String

    init(
        userDefaults: UserDefaults,
        storageKey: String = Self.defaultStorageKey,
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    func loadSelectedAgentID() -> AgentID? {
        guard let rawValue = userDefaults.string(forKey: storageKey), !rawValue.isEmpty else {
            return nil
        }
        return AgentID(rawValue: rawValue)
    }

    func saveSelectedAgentID(_ agentID: AgentID?) {
        if let agentID {
            userDefaults.set(agentID.rawValue, forKey: storageKey)
        } else {
            userDefaults.removeObject(forKey: storageKey)
        }
    }
}

/// Presentation state and actions for the menu bar popover.
@Observable
final class PopoverViewModel {
    private(set) var now: Date
    private var storedSelectedAgentID: AgentID?

    @ObservationIgnored private let coordinator: QuotaCoordinator
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let selectedAgentPersistence: (any SelectedAgentPersisting)?
    @ObservationIgnored private let onQuit: (@MainActor () -> Void)?
    @ObservationIgnored private let descriptorsByID: [AgentID: AgentDescriptor]

    init(
        coordinator: QuotaCoordinator,
        clock: any WallClock = SystemWallClock(),
        selectedAgentPersistence: (any SelectedAgentPersisting)? = nil,
        initialSelectedAgentID: AgentID? = nil,
        onQuit: (@MainActor () -> Void)? = nil,
    ) {
        self.coordinator = coordinator
        self.clock = clock
        self.selectedAgentPersistence = selectedAgentPersistence
        self.onQuit = onQuit
        now = clock.now
        storedSelectedAgentID = initialSelectedAgentID ?? selectedAgentPersistence?.loadSelectedAgentID()
        descriptorsByID = Dictionary(
            uniqueKeysWithValues: coordinator.descriptors.map { ($0.id, $0) }
        )
    }

    /// Enabled agent states in configured display order.
    var agentStates: [AgentQuotaState] {
        coordinator.orderedEnabledStates
    }

    /// The user's last selected agent while enabled, otherwise the first enabled agent.
    var selectedAgentID: AgentID? {
        if let storedSelectedAgentID, agentStates.contains(where: { $0.agentID == storedSelectedAgentID }) {
            return storedSelectedAgentID
        }
        return agentStates.first?.agentID
    }

    var selectedAgentState: AgentQuotaState? {
        guard let selectedAgentID else { return nil }
        return agentStates.first { $0.agentID == selectedAgentID }
    }

    var isRefreshing: Bool {
        agentStates.contains(where: \.isRefreshing)
    }

    var lastRefreshedAt: Date? {
        coordinator.lastRefreshedAt
    }

    func descriptor(for agentID: AgentID) -> AgentDescriptor? {
        descriptorsByID[agentID]
    }

    func selectAgent(_ agentID: AgentID) {
        guard agentStates.contains(where: { $0.agentID == agentID }) else { return }
        storedSelectedAgentID = agentID
        selectedAgentPersistence?.saveSelectedAgentID(agentID)
    }

    func selectAdjacentAgent(offset: Int) {
        let states = agentStates
        guard !states.isEmpty else { return }
        let currentIndex = states.firstIndex { $0.agentID == selectedAgentID } ?? 0
        let targetIndex = min(max(currentIndex + offset, 0), states.count - 1)
        selectAgent(states[targetIndex].agentID)
    }

    func refreshAll() async {
        now = clock.now
        await coordinator.refreshAll()
        now = clock.now
    }

    func refreshPassiveProviders() async {
        now = clock.now
        await coordinator.reloadPassiveSources()
        now = clock.now
    }

    func updateNow() {
        now = clock.now
    }

    func quit() {
        onQuit?()
    }
}
