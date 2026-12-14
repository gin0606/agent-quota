import Foundation

/// Deterministic fixtures covering popover, agent quota, settings, login-item, and Claude
/// integration states for SwiftUI previews and snapshot tests.
enum PreviewFixtures {
    /// Fixed reference instant (`2026-12-14T12:00:00Z`) used across all fixture timestamps.
    static let referenceDate = Date(timeIntervalSince1970: 1_797_249_600)

    static let agyID = AgentID(rawValue: "agy")
    static let claudeID = AgentID(rawValue: "claude")
    static let codexID = AgentID(rawValue: "codex")

    static let sampleDescriptors: [AgentDescriptor] = [
        AgentDescriptor(id: agyID, displayName: "agy", sourceKind: .polled, defaultExecutableName: "agy"),
        AgentDescriptor(id: claudeID, displayName: "Claude", sourceKind: .passive),
        AgentDescriptor(id: codexID, displayName: "Codex", sourceKind: .polled, defaultExecutableName: "codex"),
    ]

    static let multiGroupSnapshot = AgentQuotaSnapshot(
        agentID: agyID,
        groups: [
            QuotaGroup(
                id: "gemini",
                title: "Gemini Models",
                buckets: [
                    QuotaBucket(
                        id: "gemini-5h",
                        title: "Five Hour Limit",
                        window: .fiveHour,
                        remainingFraction: 0.84,
                        resetsAt: referenceDate.addingTimeInterval(2 * 3_600),
                    ),
                    QuotaBucket(
                        id: "gemini-weekly",
                        title: "Weekly Limit",
                        window: .weekly,
                        remainingFraction: 0.09,
                        resetsAt: referenceDate.addingTimeInterval(36 * 3_600),
                    ),
                ],
            ),
            QuotaGroup(
                id: "third-party",
                title: "Claude & GPT Models",
                buckets: [
                    QuotaBucket(
                        id: "3p-5h",
                        title: "Five Hour Limit",
                        window: .fiveHour,
                        remainingFraction: 1.0,
                        resetsAt: referenceDate.addingTimeInterval(4 * 3_600),
                    ),
                    QuotaBucket(
                        id: "3p-weekly",
                        title: "Weekly Limit",
                        window: .weekly,
                        remainingFraction: 0.62,
                        resetsAt: referenceDate.addingTimeInterval(5 * 24 * 3_600),
                    ),
                ],
            ),
        ],
        updatedAt: referenceDate.addingTimeInterval(-90),
    )

    static let singleGroupSnapshot = AgentQuotaSnapshot(
        agentID: codexID,
        groups: [
            QuotaGroup(
                id: "codex",
                title: nil,
                buckets: [
                    QuotaBucket(
                        id: "codex-5h",
                        title: "5-Hour Window",
                        window: .fiveHour,
                        remainingFraction: 0.78,
                        resetsAt: referenceDate.addingTimeInterval(3 * 3_600),
                    ),
                    QuotaBucket(
                        id: "codex-weekly",
                        title: "Weekly Window",
                        window: .weekly,
                        remainingFraction: 0.55,
                        resetsAt: referenceDate.addingTimeInterval(4 * 24 * 3_600),
                    ),
                ],
            )
        ],
        updatedAt: referenceDate.addingTimeInterval(-45),
    )

    static let expiredPassiveSnapshot = AgentQuotaSnapshot(
        agentID: claudeID,
        groups: [
            QuotaGroup(
                id: "claude",
                title: nil,
                buckets: [
                    QuotaBucket(
                        id: "five_hour",
                        title: "5-Hour Window",
                        window: .fiveHour,
                        remainingFraction: 0.35,
                        resetsAt: referenceDate.addingTimeInterval(-20 * 60),
                    ),
                    QuotaBucket(
                        id: "seven_day",
                        title: "Weekly Window",
                        window: .weekly,
                        remainingFraction: 0.72,
                        resetsAt: referenceDate.addingTimeInterval(3 * 24 * 3_600),
                    ),
                ],
            )
        ],
        updatedAt: referenceDate.addingTimeInterval(-3 * 3_600),
    )

