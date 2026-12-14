import Foundation
import Testing

@testable import AgentQuota

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QuotaCoordinatorSettingsIntegrationTests {
    private let agy = AgentID(rawValue: "agy")
    private let claude = AgentID(rawValue: "claude")
    private let codex = AgentID(rawValue: "codex")

    @Test func disablingAgentCancelsInFlightFetchAndExcludesItFromFutureRefreshes() async throws {
        let controlled = ControlledProvider("agy")
        let otherCalls = LockedValue(0)
        let other = FakeProvider("codex") {
            otherCalls.update { $0 += 1 }
            return .success(makeSnapshot("codex"))
        }
        let clock = ManualClock()
        let store = SettingsStore(registeredAgentIDs: [agy, codex])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [controlled, other]),
            settingsStore: store,
            clock: clock,
        )

        let initial = Task { await coordinator.refreshAll() }
        try await waitUntil("agy fetch starts") { controlled.pendingCount == 1 }
        #expect(coordinator.states[agy]?.isRefreshing == true)

        store.setAgentEnabled(false, for: agy)

        try await waitUntil("agy fetch is cancelled") { controlled.cancelledCount == 1 }
        #expect(coordinator.orderedEnabledStates.map(\.agentID) == [codex])
        #expect(coordinator.states[agy]?.isRefreshing == false)

        controlled.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.9)))
        await initial.value
        #expect(coordinator.states[agy]?.snapshot == nil)

        coordinator.startAutoRefresh()
        #expect(coordinator.autoRefreshInterval == .seconds(300))
        try await waitUntil("first auto refresh finishes") { otherCalls.value == 2 && clock.sleeperCount == 1 }
        clock.advance(by: 300)
        try await waitUntil("second auto refresh finishes") { otherCalls.value == 3 && clock.sleeperCount == 1 }
        #expect(clock.requestedSleeps == [.seconds(300), .seconds(300)])
        #expect(controlled.callCount == 1)
        coordinator.stopAutoRefresh()
    }

    @Test func directRefreshAndRapidToggleNeverInvokeDisabledAgentAndCancelledFetchDoesNotBumpLastRefreshedAt()
        async throws
    {
        let calls = LockedValue(0)
        let controlled = ControlledProvider("codex")
        let clock = ManualClock()
        let store = SettingsStore(
            registeredAgentIDs: [agy, codex],
            initialSettings: AppSettings(agentOrder: [agy, codex], disabledAgentIDs: [agy]),
        )
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("agy"))
                },
                controlled,
            ]),
            settingsStore: store,
            clock: clock,
        )

        await coordinator.refresh([agy])
        store.setAgentEnabled(true, for: agy)
        store.setAgentEnabled(false, for: agy)
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.value == 0)
        #expect(coordinator.states[agy]?.isRefreshing == false)

        let refreshTask = Task { await coordinator.refreshAll() }
        try await waitUntil("codex fetch starts") { controlled.pendingCount == 1 }
        refreshTask.cancel()
        try await waitUntil("codex fetch cancelled") { controlled.cancelledCount == 1 }
        controlled.resolve(0, with: .success(makeSnapshot("codex")))
        await refreshTask.value
        #expect(coordinator.lastRefreshedAt == nil)
    }

    @Test func reEnablingAgentTriggersImmediateFetch() async throws {
        let calls = LockedValue(0)
        let store = SettingsStore(
            registeredAgentIDs: [agy, codex],
            initialSettings: AppSettings(agentOrder: [agy, codex], disabledAgentIDs: [agy]),
        )
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("agy", remaining: 0.8))
                },
                FakeProvider("codex") { .success(makeSnapshot("codex")) },
            ]),
            settingsStore: store,
        )

        await coordinator.refreshAll()
        #expect(calls.value == 0)
        #expect(coordinator.orderedEnabledStates.map(\.agentID) == [codex])

        store.setAgentEnabled(true, for: agy)

        try await waitUntil("re-enabled agent fetches immediately") {
            calls.value == 1 && coordinator.states[agy]?.snapshot == makeSnapshot("agy", remaining: 0.8)
        }
        #expect(coordinator.orderedEnabledStates.map(\.agentID) == [agy, codex])
    }

    @Test func intervalChangeDoesNotStartTimerBeforeStartOrAfterExplicitStop() async throws {
        let calls = LockedValue(0)
        let clock = ManualClock()
        let store = SettingsStore(registeredAgentIDs: [agy])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("agy"))
                }
            ]),
            settingsStore: store,
            clock: clock,
        )

        store.setRefreshInterval(.tenMinutes)
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.autoRefreshInterval == nil)
        #expect(clock.sleeperCount == 0)
        #expect(calls.value == 0)

        coordinator.startAutoRefresh()
        try await waitUntil("auto refresh starts") { calls.value == 1 && clock.sleeperCount == 1 }
        coordinator.stopAutoRefresh()
        try await waitUntil("auto refresh stops") { clock.sleeperCount == 0 }

        store.setRefreshInterval(.fifteenMinutes)
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.autoRefreshInterval == nil)
        #expect(clock.sleeperCount == 0)
        #expect(calls.value == 1)
    }

    @Test func manualIntervalStopsPeriodicTimerWithoutCancellingInFlightFetchAndReschedulesOnChange() async throws {
        let provider = ControlledProvider("agy")
        let clock = ManualClock()
        let store = SettingsStore(
            registeredAgentIDs: [agy],
            initialSettings: AppSettings(agentOrder: [agy], refreshInterval: .manual),
        )
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [provider]),
            settingsStore: store,
            clock: clock,
        )

        coordinator.startAutoRefresh()
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.autoRefreshInterval == nil)
        #expect(clock.sleeperCount == 0)
        #expect(provider.callCount == 0)

        store.setRefreshInterval(.fiveMinutes)
        #expect(coordinator.autoRefreshInterval == .seconds(300))
        try await waitUntil("five-minute fetch starts") { provider.pendingCount == 1 }

        // Switching to manual mid-fetch must stop the timer without aborting the in-flight fetch.
        store.setRefreshInterval(.manual)
        #expect(coordinator.autoRefreshInterval == nil)
        #expect(provider.cancelledCount == 0)
        provider.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.7)))
        try await waitUntil("in-flight fetch completes cleanly") {
            coordinator.states[agy]?.snapshot == makeSnapshot("agy", remaining: 0.7)
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(clock.sleeperCount == 0)

        store.setRefreshInterval(.tenMinutes)
        #expect(coordinator.autoRefreshInterval == .seconds(600))
        try await waitUntil("ten-minute fetch starts") { provider.pendingCount == 1 }
        provider.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.6)))
        try await waitUntil("ten-minute timer waits") { clock.sleeperCount == 1 }
        #expect(clock.requestedSleeps == [.seconds(600)])

        store.setRefreshInterval(.fifteenMinutes)
        #expect(coordinator.autoRefreshInterval == .seconds(900))
        try await waitUntil("fifteen-minute fetch starts") { provider.pendingCount == 1 }
        provider.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.5)))
        try await waitUntil("fifteen-minute timer waits") { clock.requestedSleeps.count == 2 }
        #expect(clock.requestedSleeps == [.seconds(600), .seconds(900)])

        coordinator.stopAutoRefresh()
    }

    @Test func reorderingReflectsImmediatelyWithoutTriggeringFetches() async {
        let calls = LockedValue(0)
        let store = SettingsStore(registeredAgentIDs: [agy, claude, codex])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("agy"))
                },
                FakeProvider("claude", sourceKind: .passive) {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("claude"))
                },
                FakeProvider("codex") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("codex"))
                },
            ]),
            settingsStore: store,
        )

        #expect(coordinator.orderedEnabledStates.map(\.agentID) == [agy, claude, codex])

        store.setAgentOrder([codex, agy, claude])

        #expect(coordinator.orderedEnabledStates.map(\.agentID) == [codex, agy, claude])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(calls.value == 0)
    }
}

