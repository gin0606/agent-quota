import Foundation

/// Identifies an agent. A value type rather than a closed enum so that new agents can be added
/// without touching the domain, and so that persisted identifiers of unknown agents stay decodable.
nonisolated struct AgentID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String
}

/// How quota data reaches the app.
nonisolated enum QuotaSourceKind: Hashable, Sendable {
    /// The app actively queries the agent (for example by running its CLI) on a schedule.
    case polled
    /// The agent writes quota data on its own; the app only re-reads what was last received.
    case passive
}

nonisolated struct AgentDescriptor: Hashable, Sendable {
    let id: AgentID
    let displayName: String
    let sourceKind: QuotaSourceKind
    /// Default CLI binary name for agents that execute a CLI, or `nil` for non-CLI agents.
    let defaultExecutableName: String?

    init(
        id: AgentID,
        displayName: String,
        sourceKind: QuotaSourceKind,
        defaultExecutableName: String? = nil,
    ) {
        self.id = id
        self.displayName = displayName
        self.sourceKind = sourceKind
        let trimmed = defaultExecutableName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultExecutableName = trimmed?.isEmpty == false ? trimmed : nil
    }

    var supportsExecutablePath: Bool {
        defaultExecutableName != nil
    }
}
