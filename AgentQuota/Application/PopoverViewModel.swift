import Foundation
import Observation

/// Presentation state and actions for the menu bar popover.
@Observable
final class PopoverViewModel {
    private(set) var now: Date

    @ObservationIgnored private let coordinator: QuotaCoordinator
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let onQuit: (@MainActor () -> Void)?
    @ObservationIgnored private let descriptorsByID: [AgentID: AgentDescriptor]

    init(
        coordinator: QuotaCoordinator,
        clock: any WallClock = SystemWallClock(),
        onQuit: (@MainActor () -> Void)? = nil,
    ) {
        self.coordinator = coordinator
        self.clock = clock
        self.onQuit = onQuit
        now = clock.now
        descriptorsByID = Dictionary(
            uniqueKeysWithValues: coordinator.descriptors.map { ($0.id, $0) }
        )
    }

    /// Enabled agent states in configured display order.
    var agentStates: [AgentQuotaState] {
        coordinator.orderedEnabledStates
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