extension QuotaCoordinatorSettingsIntegrationTests {
    @Test func passiveReloadFetchesOnlyEnabledPassiveProvidersWithoutTouchingPolledProviders() async {
        let polledCalls = LockedValue(0)
        let passiveCalls = LockedValue(0)
        let store = SettingsStore(registeredAgentIDs: [agy, claude])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("agy", sourceKind: .polled) {
                    polledCalls.update { $0 += 1 }
                    return .success(makeSnapshot("agy"))
                },
                FakeProvider("claude", sourceKind: .passive) {
                    passiveCalls.update { $0 += 1 }
                    return .success(makeSnapshot("claude", remaining: 0.6))
                },
            ]),
            settingsStore: store,
        )

        await coordinator.reloadPassiveSources()
        #expect(polledCalls.value == 0)
        #expect(passiveCalls.value == 1)
        #expect(coordinator.states[claude]?.snapshot == makeSnapshot("claude", remaining: 0.6))

        store.setAgentEnabled(false, for: claude)
        await coordinator.reloadPassiveSources()
        #expect(polledCalls.value == 0)
        #expect(passiveCalls.value == 1)
    }

    @Test func passiveReloadSupersedingInFlightFullRefreshPreservesLastRefreshedAtUpdate() async throws {
        let passive = ControlledProvider("claude", sourceKind: .passive)
        let clock = ManualClock()
        let store = SettingsStore(registeredAgentIDs: [claude])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [passive]),
            settingsStore: store,
            clock: clock,
        )

        let fullRefresh = Task { await coordinator.refreshAll() }
        try await waitUntil("full refresh starts passive fetch") { passive.pendingCount == 1 }

        let passiveReload = Task { await coordinator.reloadPassiveSources() }
        try await waitUntil("passive reload supersedes full refresh") {
            passive.pendingCount == 2 && passive.cancelledCount == 1
        }

        clock.advance(by: 15)
        passive.resolve(0, with: .success(makeSnapshot("claude", remaining: 0.2)))
        passive.resolve(0, with: .success(makeSnapshot("claude", remaining: 0.8)))
        await fullRefresh.value
        await passiveReload.value

        #expect(coordinator.states[claude]?.snapshot == makeSnapshot("claude", remaining: 0.8))
        #expect(coordinator.lastRefreshedAt == clock.now)
    }

    @Test func passiveReloadAfterCancelledFullRefreshDoesNotInheritLastRefreshedAtUpdate() async throws {
        let passive = ControlledProvider("claude", sourceKind: .passive)
        let clock = ManualClock()
        let store = SettingsStore(registeredAgentIDs: [claude])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [passive]),
            settingsStore: store,
            clock: clock,
        )

        let fullRefresh = Task { await coordinator.refreshAll() }
        try await waitUntil("full refresh starts passive fetch") { passive.pendingCount == 1 }
        fullRefresh.cancel()
        try await waitUntil("full refresh is cancelled") { passive.cancelledCount == 1 }

        let passiveReload = Task { await coordinator.reloadPassiveSources() }
        try await waitUntil("passive reload starts") { passive.pendingCount == 2 }

        clock.advance(by: 15)
        passive.resolve(0, with: .success(makeSnapshot("claude", remaining: 0.2)))
        passive.resolve(0, with: .success(makeSnapshot("claude", remaining: 0.9)))
        await fullRefresh.value
        await passiveReload.value

        #expect(coordinator.states[claude]?.snapshot == makeSnapshot("claude", remaining: 0.9))
        #expect(coordinator.lastRefreshedAt == nil)
    }
}
