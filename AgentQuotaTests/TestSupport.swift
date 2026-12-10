import Foundation

@testable import AgentQuota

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
