import Foundation
import Synchronization

@testable import AgentQuota

struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Whether the calling thread is the main thread. Synchronous so that it reports the thread the
/// caller actually runs on.
nonisolated func isOnMainThread() -> Bool {
    Thread.isMainThread
}

/// Waits until `condition` holds, failing after five seconds.
@MainActor
func waitUntil(_ description: String, _ condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw TestFailure("Timed out waiting until \(description)")
}

/// A value that can be set from any thread.
final class LockedValue<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    init(_ value: Value) {
        storage = Mutex(value)
    }

    var value: Value {
        storage.withLock { $0 }
    }

    func set(_ newValue: Value) {
        storage.withLock { $0 = newValue }
    }

    func update(_ body: (inout Value) -> Void) {
        storage.withLock { body(&$0) }
    }
}

/// A provider whose results come from a closure.
struct FakeProvider: QuotaProvider {
    let descriptor: AgentDescriptor
    let fetch: @Sendable () async -> ProviderFetchResult

    init(
        _ id: String,
        sourceKind: QuotaSourceKind = .polled,
        fetch: @escaping @Sendable () async -> ProviderFetchResult,
    ) {
        descriptor = AgentDescriptor(id: AgentID(rawValue: id), displayName: id, sourceKind: sourceKind)
        self.fetch = fetch
    }

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        await fetch()
    }
}

func makeSnapshot(
    _ agentID: String,
    remaining: Double = 0.5,
    updatedAt: Date = Date(timeIntervalSince1970: 1_000),
) -> AgentQuotaSnapshot {
    AgentQuotaSnapshot(
        agentID: AgentID(rawValue: agentID),
        groups: [
            QuotaGroup(
                id: "group",
                title: nil,
                buckets: [
                    QuotaBucket(
                        id: "bucket",
                        title: "Bucket",
                        window: .weekly,
                        remainingFraction: remaining,
                        resetsAt: nil,
                    )
                ],
            )
        ],
        updatedAt: updatedAt,
    )
}

/// A clock whose sleeps only end when the test advances it.
final class ManualClock: WallClock {
    private struct State {
        var now = Date(timeIntervalSince1970: 1_000)
        var sleepers: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var requestedSleeps: [Duration] = []
    }

    private let state = Mutex(State())

    var now: Date {
        state.withLock { $0.now }
    }

    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// Every duration passed to ``sleep(for:)``, in order.
    var requestedSleeps: [Duration] {
        state.withLock { $0.requestedSleeps }
    }

    func sleep(for duration: Duration) async throws {
        state.withLock { $0.requestedSleeps.append(duration) }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = state.withLock { state -> Bool in
                    if Task.isCancelled {
                        return true
                    }
                    state.sleepers[id] = continuation
                    return false
                }
                if cancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    /// Ends every pending sleep.
    func advance(by interval: TimeInterval) {
        let sleepers = state.withLock { state in
            state.now += interval
            let sleepers = state.sleepers.values
            state.sleepers.removeAll()
            return Array(sleepers)
        }
        for sleeper in sleepers {
            sleeper.resume()
        }
    }
}
