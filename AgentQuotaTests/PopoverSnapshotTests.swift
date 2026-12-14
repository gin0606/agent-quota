import Foundation
import SnapshotTesting
import SwiftUI
import Testing

@testable import AgentQuota

@Suite(.snapshots)
@MainActor
struct PopoverSnapshotTests {
    @Test func normalMixedLight() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.normalMixedViewModel(), autoRefreshOnAppear: false),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func normalMixedDark() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.normalMixedViewModel(), autoRefreshOnAppear: false),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func loadingLight() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: PreviewFixtures.loadingPopoverViewModel(), autoRefreshOnAppear: false),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func loadingDark() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: PreviewFixtures.loadingPopoverViewModel(), autoRefreshOnAppear: false),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func transientFailureLight() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.transientFailureViewModel(), autoRefreshOnAppear: false),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func transientFailureDark() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.transientFailureViewModel(), autoRefreshOnAppear: false),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func diagnosticAndExpiredStatesLight() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.diagnosticAndExpiredStatesViewModel(), autoRefreshOnAppear: false),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func diagnosticAndExpiredStatesDark() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.diagnosticAndExpiredStatesViewModel(), autoRefreshOnAppear: false),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func constrainedHeightScrollLight() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.diagnosticAndExpiredStatesViewModel(), autoRefreshOnAppear: false)
                .frame(maxHeight: PopoverView.maxPopoverHeight),
            colorScheme: .light,
            size: CGSize(width: PopoverView.popoverWidth, height: PopoverView.maxPopoverHeight),
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func constrainedHeightScrollDark() {
        let view = makeSnapshotHostView(
            PopoverView(viewModel: Self.diagnosticAndExpiredStatesViewModel(), autoRefreshOnAppear: false)
                .frame(maxHeight: PopoverView.maxPopoverHeight),
            colorScheme: .dark,
            size: CGSize(width: PopoverView.popoverWidth, height: PopoverView.maxPopoverHeight),
        )
        assertSnapshot(of: view, as: .image)
    }

    private static func normalMixedViewModel() -> PopoverViewModel {
        let activePassiveSnapshot = AgentQuotaSnapshot(
            agentID: PreviewFixtures.claudeID,
            groups: [
                QuotaGroup(
                    id: "claude",
                    title: nil,
                    buckets: [
                        QuotaBucket(
                            id: "five_hour",
                            title: "5-Hour Window",
                            window: .fiveHour,
                            remainingFraction: 0.38,
                            resetsAt: PreviewFixtures.referenceDate.addingTimeInterval(2 * 3_600 + 30 * 60),
                        ),
                        QuotaBucket(
                            id: "seven_day",
                            title: "Weekly Window",
                            window: .weekly,
                            remainingFraction: 0.72,
                            resetsAt: PreviewFixtures.referenceDate.addingTimeInterval(3 * 24 * 3_600),
                        ),
                    ],
                )
            ],
            updatedAt: PreviewFixtures.referenceDate.addingTimeInterval(-12 * 60),
        )

        return PreviewFixtures.makePopoverViewModel(
            states: [
                PreviewFixtures.agyID: PreviewFixtures.normalMultiGroupState,
                PreviewFixtures.claudeID: AgentQuotaState(
                    agentID: PreviewFixtures.claudeID,
                    snapshot: activePassiveSnapshot,
                ),
                PreviewFixtures.codexID: PreviewFixtures.normalSingleGroupState,
            ],
            lastRefreshedAt: PreviewFixtures.referenceDate.addingTimeInterval(-45),
        )
    }

    private static func transientFailureViewModel() -> PopoverViewModel {
        let activePassiveSnapshot = AgentQuotaSnapshot(
            agentID: PreviewFixtures.claudeID,
            groups: [
                QuotaGroup(
                    id: "claude",
                    title: nil,
                    buckets: [
                        QuotaBucket(
                            id: "five_hour",
                            title: "5-Hour Window",
                            window: .fiveHour,
                            remainingFraction: 0.64,
                            resetsAt: PreviewFixtures.referenceDate.addingTimeInterval(2 * 3_600),
                        )
                    ],
                )
            ],
            updatedAt: PreviewFixtures.referenceDate.addingTimeInterval(-15 * 60),
        )

        return PreviewFixtures.makePopoverViewModel(
            states: [
                PreviewFixtures.codexID: PreviewFixtures.transientFailureWithPreviousState,
                PreviewFixtures.agyID: AgentQuotaState(
                    agentID: PreviewFixtures.agyID,
                    issue: .unavailable(reason: "agy did not respond in time"),
                ),
                PreviewFixtures.claudeID: AgentQuotaState(
                    agentID: PreviewFixtures.claudeID,
                    snapshot: activePassiveSnapshot,
                ),
            ],
            settings: AppSettings(
                agentOrder: [PreviewFixtures.codexID, PreviewFixtures.agyID, PreviewFixtures.claudeID],
                disabledAgentIDs: [],
                refreshInterval: .fiveMinutes,
            ),
            lastRefreshedAt: PreviewFixtures.referenceDate.addingTimeInterval(-120),
        )
    }

    private static func diagnosticAndExpiredStatesViewModel() -> PopoverViewModel {
        let authID = AgentID(rawValue: "auth-cli")
        let claudeDisconnectedID = AgentID(rawValue: "claude-disconnected")
        let claudeWaitingID = AgentID(rawValue: "claude-waiting")
        let claudeExpiredID = AgentID(rawValue: "claude-expired")

        let descriptors: [AgentDescriptor] = [
            AgentDescriptor(
                id: PreviewFixtures.agyID,
                displayName: "agy",
                sourceKind: .polled,
                defaultExecutableName: "agy",
            ),
            AgentDescriptor(
                id: PreviewFixtures.codexID,
                displayName: "Codex",
                sourceKind: .polled,
                defaultExecutableName: "codex",
            ),
            AgentDescriptor(
                id: authID,
                displayName: "Auth CLI",
                sourceKind: .polled,
                defaultExecutableName: "auth-cli",
            ),
            AgentDescriptor(id: claudeDisconnectedID, displayName: "Claude", sourceKind: .passive),
            AgentDescriptor(id: claudeWaitingID, displayName: "Claude (Pending)", sourceKind: .passive),
            AgentDescriptor(id: claudeExpiredID, displayName: "Claude (Cached)", sourceKind: .passive),
        ]

        let expiredSnapshot = AgentQuotaSnapshot(
            agentID: claudeExpiredID,
            groups: PreviewFixtures.expiredPassiveSnapshot.groups,
            updatedAt: PreviewFixtures.expiredPassiveSnapshot.updatedAt,
        )

        return PreviewFixtures.makePopoverViewModel(
            states: [
                PreviewFixtures.agyID: PreviewFixtures.notInstalledState,
                PreviewFixtures.codexID: PreviewFixtures.configuredExecutableNotFoundState,
                authID: AgentQuotaState(agentID: authID, issue: .notAuthenticated),
                claudeDisconnectedID: AgentQuotaState(agentID: claudeDisconnectedID, issue: .notConnected),
                claudeWaitingID: AgentQuotaState(agentID: claudeWaitingID, issue: .waitingForData),
                claudeExpiredID: AgentQuotaState(agentID: claudeExpiredID, snapshot: expiredSnapshot),
            ],
            descriptors: descriptors,
            lastRefreshedAt: PreviewFixtures.referenceDate.addingTimeInterval(-30),
        )
    }
}
