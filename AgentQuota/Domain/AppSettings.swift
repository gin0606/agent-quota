import Foundation

nonisolated enum RefreshInterval: String, CaseIterable, Hashable, Sendable, Codable {
    case fiveMinutes = "5m"
    case tenMinutes = "10m"
    case fifteenMinutes = "15m"
    case manual = "manual"

    static let defaultValue: Self = .fiveMinutes

    /// The interval between automatic refreshes, or `nil` when refreshing manually only.
    var duration: Duration? {
        switch self {
        case .fiveMinutes:
            .seconds(5 * 60)
        case .tenMinutes:
            .seconds(10 * 60)
        case .fifteenMinutes:
            .seconds(15 * 60)
        case .manual:
            nil
        }
    }
}

/// Persistence boundary for `AppSettings`, keeping storage format details outside Domain and Application.
protocol SettingsPersisting {
    func load() -> AppSettings?
    func save(_ settings: AppSettings)
}

/// Persisted user preferences for agent ordering, visibility, refresh cadence, and CLI paths.
nonisolated struct AppSettings: Hashable, Sendable {
    private(set) var agentOrder: [AgentID]
    private(set) var disabledAgentIDs: Set<AgentID>
    var refreshInterval: RefreshInterval
    /// User-configured executable paths keyed by agent ID. Agents using automatic lookup are omitted.
    private(set) var executablePaths: [AgentID: String]

    init(
        agentOrder: [AgentID] = [],
        disabledAgentIDs: Set<AgentID> = [],
        refreshInterval: RefreshInterval = .defaultValue,
        executablePaths: [AgentID: String] = [:],
    ) {
        self.agentOrder = Self.deduplicated(agentOrder)
        self.disabledAgentIDs = disabledAgentIDs
        self.refreshInterval = refreshInterval
        self.executablePaths = Self.normalizedExecutablePaths(executablePaths)
    }

    static func defaultSettings(for registeredAgentIDs: [AgentID]) -> Self {
        Self(
            agentOrder: registeredAgentIDs,
            disabledAgentIDs: [],
            refreshInterval: .defaultValue,
            executablePaths: [:],
        )
    }

    func isEnabled(_ agentID: AgentID) -> Bool {
        !disabledAgentIDs.contains(agentID)
    }

    func executablePath(for agentID: AgentID) -> String? {
        executablePaths[agentID]
    }

    mutating func setEnabled(_ isEnabled: Bool, for agentID: AgentID) {
        if isEnabled {
            disabledAgentIDs.remove(agentID)
        } else {
            disabledAgentIDs.insert(agentID)
        }
    }

    mutating func setExecutablePath(_ rawPath: String?, for agentID: AgentID) {
        if let normalized = Self.normalizedExecutablePath(rawPath) {
            executablePaths[agentID] = normalized
        } else {
            executablePaths.removeValue(forKey: agentID)
        }
    }

    /// Returns registered agents in configured display order, appending any newly registered agents at the end.
    func orderedRegisteredIDs(from registeredIDs: [AgentID]) -> [AgentID] {
        let registeredSet = Set(registeredIDs)
        return Self.deduplicated(agentOrder.filter(registeredSet.contains) + registeredIDs)
    }

    /// Returns enabled registered agents in configured display order.
    func enabledAgentIDs(from registeredIDs: [AgentID]) -> [AgentID] {
        orderedRegisteredIDs(from: registeredIDs).filter(isEnabled)
    }

    /// Reconciles stored settings against currently registered agents, preserving unknown IDs and
    /// appending newly registered IDs at the end enabled by default.
    func reconciled(with registeredIDs: [AgentID]) -> Self {
        Self(
            agentOrder: Self.deduplicated(agentOrder + registeredIDs),
            disabledAgentIDs: disabledAgentIDs,
            refreshInterval: refreshInterval,
            executablePaths: executablePaths,
        )
    }

    /// Replaces the display order of `registeredIDs` while preserving the existing relative order of
    /// omitted registered agents and retaining unknown agent IDs.
    func updatingOrder(of registeredIDs: [AgentID], to orderedRegisteredIDs: [AgentID]) -> Self {
        let registeredSet = Set(registeredIDs)
        let unknownIDs = agentOrder.filter { !registeredSet.contains($0) }
        let reorderedRegistered = orderedRegisteredIDs.filter(registeredSet.contains)
        let existingRegistered = self.orderedRegisteredIDs(from: registeredIDs)
        return Self(
            agentOrder: Self.deduplicated(reorderedRegistered + existingRegistered + unknownIDs),
            disabledAgentIDs: disabledAgentIDs,
            refreshInterval: refreshInterval,
            executablePaths: executablePaths,
        )
    }

    /// Trims surrounding whitespace and maps empty strings to `nil`.
    static func normalizedExecutablePath(_ rawPath: String?) -> String? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func deduplicated(_ ids: [AgentID]) -> [AgentID] {
        var seen = Set<AgentID>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func normalizedExecutablePaths(_ paths: [AgentID: String]) -> [AgentID: String] {
        var normalized: [AgentID: String] = [:]
        for (id, rawPath) in paths {
            if let path = normalizedExecutablePath(rawPath) {
                normalized[id] = path
            }
        }
        return normalized
    }
}
