import Foundation
import Synchronization
import Testing

@testable import AgentQuota

private final class PathRecordingProvider: QuotaProvider {
    private struct State {
        var receivedPaths: [String?] = []
    }

    let descriptor: AgentDescriptor
    private let state = Mutex(State())
    private let handler: @Sendable (String?) async -> ProviderFetchResult

    init(
        _ id: String,
        sourceKind: QuotaSourceKind = .polled,
        defaultExecutableName: String? = nil,
        handler: @escaping @Sendable (String?) async -> ProviderFetchResult,
    ) {
        descriptor = AgentDescriptor(
            id: AgentID(rawValue: id),
            displayName: id,
            sourceKind: sourceKind,
            defaultExecutableName: defaultExecutableName,
        )
        self.handler = handler
    }

    var receivedPaths: [String?] {
        state.withLock { $0.receivedPaths }
    }

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        await fetchQuota(executablePath: nil)
    }

    @concurrent
    func fetchQuota(executablePath: String?) async -> ProviderFetchResult {
        state.withLock { $0.receivedPaths.append(executablePath) }
        return await handler(executablePath)
    }
}

private final class ControlledPathProvider: QuotaProvider {
    private struct State {
        var pending: [(path: String?, continuation: CheckedContinuation<ProviderFetchResult, Never>)] = []
        var cancelledCount = 0
    }

    let descriptor: AgentDescriptor
    private let state = Mutex(State())

    init(_ id: String, defaultExecutableName: String) {
        descriptor = AgentDescriptor(
            id: AgentID(rawValue: id),
            displayName: id,
            sourceKind: .polled,
            defaultExecutableName: defaultExecutableName,
        )
    }

    var pendingPaths: [String?] {
        state.withLock { $0.pending.map(\.path) }
    }

