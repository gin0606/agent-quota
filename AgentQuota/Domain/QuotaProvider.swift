import Foundation

/// Obtains the current quota of one agent.
nonisolated protocol QuotaProvider: Sendable {
    var descriptor: AgentDescriptor { get }

    /// Never throws: every failure is reported as a ``ProviderIssue`` so that one agent cannot stop the others.
    /// Runs off the main actor because implementations wait on processes and files.
    @concurrent
    func fetchQuota() async -> ProviderFetchResult

    /// Obtains the current quota using an optional user-configured executable path.
    /// Providers with `descriptor.supportsExecutablePath == true` must implement this method.
    @concurrent
    func fetchQuota(executablePath: String?) async -> ProviderFetchResult
}

extension QuotaProvider {
    /// Default implementation for non-CLI providers (`descriptor.supportsExecutablePath == false`).
    /// Ignores `executablePath` and delegates to ``fetchQuota()``.
    @concurrent
    func fetchQuota(executablePath _: String?) async -> ProviderFetchResult {
        precondition(
            !descriptor.supportsExecutablePath,
            "Providers with supportsExecutablePath == true must implement fetchQuota(executablePath:)",
        )
        return await fetchQuota()
    }
}

/// The available providers in their default order.
nonisolated struct ProviderRegistry: Sendable {
    let providers: [any QuotaProvider]

    /// - Precondition: Agent IDs are unique.
    init(providers: [any QuotaProvider]) {
        precondition(
            Set(providers.map(\.descriptor.id)).count == providers.count,
            "Each agent must have exactly one provider",
        )
        self.providers = providers
    }

    var descriptors: [AgentDescriptor] {
        providers.map(\.descriptor)
    }

    func provider(for id: AgentID) -> (any QuotaProvider)? {
        providers.first { $0.descriptor.id == id }
    }
}

/// The current time and waiting, replaceable in tests.
nonisolated protocol WallClock: Sendable {
    var now: Date { get }

    func sleep(for duration: Duration) async throws
}

nonisolated struct SystemWallClock: WallClock {
    var now: Date {
        Date()
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
