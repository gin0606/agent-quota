import Foundation
import Testing

@testable import AgentQuota

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PopoverViewModelTests {
    private let agy = AgentID(rawValue: "agy")
    private let claude = AgentID(rawValue: "claude")
    private let codex = AgentID(rawValue: "codex")

    @Test func exposesEnabledAgentsInConfiguredOrderAndUpdatesOnSettingsChanges() {
        let store = SettingsStore(registeredAgentIDs: [agy, claude, codex])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") { .success(makeSnapshot("agy")) },
                FakeProvider("claude", sourceKind: .passive) { .failure(.notConnected) },
                FakeProvider("codex") { .failure(.notInstalled) },
            ]),
            settingsStore: store,
        )
        let viewModel = PopoverViewModel(coordinator: coordinator)

        #expect(viewModel.agentStates.map(\.agentID) == [agy, claude, codex])
        #expect(viewModel.descriptor(for: claude)?.sourceKind == .passive)

        store.setAgentOrder([codex, agy, claude])
        store.setAgentEnabled(false, for: agy)

        #expect(viewModel.agentStates.map(\.agentID) == [codex, claude])
    }

    @Test func tracksRefreshingLastRefreshedAtNowAndPassiveRefresh() async throws {
        let polled = ControlledProvider("agy")
        let passiveCalls = LockedValue(0)
        let passive = FakeProvider("claude", sourceKind: .passive) {
            passiveCalls.update { $0 += 1 }
            return .success(makeSnapshot("claude", remaining: 0.7))
        }
        let clock = ManualClock()
        let store = SettingsStore(registeredAgentIDs: [agy, claude])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [polled, passive]),
            settingsStore: store,
            clock: clock,
        )
        var quitCalled = false
        let viewModel = PopoverViewModel(coordinator: coordinator, clock: clock) {
            quitCalled = true
        }

        #expect(viewModel.lastRefreshedAt == nil)
        #expect(!viewModel.isRefreshing)
        #expect(viewModel.now == clock.now)

        clock.advance(by: 60)
        await viewModel.refreshPassiveProviders()
        #expect(passiveCalls.value == 1)
        #expect(polled.callCount == 0)
        #expect(viewModel.now == clock.now)
        #expect(viewModel.lastRefreshedAt == nil)

        clock.advance(by: 120)
        let refreshTask = Task { await viewModel.refreshAll() }
        try await waitUntil("popover reports refreshing") {
            polled.pendingCount == 1 && viewModel.isRefreshing
        }
        polled.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.5)))
        await refreshTask.value

        #expect(!viewModel.isRefreshing)
        #expect(viewModel.lastRefreshedAt == clock.now)
        #expect(viewModel.now == clock.now)

        let lastFullRefresh = viewModel.lastRefreshedAt
        clock.advance(by: 45)
        await viewModel.refreshPassiveProviders()
        #expect(viewModel.lastRefreshedAt == lastFullRefresh)

        clock.advance(by: 30)
        viewModel.updateNow()
        #expect(viewModel.now == clock.now)

        viewModel.quit()
        #expect(quitCalled)
    }
}