    var cancelledCount: Int {
        state.withLock { $0.cancelledCount }
    }

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        await fetchQuota(executablePath: nil)
    }

    @concurrent
    func fetchQuota(executablePath: String?) async -> ProviderFetchResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLock { $0.pending.append((executablePath, continuation)) }
            }
        } onCancel: {
            state.withLock { $0.cancelledCount += 1 }
        }
    }

    func resolve(_ index: Int, with result: ProviderFetchResult) {
        state.withLock { $0.pending.remove(at: index).continuation }.resume(returning: result)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QuotaCoordinatorExecutablePathTests {
    private let agy = AgentID(rawValue: "agy")
    private let codex = AgentID(rawValue: "codex")

    @Test func changingExecutablePathSynchronouslyCancelsInFlightOldPathFetch() async throws {
        let provider = ControlledPathProvider("agy", defaultExecutableName: "agy")
        let store = SettingsStore(registeredAgentIDs: [agy])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [provider]),
            settingsStore: store,
        )

        let oldFetch = Task { await coordinator.refreshAll() }
        try await waitUntil("old path fetch starts") { provider.pendingPaths == [nil] }

        store.setExecutablePath("/custom/agy", for: agy)
        #expect(provider.cancelledCount == 1)

        try await waitUntil("new path fetch starts") { provider.pendingPaths == [nil, "/custom/agy"] }
        provider.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.1)))
        await oldFetch.value
        #expect(coordinator.states[agy]?.snapshot == nil)

        provider.resolve(0, with: .success(makeSnapshot("agy", remaining: 0.9)))
        try await waitUntil("new path result applies") {
            coordinator.states[agy]?.snapshot == makeSnapshot("agy", remaining: 0.9)
        }
    }

    @Test func changingExecutablePathImmediatelyRefetchesOnlyThatEnabledAgent() async throws {
        let tempDir = try TemporaryDirectory()
        let validJSON =
            #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":["#
            + #"{"name":"Gemini","buckets":["#
            + #"{"id":"w","name":"Weekly","window":"weekly","remaining_fraction":0.77}]}]}}}"#
        let fixture = tempDir.file("usage.json")
        try validJSON.write(to: fixture, atomically: true, encoding: .utf8)
        let customAgy = try tempDir.makeScript("custom-agy", body: #"cat "\#(fixture.path)""#)
        let missingPath = tempDir.file("missing-agy").path

        let locator = ExecutableLocator(
            configuration: .init(
                environment: ["PATH": "/usr/bin:/bin", "HOME": tempDir.path],
                standardDirectories: [],
            )
        )
        let agyProvider = AgyQuotaProvider(locator: locator)
        let codexProvider = PathRecordingProvider("codex", defaultExecutableName: "codex") { _ in
            .success(makeSnapshot("codex"))
        }

        let store = SettingsStore(registeredAgentIDs: [agy, codex])
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [agyProvider, codexProvider]),
            settingsStore: store,
        )

        await coordinator.refreshAll()
        #expect(coordinator.states[agy]?.issue == .notInstalled)
        #expect(codexProvider.receivedPaths == [nil])

        store.setExecutablePath(customAgy.path, for: agy)
        try await waitUntil("agy refetches with custom path") {
            coordinator.states[agy]?.snapshot?.groups.first?.buckets.first?.remainingPercent == 77
        }
        #expect(coordinator.states[agy]?.issue == nil)
        #expect(codexProvider.receivedPaths == [nil])

        store.setExecutablePath(missingPath, for: agy)
        try await waitUntil("agy reports configured executable not found") {
            coordinator.states[agy]?.issue == .configuredExecutableNotFound(path: missingPath)
        }
        #expect(coordinator.states[agy]?.snapshot == nil)
        #expect(codexProvider.receivedPaths == [nil])

        store.setExecutablePath("", for: agy)
        try await waitUntil("agy falls back to auto lookup after clearing path") {
            coordinator.states[agy]?.issue == .notInstalled
        }
        #expect(codexProvider.receivedPaths == [nil])
    }

    @Test func changingExecutablePathOfDisabledAgentDoesNotFetchUntilReEnabled() async throws {
        let provider = PathRecordingProvider("codex", defaultExecutableName: "codex") { path in
            if path == "/custom/codex" {
                return .success(makeSnapshot("codex", remaining: 0.91))
            }
            return .failure(.notInstalled)
        }
        let store = SettingsStore(
            registeredAgentIDs: [codex],
            initialSettings: AppSettings(agentOrder: [codex], disabledAgentIDs: [codex]),
        )
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: [provider]),
            settingsStore: store,
        )

        store.setExecutablePath("/custom/codex", for: codex)
        try await Task.sleep(for: .milliseconds(50))
        #expect(provider.receivedPaths.isEmpty)

        store.setAgentEnabled(true, for: codex)
        try await waitUntil("re-enabled agent fetches with saved path") {
            provider.receivedPaths == ["/custom/codex"]
                && coordinator.states[codex]?.snapshot == makeSnapshot("codex", remaining: 0.91)
        }
    }

    @Test func fourthProviderWithCustomExecutablePathWorksWithoutChangingDomainOrApplication() async throws {
        let fourthID = AgentID(rawValue: "fourth")
        let fourthProvider = PathRecordingProvider("fourth", defaultExecutableName: "fourth-cli") { path in
            path == "/opt/fourth"
                ? .success(makeSnapshot("fourth", remaining: 0.64))
                : .failure(.notInstalled)
        }
        let registry = ProviderRegistry(providers: [
            FakeProvider("agy") { .success(makeSnapshot("agy")) },
            FakeProvider("claude", sourceKind: .passive) { .failure(.notConnected) },
            FakeProvider("codex") { .failure(.notInstalled) },
            fourthProvider,
        ])
        let store = SettingsStore(registeredAgentIDs: registry.descriptors.map(\.id))
        let coordinator = QuotaCoordinator(registry: registry, settingsStore: store)
        struct NoOpClaudeIntegration: ClaudeIntegrationControlling {
            @concurrent
            func status() async -> ClaudeIntegrationStatus { .notInstalled }
            @concurrent
            func install() async -> ClaudeIntegrationStatus { .notInstalled }
            @concurrent
            func uninstall() async -> ClaudeIntegrationUninstallResult { .cleanedUpWithoutModifyingSettings }
        }
        let settingsVM = SettingsViewModel(
            settingsStore: store,
            coordinator: coordinator,
            loginItemController: MockLoginItemController(),
            claudeIntegration: NoOpClaudeIntegration(),
        )

        #expect(settingsVM.cliAgents.map(\.id) == [fourthID])

        settingsVM.setExecutablePath("/opt/fourth", for: fourthID)
        try await waitUntil("fourth provider refetches with custom path") {
            coordinator.states[fourthID]?.snapshot == makeSnapshot("fourth", remaining: 0.64)
        }
        #expect(fourthProvider.receivedPaths == ["/opt/fourth"])
    }
}
