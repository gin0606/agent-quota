import Foundation

nonisolated enum QuotaWindow: Hashable, Sendable {
    case fiveHour
    case weekly
    /// A window this app does not know about, carrying the agent's own identifier for it.
    case other(String)
}

/// One limit of an agent, normalized to the remaining share regardless of how the agent reports it.
nonisolated struct QuotaBucket: Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let window: QuotaWindow
    /// Remaining share of the limit in `0...1`.
    let remainingFraction: Double
    let resetsAt: Date?

    /// `remainingFraction` is clamped to `0...1`, and `NaN` is treated as nothing remaining.
    init(id: String, title: String, window: QuotaWindow, remainingFraction: Double, resetsAt: Date?) {
        self.id = id
        self.title = title
        self.window = window
        self.remainingFraction = remainingFraction.isNaN ? 0 : min(max(remainingFraction, 0), 1)
        self.resetsAt = resetsAt
    }

    /// Remaining share in whole percent, rounded to the nearest integer.
    var remainingPercent: Int {
        Int((remainingFraction * 100).rounded())
    }

    /// Whether the window has already reset at `date`, which makes `remainingFraction` outdated.
    func isExpired(at date: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= date
    }
}

/// Buckets that share a limit, such as a family of models.
nonisolated struct QuotaGroup: Hashable, Sendable, Identifiable {
    let id: String
    /// `nil` when the agent has a single group, which needs no heading.
    let title: String?
    let buckets: [QuotaBucket]
}

nonisolated struct AgentQuotaSnapshot: Hashable, Sendable {
    let agentID: AgentID
    let groups: [QuotaGroup]
    /// When the data was fetched or, for passive sources, last received.
    let updatedAt: Date
}
