import Observation

/// Fetches quota from every provider and keeps the latest state of each agent.
///
/// Agents are fetched in parallel, and a failing or slow agent never holds back the others. Starting
/// a new fetch for an agent cancels its previous one, and a result is only applied if no newer fetch
/// for that agent has started since, so an outdated result can never overwrite a newer one.
@Observable
final class QuotaCoordinator {
    private(set) var states: [AgentID: AgentQuotaState]
    /// The interval of the running automatic refresh, or `nil` when refreshing only on request.
    private(set) var autoRefreshInterval: Duration?

    @ObservationIgnored private let registry: ProviderRegistry
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private var generations: [AgentID: Int] = [:]
    @ObservationIgnored private var inFlight: [AgentID: InFlightFetch] = [:]
    @ObservationIgnored private var autoRefreshTask: Task<Void, Never>?

    init(registry: ProviderRegistry, clock: any WallClock = SystemWallClock()) {
        self.registry = registry
        self.clock = clock
        states = Dictionary(
            uniqueKeysWithValues: registry.descriptors.map { ($0.id, AgentQuotaState(agentID: $0.id)) }
        )
    }

    var descriptors: [AgentDescriptor] {
        registry.descriptors
    }

    /// Fetches every agent, for example when the user asks for a refresh.
    func refreshAll() async {
        await refresh(registry.descriptors.map(\.id))
    }

    /// Re-reads the agents whose data arrives on its own, without querying the polled agents.
    func reloadPassiveSources() async {
        await refresh(registry.descriptors.filter { $0.sourceKind == .passive }.map(\.id))
    }

    /// Fetches the given agents in parallel and returns once every fetch has finished or been superseded.
    func refresh(_ agentIDs: [AgentID]) async {
        var seen = Set<AgentID>()
        let fetches = agentIDs.filter { seen.insert($0).inserted }.compactMap(startFetch)

        await withTaskGroup(of: FinishedFetch.self) { group in
            for fetch in fetches {
                group.addTask {
                    let result = await withTaskCancellationHandler {
                        await fetch.task.value
                    } onCancel: {
                        fetch.task.cancel()
                    }
                    return FinishedFetch(agentID: fetch.agentID, generation: fetch.generation, result: result)
                }
            }
            for await finished in group {
                finish(finished)
            }
        }
    }

    /// Refreshes every agent now and then after each `interval`, replacing any running schedule.
    func startAutoRefresh(every interval: Duration) {
        stopAutoRefresh()
        autoRefreshInterval = interval
        let clock = clock
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await refreshAll()
                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        autoRefreshInterval = nil
    }

    private func startFetch(for agentID: AgentID) -> InFlightFetch? {
        guard let provider = registry.provider(for: agentID) else { return nil }
        inFlight[agentID]?.task.cancel()
        let generation = generations[agentID, default: 0] + 1
        generations[agentID] = generation
        let fetch = InFlightFetch(
            agentID: agentID,
            generation: generation,
            task: Task { await provider.fetchQuota() },
        )
        inFlight[agentID] = fetch
        states[agentID, default: AgentQuotaState(agentID: agentID)].beginRefresh()
        return fetch
    }

    private func finish(_ finished: FinishedFetch) {
        guard let current = inFlight[finished.agentID], current.generation == finished.generation else {
            // A newer fetch has started; its result will be applied instead.
            return
        }
        inFlight[finished.agentID] = nil
        if current.task.isCancelled {
            // The result of a cancelled fetch reflects the cancellation, not the agent.
            states[finished.agentID]?.endRefreshWithoutResult()
        } else {
            states[finished.agentID]?.apply(finished.result)
        }
    }
}

nonisolated private struct InFlightFetch: Sendable {
    let agentID: AgentID
    let generation: Int
    let task: Task<ProviderFetchResult, Never>
}

nonisolated private struct FinishedFetch: Sendable {
    let agentID: AgentID
    let generation: Int
    let result: ProviderFetchResult
}
