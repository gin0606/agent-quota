/// Why quota data for an agent could not be obtained.
nonisolated enum ProviderIssue: Hashable, Sendable {
    case notInstalled
    /// A user-configured executable path was not a valid absolute or `~/`-prefixed executable file.
    case configuredExecutableNotFound(path: String)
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
        case .notInstalled, .configuredExecutableNotFound, .notAuthenticated, .notConnected, .waitingForData:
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
nonisolated struct AgentQuotaState: Hashable, Sendable, Identifiable {
    let agentID: AgentID
    /// The most recent data that still applies. Kept across transient failures.
    private(set) var snapshot: AgentQuotaSnapshot?
    /// The problem from the latest fetch, or `nil` if it succeeded.
    private(set) var issue: ProviderIssue?
    private(set) var isRefreshing = false

    var id: AgentID {
        agentID
    }

    init(
        agentID: AgentID,
        snapshot: AgentQuotaSnapshot? = nil,
        issue: ProviderIssue? = nil,
        isRefreshing: Bool = false,
    ) {
        precondition(
            snapshot == nil || snapshot?.agentID == agentID,
            "Snapshot agentID must match AgentQuotaState agentID",
        )
        precondition(
            issue?.invalidatesPreviousSnapshot != true || snapshot == nil,
            "Issues that invalidate previous snapshots must not retain a snapshot",
        )
        self.agentID = agentID
        self.snapshot = snapshot
        self.issue = issue
        self.isRefreshing = isRefreshing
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
