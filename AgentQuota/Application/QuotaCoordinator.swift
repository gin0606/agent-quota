import Foundation
import Observation

/// Fetches quota from every enabled provider and keeps the latest state of each agent.
///
/// Agents are fetched in parallel, and a failing or slow agent never holds back the others. Starting
/// a new fetch for an agent cancels its previous one, and a result is only applied if no newer fetch
/// for that agent has started since, so an outdated result can never overwrite a newer one.
@Observable
final class QuotaCoordinator {
    private(set) var states: [AgentID: AgentQuotaState]
    /// The interval of the running automatic refresh, or `nil` when refreshing only on request.
    private(set) var autoRefreshInterval: Duration?
    /// When the most recent full refresh applied a non-cancelled result.
    private(set) var lastRefreshedAt: Date?

    @ObservationIgnored private let registry: ProviderRegistry
    @ObservationIgnored private let settingsStore: SettingsStore?
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private var generations: [AgentID: Int] = [:]
    @ObservationIgnored private var inFlight: [AgentID: InFlightFetch] = [:]
    @ObservationIgnored private var autoRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var isAutoRefreshActive = false

    init(
        registry: ProviderRegistry,
        settingsStore: SettingsStore? = nil,
        clock: any WallClock = SystemWallClock(),
        initialStates: [AgentID: AgentQuotaState] = [:],
        initialLastRefreshedAt: Date? = nil,
    ) {
        self.registry = registry
        self.settingsStore = settingsStore
        self.clock = clock
        lastRefreshedAt = initialLastRefreshedAt
        states = Dictionary(
            uniqueKeysWithValues: registry.descriptors.map { descriptor in
                if let initial = initialStates[descriptor.id] {
                    precondition(
                        initial.agentID == descriptor.id,
                        "Initial AgentQuotaState agentID must match dictionary key",
                    )
                    return (descriptor.id, initial)
                }
                return (descriptor.id, AgentQuotaState(agentID: descriptor.id))
            }
        )
        settingsStore?
            .observeChanges { [weak self] change in
                self?.handleSettingsChange(change)
            }
    }

    var descriptors: [AgentDescriptor] {
        registry.descriptors
    }

    /// Enabled registered agent IDs in configured display order.
    var enabledAgentIDs: [AgentID] {
        let registeredIDs = registry.descriptors.map(\.id)
        guard let settingsStore else { return registeredIDs }
        return settingsStore.settings.enabledAgentIDs(from: registeredIDs)
    }

    /// Enabled agent states in configured display order.
    var orderedEnabledStates: [AgentQuotaState] {
        enabledAgentIDs.compactMap { states[$0] }
    }

    /// Fetches every enabled agent, for example when the user asks for a refresh.
    func refreshAll() async {
        await performRefresh(enabledAgentIDs, updatesLastRefreshedAt: true)
    }

    /// Re-reads enabled agents whose data arrives on its own, without querying polled agents.
    func reloadPassiveSources() async {
        let passiveIDs = enabledAgentIDs.filter { id in
            registry.provider(for: id)?.descriptor.sourceKind == .passive
        }
        await performRefresh(passiveIDs, updatesLastRefreshedAt: false)
    }

    /// Fetches the given enabled agents in parallel and returns once every fetch has finished or been superseded.
    func refresh(_ agentIDs: [AgentID]) async {
        await performRefresh(agentIDs, updatesLastRefreshedAt: false)
    }

    /// Activates automatic refresh management according to the configured `RefreshInterval`.
    /// When the interval is `.manual`, no periodic timer runs, but switching to a timed interval later
    /// will automatically start scheduling.
    func startAutoRefresh() {
        isAutoRefreshActive = true
        let interval = settingsStore?.settings.refreshInterval ?? .defaultValue
        if let duration = interval.duration {
            scheduleAutoRefresh(every: duration)
        } else {
            cancelAutoRefreshSchedule()
        }
    }

    /// Refreshes every enabled agent now and then after each `interval`, replacing any running schedule.
    func startAutoRefresh(every interval: Duration) {
        isAutoRefreshActive = true
        scheduleAutoRefresh(every: interval)
    }

    /// Stops automatic refresh scheduling without cancelling an already in-flight refresh cycle.
    func stopAutoRefresh() {
        isAutoRefreshActive = false
        cancelAutoRefreshSchedule()
    }

    private func scheduleAutoRefresh(every interval: Duration) {
        cancelAutoRefreshSchedule()
        autoRefreshInterval = interval
        let clock = clock
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await runAutoRefreshCycle()
                guard !Task.isCancelled else { return }
                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func cancelAutoRefreshSchedule() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        autoRefreshInterval = nil
    }

    /// Runs a full refresh in an unstructured task so stopping auto-refresh or switching to `.manual`
    /// stops the periodic timer without cancelling an already in-flight CLI fetch.
    private func runAutoRefreshCycle() async {
        let cycle = Task { [weak self] in
            await self?.refreshAll()
        }
        await cycle.value
    }

