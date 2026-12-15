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

    @Test func defaultsToFirstEnabledAgentAndPersistsUserSelectionWithoutAutoSwitching() async throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SelectedAgent")
        let persistence = UserDefaultsSelectedAgentPersistence(userDefaults: storage.defaults)

        let store = SettingsStore(registeredAgentIDs: [agy, claude, codex])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") { .success(makeSnapshot("agy", remaining: 0.05)) },
                FakeProvider("claude", sourceKind: .passive) { .failure(.notConnected) },
                FakeProvider("codex") { .success(makeSnapshot("codex", remaining: 0.90)) },
            ]),
            settingsStore: store,
        )
        let viewModel = PopoverViewModel(
            coordinator: coordinator,
            selectedAgentPersistence: persistence,
        )

        #expect(viewModel.selectedAgentID == agy)

        viewModel.selectAgent(codex)
        #expect(viewModel.selectedAgentID == codex)
        #expect(persistence.loadSelectedAgentID() == codex)

        await viewModel.refreshAll()
        #expect(viewModel.selectedAgentID == codex)

        let reopenedViewModel = PopoverViewModel(
            coordinator: coordinator,
            selectedAgentPersistence: persistence,
        )
        #expect(reopenedViewModel.selectedAgentID == codex)

        store.setAgentEnabled(false, for: codex)
        #expect(reopenedViewModel.selectedAgentID == agy)

        store.setAgentEnabled(true, for: codex)
        #expect(reopenedViewModel.selectedAgentID == codex)

        reopenedViewModel.selectAdjacentAgent(offset: 1)
        #expect(reopenedViewModel.selectedAgentID == codex)
        reopenedViewModel.selectAdjacentAgent(offset: -1)
        #expect(reopenedViewModel.selectedAgentID == claude)
        reopenedViewModel.selectAdjacentAgent(offset: -5)
        #expect(reopenedViewModel.selectedAgentID == agy)

        store.setAgentEnabled(false, for: agy)
        store.setAgentEnabled(false, for: claude)
        store.setAgentEnabled(false, for: codex)
        #expect(reopenedViewModel.selectedAgentID == nil)
        #expect(reopenedViewModel.selectedAgentState == nil)
    }
}
