import Foundation
import Testing

@testable import AgentQuota

struct QuotaBucketTests {
    private func bucket(remaining: Double, resetsAt: Date? = nil) -> QuotaBucket {
        QuotaBucket(id: "b", title: "B", window: .fiveHour, remainingFraction: remaining, resetsAt: resetsAt)
    }

    @Test(arguments: [
        (-0.5, 0.0),
        (0.0, 0.0),
        (0.25, 0.25),
        (1.0, 1.0),
        (1.5, 1.0),
        (Double.infinity, 1.0),
        (-Double.infinity, 0.0),
        (Double.nan, 0.0),
    ])
    func remainingFractionIsClampedToUnitRange(input: Double, expected: Double) {
        #expect(bucket(remaining: input).remainingFraction == expected)
    }

    @Test(arguments: [
        (0.0, 0),
        (0.004, 0),
        (0.006, 1),
        (0.0871519222855568, 9),
        (0.994, 99),
        (0.996, 100),
        (1.0, 100),
    ])
    func remainingPercentRoundsToNearestWholePercent(fraction: Double, percent: Int) {
        #expect(bucket(remaining: fraction).remainingPercent == percent)
    }

    @Test func bucketWithoutResetTimeNeverExpires() {
        #expect(!bucket(remaining: 0.5).isExpired(at: .distantFuture))
    }

    @Test func bucketExpiresOnceItsResetTimeIsReached() {
        let reset = Date(timeIntervalSince1970: 10_000)
        let bucket = bucket(remaining: 0.5, resetsAt: reset)

        #expect(!bucket.isExpired(at: reset.addingTimeInterval(-1)))
        #expect(bucket.isExpired(at: reset))
        #expect(bucket.isExpired(at: reset.addingTimeInterval(1)))
    }
}

struct AgentQuotaStateTests {
    private let agent = AgentID(rawValue: "agent")

    private func loadedState() -> AgentQuotaState {
        var state = AgentQuotaState(agentID: agent)
        state.apply(.success(makeSnapshot("agent")))
        return state
    }

    @Test func newStateAwaitsItsFirstResult() {
        let state = AgentQuotaState(agentID: agent)

        #expect(state.isAwaitingFirstResult)
        #expect(state.snapshot == nil)
        #expect(state.issue == nil)
        #expect(!state.isRefreshing)
    }

    @Test func successStoresSnapshotAndClearsIssue() {
        var state = AgentQuotaState(agentID: agent)
        state.apply(.failure(.unavailable(reason: "timeout")))
        state.beginRefresh()

        state.apply(.success(makeSnapshot("agent", remaining: 0.3)))

        #expect(state.snapshot == makeSnapshot("agent", remaining: 0.3))
        #expect(state.issue == nil)
        #expect(!state.isRefreshing)
        #expect(!state.isAwaitingFirstResult)
    }

    @Test func transientFailureKeepsLastSnapshotAlongsideTheIssue() {
        var state = loadedState()
        state.beginRefresh()

        state.apply(.failure(.unavailable(reason: "timeout")))

        #expect(state.snapshot == makeSnapshot("agent"))
        #expect(state.issue == .unavailable(reason: "timeout"))
        #expect(!state.isRefreshing)
    }

    @Test func transientFailureBeforeAnySuccessReportsOnlyTheIssue() {
        var state = AgentQuotaState(agentID: agent)

        state.apply(.failure(.unavailable(reason: "timeout")))

        #expect(state.snapshot == nil)
        #expect(state.issue == .unavailable(reason: "timeout"))
        #expect(!state.isAwaitingFirstResult)
    }

    @Test(arguments: [
        ProviderIssue.notInstalled,
        .configuredExecutableNotFound(path: "/custom/agy"),
        .notAuthenticated,
        .notConnected,
        .waitingForData,
    ])
    func setupIssueDiscardsLastSnapshot(issue: ProviderIssue) {
        var state = loadedState()

        state.apply(.failure(issue))

        #expect(state.snapshot == nil)
        #expect(state.issue == issue)
    }

    @Test func refreshFlagFollowsRefreshLifecycle() {
        var state = loadedState()

        state.beginRefresh()
        #expect(state.isRefreshing)

        state.endRefreshWithoutResult()
        #expect(!state.isRefreshing)
        #expect(state.snapshot == makeSnapshot("agent"))
        #expect(state.issue == nil)
    }
}

struct ProviderRegistryTests {
    @Test func keepsProviderOrderAndFindsProvidersByID() {
        let registry = ProviderRegistry(providers: [
            FakeProvider("b") { .failure(.notInstalled) },
            FakeProvider("a", sourceKind: .passive) { .failure(.notConnected) },
        ])

        #expect(registry.descriptors.map(\.id.rawValue) == ["b", "a"])
        #expect(registry.provider(for: AgentID(rawValue: "a"))?.descriptor.sourceKind == .passive)
        #expect(registry.provider(for: AgentID(rawValue: "missing")) == nil)
    }
}
