import Darwin
import Foundation
import Synchronization

@testable import AgentQuota

/// An isolated `UserDefaults` suite removed when the value is released.
///
/// The suite is named by an absolute path so that its plist is stored in a temporary directory.
/// Removing a suite in ~/Library/Preferences leaves an empty plist behind.
final class IsolatedUserDefaults {
    let suiteName: String
    let defaults: UserDefaults

    private let directory: TemporaryDirectory

    init(prefix: String = "AgentQuotaTests") throws {
        directory = try TemporaryDirectory()
        suiteName = directory.url.appendingPathComponent(prefix).path
        guard let suite = UserDefaults(suiteName: suiteName) else {
            throw TestFailure("Could not create isolated UserDefaults suite \(suiteName)")
        }
        defaults = suite
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

/// A directory removed when the value is released.
final class TemporaryDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentQuotaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    var path: String {
        url.path
    }

    /// Writes an executable `/bin/sh` script named `name` with the given body.
    @discardableResult
    func makeScript(_ name: String, body: String) throws -> URL {
        let scriptURL = url.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    /// Reads a process ID that a script wrote to `name`, waiting for the file to appear.
    func waitForPID(in name: String, timeout: Duration = .seconds(5)) async throws -> pid_t {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: file(name), encoding: .utf8),
                let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                return pid
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TestFailure("No process ID was written to \(name)")
    }
}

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

/// Whether a process with this ID still exists, waiting up to `timeout` for it to disappear.
func processExists(_ pid: pid_t, waitingUpTo timeout: Duration = .seconds(2)) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if kill(pid, 0) != 0, errno == ESRCH {
            return false
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return true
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
