import Foundation
import Synchronization
import Testing

@testable import AgentQuota

/// A provider whose fetches wait until the test resolves them, in any order.
final class ControlledProvider: QuotaProvider {
    private struct State {
        var pending: [CheckedContinuation<ProviderFetchResult, Never>] = []
        var callCount = 0
        var cancelledCount = 0
    }

    let descriptor: AgentDescriptor
    private let state = Mutex(State())

    init(_ id: String, sourceKind: QuotaSourceKind = .polled) {
        descriptor = AgentDescriptor(id: AgentID(rawValue: id), displayName: id, sourceKind: sourceKind)
    }

    var callCount: Int {
        state.withLock { $0.callCount }
    }

    var pendingCount: Int {
        state.withLock { $0.pending.count }
    }

    /// How many fetches were cancelled while pending.
    var cancelledCount: Int {
        state.withLock { $0.cancelledCount }
    }

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLock { state in
                    state.callCount += 1
                    state.pending.append(continuation)
                }
            }
        } onCancel: {
            state.withLock { $0.cancelledCount += 1 }
        }
    }

    /// Resolves the fetch that started `index`-th among those still pending. Ignores cancellation on
    /// purpose, like a provider that is too slow to notice it.
    func resolve(_ index: Int, with result: ProviderFetchResult) {
        state.withLock { $0.pending.remove(at: index) }.resume(returning: result)
    }
}