    private func performRefresh(_ agentIDs: [AgentID], updatesLastRefreshedAt: Bool) async {
        var seen = Set<AgentID>()
        let fetches = agentIDs.filter { seen.insert($0).inserted }
            .compactMap { id in
                startFetch(for: id, updatesLastRefreshedAt: updatesLastRefreshedAt)
            }

        await withTaskGroup(of: FinishedFetch.self) { group in
            for fetch in fetches {
                group.addTask {
                    let result = await withTaskCancellationHandler {
                        await fetch.task.value
                    } onCancel: {
                        fetch.task.cancel()
                    }
                    return FinishedFetch(
                        agentID: fetch.agentID,
                        generation: fetch.generation,
                        result: result,
                        updatesLastRefreshedAt: fetch.updatesLastRefreshedAt,
                    )
                }
            }
            for await finished in group {
                finish(finished)
            }
        }
    }

    private func isEnabled(_ agentID: AgentID) -> Bool {
        guard let settingsStore else { return true }
        return settingsStore.settings.isEnabled(agentID)
    }

    private func configuredExecutablePath(for descriptor: AgentDescriptor) -> String? {
        guard descriptor.supportsExecutablePath else { return nil }
        return settingsStore?.settings.executablePath(for: descriptor.id)
    }

    private func handleSettingsChange(_ change: SettingsChange) {
        let idsToRefresh = applyAgentSettingChanges(from: change.previous, to: change.current)
        applyRefreshIntervalChange(from: change.previous.refreshInterval, to: change.current.refreshInterval)

        if !idsToRefresh.isEmpty {
            Task { [weak self] in
                guard let self else { return }
                await refresh(idsToRefresh)
            }
        }
    }

    private func applyAgentSettingChanges(from previous: AppSettings, to current: AppSettings) -> [AgentID] {
        var idsToRefresh: [AgentID] = []
        for descriptor in registry.descriptors {
            let id = descriptor.id
            let wasEnabled = previous.isEnabled(id)
            let isNowEnabled = current.isEnabled(id)

            if wasEnabled, !isNowEnabled {
                cancelFetch(for: id)
            } else if isNowEnabled, shouldRefetch(descriptor, from: previous, to: current) {
                cancelFetch(for: id)
                idsToRefresh.append(id)
            }
        }
        return idsToRefresh
    }

    private func shouldRefetch(
        _ descriptor: AgentDescriptor,
        from previous: AppSettings,
        to current: AppSettings,
    ) -> Bool {
        if !previous.isEnabled(descriptor.id) {
            return true
        }
        guard descriptor.supportsExecutablePath else { return false }
        return previous.executablePath(for: descriptor.id) != current.executablePath(for: descriptor.id)
    }

    private func applyRefreshIntervalChange(from previous: RefreshInterval, to current: RefreshInterval) {
        guard isAutoRefreshActive, previous != current else { return }
        if let duration = current.duration {
            scheduleAutoRefresh(every: duration)
        } else {
            cancelAutoRefreshSchedule()
        }
    }

    private func cancelFetch(for agentID: AgentID) {
        generations[agentID, default: 0] += 1
        inFlight.removeValue(forKey: agentID)?.task.cancel()
        states[agentID]?.endRefreshWithoutResult()
    }

    private func startFetch(for agentID: AgentID, updatesLastRefreshedAt: Bool) -> InFlightFetch? {
        guard isEnabled(agentID), let provider = registry.provider(for: agentID) else { return nil }
        let inheritsFullRefresh =
            inFlight[agentID].map { $0.updatesLastRefreshedAt && !$0.task.isCancelled } == true
        inFlight[agentID]?.task.cancel()
        let generation = generations[agentID, default: 0] + 1
        generations[agentID] = generation
        let executablePath = configuredExecutablePath(for: provider.descriptor)
        let fetch = InFlightFetch(
            agentID: agentID,
            generation: generation,
            task: Task { await provider.fetchQuota(executablePath: executablePath) },
            updatesLastRefreshedAt: updatesLastRefreshedAt || inheritsFullRefresh,
        )
        inFlight[agentID] = fetch
        states[agentID, default: AgentQuotaState(agentID: agentID)].beginRefresh()
        return fetch
    }

    private func finish(_ finished: FinishedFetch) {
        guard let current = inFlight[finished.agentID], current.generation == finished.generation else {
            // A newer fetch has started or this agent was disabled; discard the stale result.
            return
        }
        inFlight[finished.agentID] = nil
        if current.task.isCancelled || !isEnabled(finished.agentID) {
            // The result of a cancelled fetch reflects the cancellation, not the agent.
            states[finished.agentID]?.endRefreshWithoutResult()
        } else {
            states[finished.agentID]?.apply(finished.result)
            if finished.updatesLastRefreshedAt {
                lastRefreshedAt = clock.now
            }
        }
    }
}

nonisolated private struct InFlightFetch: Sendable {
    let agentID: AgentID
    let generation: Int
    let task: Task<ProviderFetchResult, Never>
    let updatesLastRefreshedAt: Bool
}

nonisolated private struct FinishedFetch: Sendable {
    let agentID: AgentID
    let generation: Int
    let result: ProviderFetchResult
    let updatesLastRefreshedAt: Bool
}
