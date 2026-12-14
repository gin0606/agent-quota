/// Why quota data for an agent could not be obtained.
nonisolated enum ProviderIssue: Hashable, Sendable {
    case notInstalled
    case notAuthenticated
    /// The agent only reports quota through an integration that is not enabled or is no longer connected.
    case notConnected
    /// The integration is enabled, but the agent has not written any quota data yet.
    case waitingForData
    /// A failure that may resolve on its own, such as a timeout or malformed output.
    case unavailable(reason: String)

    /// Whether previously obtained data no longer describes the user's situation and must be discarded.
    /// Transient failures keep the last data, which is still the best known value.
    var invalidatesPreviousSnapshot: Bool {
        switch self {
        case .notInstalled, .notAuthenticated, .notConnected, .waitingForData:
            true
        case .unavailable:
            false
        }
    }
}

nonisolated enum ProviderFetchResult: Hashable, Sendable {
    case success(AgentQuotaSnapshot)
    case failure(ProviderIssue)
}

/// What the app currently knows about one agent's quota.
nonisolated struct AgentQuotaState: Hashable, Sendable {
    let agentID: AgentID
    /// The most recent data that still applies. Kept across transient failures.
    private(set) var snapshot: AgentQuotaSnapshot?
    /// The problem from the latest fetch, or `nil` if it succeeded.
    private(set) var issue: ProviderIssue?
    private(set) var isRefreshing = false

    /// The state before the first fetch has finished.
    init(agentID: AgentID) {
        self.agentID = agentID
    }

    /// Whether no fetch has finished yet.
    var isAwaitingFirstResult: Bool {
        snapshot == nil && issue == nil
    }

    mutating func beginRefresh() {
        isRefreshing = true
    }

    /// Ends a refresh whose result was discarded, for example because it was cancelled.
    mutating func endRefreshWithoutResult() {
        isRefreshing = false
    }

    mutating func apply(_ result: ProviderFetchResult) {
        isRefreshing = false
        switch result {
        case .success(let newSnapshot):
            snapshot = newSnapshot
            issue = nil
        case .failure(let newIssue):
            if newIssue.invalidatesPreviousSnapshot {
                snapshot = nil
            }
            issue = newIssue
        }
    }
}