/// Lets each arriving task continue only once `count` tasks have arrived, or after a timeout.
actor Barrier {
    private let count: Int
    private var arrived = 0

    init(count: Int) {
        self.count = count
    }

    /// Returns whether all tasks arrived before the timeout.
    func arriveAndWait(timeout: Duration = .seconds(2)) async -> Bool {
        arrived += 1
        let deadline = ContinuousClock.now + timeout
        while arrived < count {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QuotaCoordinatorTests {
    private let agentA = AgentID(rawValue: "a")
    private let agentB = AgentID(rawValue: "b")

    @Test func startsWithEveryAgentAwaitingItsFirstResult() {
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") { .failure(.notInstalled) },
                FakeProvider("b") { .failure(.notInstalled) },
            ])
        )

        #expect(coordinator.descriptors.map(\.id) == [agentA, agentB])
        #expect(coordinator.states[agentA] == AgentQuotaState(agentID: agentA))
        #expect(coordinator.states[agentB] == AgentQuotaState(agentID: agentB))
        #expect(coordinator.autoRefreshInterval == nil)
    }

    @Test func fetchesAgentsInParallel() async {
        let barrier = Barrier(count: 2)
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    await barrier.arriveAndWait()
                        ? .success(makeSnapshot("a")) : .failure(.unavailable(reason: "serial"))
                },
                FakeProvider("b") {
                    await barrier.arriveAndWait()
                        ? .success(makeSnapshot("b")) : .failure(.unavailable(reason: "serial"))
                },
            ])
        )

        await coordinator.refreshAll()

        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a"))
        #expect(coordinator.states[agentB]?.snapshot == makeSnapshot("b"))
    }

    @Test func fetchesOffTheMainThread() async {
        let fetchedOnMainThread = LockedValue<Bool?>(nil)
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    fetchedOnMainThread.set(isOnMainThread())
                    return .success(makeSnapshot("a"))
                }
            ])
        )

        await coordinator.refreshAll()

        #expect(fetchedOnMainThread.value == false)
    }

    @Test func slowAgentDoesNotHoldBackOthers() async throws {
        let slow = ControlledProvider("a")
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [slow, FakeProvider("b") { .success(makeSnapshot("b")) }])
        )

        let refresh = Task { await coordinator.refreshAll() }

        try await waitUntil("the fast agent's result is shown while the slow one is pending") {
            coordinator.states[agentB]?.snapshot == makeSnapshot("b") && slow.pendingCount == 1
        }
        #expect(coordinator.states[agentB]?.isRefreshing == false)
        #expect(coordinator.states[agentA]?.isRefreshing == true)
        slow.resolve(0, with: .success(makeSnapshot("a")))
        await refresh.value
        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a"))
    }

    @Test func failureOfOneAgentDoesNotAffectOthers() async {
        let failing = LockedValue(false)
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    failing.value
                        ? .failure(.unavailable(reason: "timeout")) : .success(makeSnapshot("a", remaining: 0.1))
                },
                FakeProvider("b") { .success(makeSnapshot("b", remaining: 0.2)) },
            ])
        )
        await coordinator.refreshAll()
        failing.set(true)

        await coordinator.refreshAll()

        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a", remaining: 0.1))
        #expect(coordinator.states[agentA]?.issue == .unavailable(reason: "timeout"))
        #expect(coordinator.states[agentB]?.snapshot == makeSnapshot("b", remaining: 0.2))
        #expect(coordinator.states[agentB]?.issue == nil)
    }

    /// Starts a refresh and, while its fetch is pending, a second one that supersedes it.
    private func startOverlappingRefreshes(
        of coordinator: QuotaCoordinator,
        waitingFor provider: ControlledProvider,
    ) async throws -> (older: Task<Void, Never>, newer: Task<Void, Never>) {
        let older = Task { await coordinator.refreshAll() }
        try await waitUntil("the first fetch starts") { provider.pendingCount == 1 }
        let newer = Task { await coordinator.refreshAll() }
        try await waitUntil("the second fetch starts") { provider.pendingCount == 2 }
        return (older, newer)
    }

    @Test func discardsResultOfASupersededFetchThatFinishesLast() async throws {
        let provider = ControlledProvider("a")
        let coordinator = QuotaCoordinator(registry: ProviderRegistry(providers: [provider]))
        let (older, newer) = try await startOverlappingRefreshes(of: coordinator, waitingFor: provider)
        #expect(provider.cancelledCount == 1)

        provider.resolve(1, with: .success(makeSnapshot("a", remaining: 0.9)))
        await newer.value
        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a", remaining: 0.9))
        #expect(coordinator.states[agentA]?.isRefreshing == false)

        provider.resolve(0, with: .success(makeSnapshot("a", remaining: 0.1)))
        await older.value
        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a", remaining: 0.9))
        #expect(coordinator.states[agentA]?.isRefreshing == false)
    }

    @Test func discardsResultOfASupersededFetchThatFinishesFirst() async throws {
        let provider = ControlledProvider("a")
        let coordinator = QuotaCoordinator(registry: ProviderRegistry(providers: [provider]))
        let (older, newer) = try await startOverlappingRefreshes(of: coordinator, waitingFor: provider)

        provider.resolve(0, with: .failure(.notAuthenticated))
        await older.value
        #expect(coordinator.states[agentA]?.issue == nil)
        #expect(coordinator.states[agentA]?.isRefreshing == true)

        provider.resolve(0, with: .success(makeSnapshot("a", remaining: 0.9)))
        await newer.value
        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a", remaining: 0.9))
        #expect(coordinator.states[agentA]?.isRefreshing == false)
    }

    @Test func cancellingARefreshDiscardsItsResults() async throws {
        let provider = ControlledProvider("a")
        let coordinator = QuotaCoordinator(registry: ProviderRegistry(providers: [provider]))
        let initial = Task { await coordinator.refreshAll() }
        try await waitUntil("the initial fetch starts") { provider.pendingCount == 1 }
        provider.resolve(0, with: .success(makeSnapshot("a")))
        await initial.value

        let refresh = Task { await coordinator.refreshAll() }
        try await waitUntil("the fetch starts") { provider.pendingCount == 1 }
        refresh.cancel()
        try await waitUntil("the fetch is cancelled") { provider.cancelledCount == 1 }
        provider.resolve(0, with: .failure(.unavailable(reason: "cancelled")))
        await refresh.value

        #expect(coordinator.states[agentA]?.snapshot == makeSnapshot("a"))
        #expect(coordinator.states[agentA]?.issue == nil)
        #expect(coordinator.states[agentA]?.isRefreshing == false)
    }

    @Test func reloadingPassiveSourcesLeavesPolledAgentsAlone() async {
        let polled = LockedValue(0)
        let passive = LockedValue(0)
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    polled.update { $0 += 1 }
                    return .success(makeSnapshot("a"))
                },
                FakeProvider("b", sourceKind: .passive) {
                    passive.update { $0 += 1 }
                    return .success(makeSnapshot("b"))
                },
            ])
        )

        await coordinator.reloadPassiveSources()

        #expect(polled.value == 0)
        #expect(passive.value == 1)
        #expect(coordinator.states[agentA]?.isAwaitingFirstResult == true)
        #expect(coordinator.states[agentB]?.snapshot == makeSnapshot("b"))
    }

    @Test func refreshesOnlyTheRequestedAgentsOnce() async {
        let calls = LockedValue<[String]>([])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    calls.update { $0.append("a") }
                    return .success(makeSnapshot("a"))
                },
                FakeProvider("b") {
                    calls.update { $0.append("b") }
                    return .success(makeSnapshot("b"))
                },
            ])
        )

        await coordinator.refresh([agentB, agentB, AgentID(rawValue: "unknown")])

        #expect(calls.value == ["b"])
    }

    @Test func autoRefreshFetchesImmediatelyAndAfterEachInterval() async throws {
        let calls = LockedValue(0)
        let clock = ManualClock()
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [
                FakeProvider("a") {
                    calls.update { $0 += 1 }
                    return .success(makeSnapshot("a"))
                }
            ]),
            clock: clock,
        )

        coordinator.startAutoRefresh(every: .seconds(300))
        #expect(coordinator.autoRefreshInterval == .seconds(300))
        try await waitUntil("the first refresh finishes and the schedule waits") {
            calls.value == 1 && clock.sleeperCount == 1
        }
        clock.advance(by: 300)
        try await waitUntil("the second refresh finishes and the schedule waits") {
            calls.value == 2 && clock.sleeperCount == 1
        }
        #expect(clock.requestedSleeps == [.seconds(300), .seconds(300)])

        coordinator.stopAutoRefresh()

        #expect(coordinator.autoRefreshInterval == nil)
        try await waitUntil("the schedule stops waiting") { clock.sleeperCount == 0 }
        clock.advance(by: 300)
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.value == 2)
    }

    @Test func restartingAutoRefreshReplacesTheSchedule() async throws {
        let clock = ManualClock()
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [FakeProvider("a") { .success(makeSnapshot("a")) }]),
            clock: clock,
        )

        coordinator.startAutoRefresh(every: .seconds(300))
        try await waitUntil("the first schedule waits") { clock.sleeperCount == 1 }
        coordinator.startAutoRefresh(every: .seconds(600))

        #expect(coordinator.autoRefreshInterval == .seconds(600))
        try await waitUntil("the new schedule waits") { clock.requestedSleeps.count == 2 }
        #expect(clock.requestedSleeps == [.seconds(300), .seconds(600)])
        #expect(clock.sleeperCount == 1)
        coordinator.stopAutoRefresh()
    }
}

/// Adding an agent only takes a new provider: the domain and application layers stay unchanged.
@MainActor
struct ProviderExtensibilityTests {
    @Test func coordinatorHandlesAnAdditionalAgent() async {
        let newAgent = AgentID(rawValue: "example-agent")
        let registry = ProviderRegistry(providers: [
            FakeProvider("agy") { .success(makeSnapshot("agy")) },
            FakeProvider("claude", sourceKind: .passive) { .failure(.notConnected) },
            FakeProvider("codex") { .failure(.notInstalled) },
            FakeProvider("example-agent") { .success(makeSnapshot("example-agent", remaining: 0.42)) },
        ])
        let coordinator = QuotaCoordinator(registry: registry)

        await coordinator.refreshAll()

        #expect(coordinator.descriptors.map(\.id.rawValue) == ["agy", "claude", "codex", "example-agent"])
        #expect(coordinator.states[newAgent]?.snapshot == makeSnapshot("example-agent", remaining: 0.42))
        #expect(coordinator.states[newAgent]?.snapshot?.groups.first?.buckets.first?.remainingPercent == 42)
    }
}