    static let loadingState = AgentQuotaState(agentID: agyID, isRefreshing: true)
    static let normalMultiGroupState = AgentQuotaState(agentID: agyID, snapshot: multiGroupSnapshot)
    static let normalSingleGroupState = AgentQuotaState(agentID: codexID, snapshot: singleGroupSnapshot)
    static let expiredPassiveCacheState = AgentQuotaState(agentID: claudeID, snapshot: expiredPassiveSnapshot)
    static let transientFailureWithPreviousState = AgentQuotaState(
        agentID: codexID,
        snapshot: singleGroupSnapshot,
        issue: .unavailable(reason: "codex did not respond in time"),
    )
    static let notInstalledState = AgentQuotaState(agentID: agyID, issue: .notInstalled)
    static let configuredExecutableNotFoundState = AgentQuotaState(
        agentID: codexID,
        issue: .configuredExecutableNotFound(path: "/opt/custom/bin/codex"),
    )
    static let notAuthenticatedState = AgentQuotaState(agentID: agyID, issue: .notAuthenticated)
    static let notConnectedState = AgentQuotaState(agentID: claudeID, issue: .notConnected)
    static let waitingForDataState = AgentQuotaState(agentID: claudeID, issue: .waitingForData)
}

extension PreviewFixtures {
    static func populatedPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [
                agyID: normalMultiGroupState,
                claudeID: expiredPassiveCacheState,
                codexID: normalSingleGroupState,
            ],
            lastRefreshedAt: referenceDate.addingTimeInterval(-45),
        )
    }

    static func loadingPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [
                agyID: AgentQuotaState(agentID: agyID, isRefreshing: true),
                claudeID: AgentQuotaState(agentID: claudeID, isRefreshing: true),
                codexID: AgentQuotaState(agentID: codexID, isRefreshing: true),
            ],
            lastRefreshedAt: nil,
        )
    }

    static func mixedIssuesPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [
                agyID: notInstalledState,
                claudeID: notConnectedState,
                codexID: transientFailureWithPreviousState,
            ],
            lastRefreshedAt: referenceDate.addingTimeInterval(-120),
        )
    }

    static func setupIssuesPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [
                agyID: notAuthenticatedState,
                claudeID: waitingForDataState,
                codexID: configuredExecutableNotFoundState,
            ],
            lastRefreshedAt: referenceDate.addingTimeInterval(-30),
        )
    }

    static func allDisabledPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [:],
            settings: AppSettings(
                agentOrder: sampleDescriptors.map(\.id),
                disabledAgentIDs: Set(sampleDescriptors.map(\.id)),
                refreshInterval: .manual,
            ),
            lastRefreshedAt: nil,
        )
    }

    static func partiallyDisabledPopoverViewModel() -> PopoverViewModel {
        makePopoverViewModel(
            states: [
                agyID: normalMultiGroupState,
                claudeID: expiredPassiveCacheState,
                codexID: AgentQuotaState(agentID: codexID, snapshot: singleGroupSnapshot, isRefreshing: true),
            ],
            settings: AppSettings(
                agentOrder: [codexID, agyID, claudeID],
                disabledAgentIDs: [agyID],
                refreshInterval: .tenMinutes,
            ),
            lastRefreshedAt: referenceDate.addingTimeInterval(-30),
        )
    }

    static func makePopoverViewModel(
        states: [AgentID: AgentQuotaState],
        descriptors: [AgentDescriptor] = sampleDescriptors,
        settings: AppSettings? = nil,
        lastRefreshedAt: Date? = referenceDate.addingTimeInterval(-60),
    ) -> PopoverViewModel {
        let clock = FixedPreviewClock(now: referenceDate)
        let providers = descriptors.map { descriptor in
            StaticPreviewProvider(
                descriptor: descriptor,
                result: previewResult(for: states[descriptor.id]),
            )
        }
        let store = SettingsStore(
            registeredAgentIDs: descriptors.map(\.id),
            initialSettings: settings,
        )
        let coordinator = QuotaCoordinator(
            registry: ProviderRegistry(providers: providers),
            settingsStore: store,
            clock: clock,
            initialStates: states,
            initialLastRefreshedAt: lastRefreshedAt,
        )
        return PopoverViewModel(coordinator: coordinator, clock: clock)
    }

    static func defaultSettingsViewModel() -> SettingsViewModel {
        makeSettingsViewModel(
            settings: AppSettings.defaultSettings(for: sampleDescriptors.map(\.id)),
            loginItemStatus: .notRegistered,
            claudeIntegrationStatus: .notInstalled,
        )
    }

    static func configuredSettingsViewModel() -> SettingsViewModel {
        makeSettingsViewModel(
            settings: AppSettings(
                agentOrder: [codexID, agyID, claudeID],
                disabledAgentIDs: [agyID],
                refreshInterval: .tenMinutes,
                executablePaths: [codexID: "/opt/homebrew/bin/codex"],
            ),
            loginItemStatus: .enabled,
            claudeIntegrationStatus: .installed(wrapsExistingCommand: true),
        )
    }

    static func loginItemRequiresApprovalSettingsViewModel() -> SettingsViewModel {
        makeSettingsViewModel(
            settings: AppSettings(
                agentOrder: sampleDescriptors.map(\.id),
                disabledAgentIDs: [],
                refreshInterval: .fifteenMinutes,
                executablePaths: [agyID: "/Users/example/.local/bin/agy"],
            ),
            loginItemStatus: .requiresApproval,
            claudeIntegrationStatus: .installed(wrapsExistingCommand: false),
        )
    }

    static func claudeExternallyModifiedSettingsViewModel() -> SettingsViewModel {
        makeSettingsViewModel(
            settings: AppSettings(
                agentOrder: sampleDescriptors.map(\.id),
                disabledAgentIDs: [],
                refreshInterval: .manual,
                executablePaths: [:],
            ),
            loginItemStatus: .notFound,
            loginItemErrorMessage: "Login item service could not be located.",
            claudeIntegrationStatus: .externallyModified(currentCommand: "npx custom-statusline"),
            claudeIntegrationMessage: "settings.json now points to another statusLine command.",
        )
    }

    static func claudeErrorSettingsViewModel() -> SettingsViewModel {
        makeSettingsViewModel(
            settings: AppSettings.defaultSettings(for: sampleDescriptors.map(\.id)),
            loginItemStatus: .enabled,
            claudeIntegrationStatus: .externallyModified(currentCommand: nil),
            claudeIntegrationMessage: "Claude settings file is not a valid JSON object.",
            isClaudeIntegrationError: true,
        )
    }

    static func makeSettingsViewModel(
        descriptors: [AgentDescriptor] = sampleDescriptors,
        settings: AppSettings? = nil,
        loginItemStatus: LoginItemStatus = .notRegistered,
        loginItemErrorMessage: String? = nil,
        claudeIntegrationStatus: ClaudeIntegrationStatus = .notInstalled,
        claudeIntegrationMessage: String? = nil,
        isClaudeIntegrationError: Bool = false,
    ) -> SettingsViewModel {
        let store = SettingsStore(
            registeredAgentIDs: descriptors.map(\.id),
            initialSettings: settings,
        )
        return SettingsViewModel(
            settingsStore: store,
            descriptors: descriptors,
            loginItemController: PreviewLoginItemController(status: loginItemStatus),
            claudeIntegration: PreviewClaudeIntegration(statusValue: claudeIntegrationStatus),
            initialClaudeIntegrationStatus: claudeIntegrationStatus,
            initialLoginItemErrorMessage: loginItemErrorMessage,
            initialClaudeIntegrationMessage: claudeIntegrationMessage,
            initialIsClaudeIntegrationError: isClaudeIntegrationError,
        )
    }

    private static func previewResult(for state: AgentQuotaState?) -> ProviderFetchResult {
        if let issue = state?.issue {
            return .failure(issue)
        }
        if let snapshot = state?.snapshot {
            return .success(snapshot)
        }
        return .failure(.notInstalled)
    }
}

nonisolated private struct FixedPreviewClock: WallClock {
    let now: Date

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

nonisolated private struct StaticPreviewProvider: QuotaProvider {
    let descriptor: AgentDescriptor
    let result: ProviderFetchResult

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        result
    }

    @concurrent
    func fetchQuota(executablePath _: String?) async -> ProviderFetchResult {
        result
    }
}

nonisolated private struct PreviewLoginItemController: LoginItemControlling {
    let status: LoginItemStatus

    func register() {
        // Previews keep login item status fixed.
    }

    func unregister() {
        // Previews keep login item status fixed.
    }

    func openSystemSettings() {
        // Previews do not launch System Settings.
    }
}

nonisolated private struct PreviewClaudeIntegration: ClaudeIntegrationControlling {
    let statusValue: ClaudeIntegrationStatus

    @concurrent
    func status() async -> ClaudeIntegrationStatus {
        statusValue
    }

    @concurrent
    func install() async -> ClaudeIntegrationStatus {
        .installed(wrapsExistingCommand: false)
    }

    @concurrent
    func uninstall() async -> ClaudeIntegrationUninstallResult {
        .restoredSettings
    }
}
