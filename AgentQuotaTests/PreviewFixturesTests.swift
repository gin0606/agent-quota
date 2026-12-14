import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct PreviewFixturesTests {
    @Test func coversAllRequiredAgentQuotaStatesDeterministically() {
        #expect(PreviewFixtures.loadingState.isAwaitingFirstResult)
        #expect(PreviewFixtures.loadingState.isRefreshing)

        #expect(PreviewFixtures.normalMultiGroupState.snapshot?.groups.count == 2)
        #expect(PreviewFixtures.normalMultiGroupState.snapshot?.groups.allSatisfy { $0.title != nil } == true)

        #expect(PreviewFixtures.normalSingleGroupState.snapshot?.groups.count == 1)
        #expect(PreviewFixtures.normalSingleGroupState.snapshot?.groups[0].title == nil)

        let expiredBuckets = PreviewFixtures.expiredPassiveCacheState.snapshot?.groups.first?.buckets ?? []
        #expect(expiredBuckets.count == 2)
        #expect(expiredBuckets[0].isExpired(at: PreviewFixtures.referenceDate))
        #expect(!expiredBuckets[1].isExpired(at: PreviewFixtures.referenceDate))

        #expect(PreviewFixtures.transientFailureWithPreviousState.snapshot != nil)
        if case .unavailable = PreviewFixtures.transientFailureWithPreviousState.issue {
            // Expected transient failure alongside retained snapshot.
        } else {
            Issue.record("Expected transient .unavailable issue alongside retained snapshot")
        }

        #expect(PreviewFixtures.notInstalledState.issue == .notInstalled)
        #expect(PreviewFixtures.notInstalledState.snapshot == nil)

        if case .configuredExecutableNotFound(let path) = PreviewFixtures.configuredExecutableNotFoundState.issue {
            #expect(!path.isEmpty)
        } else {
            Issue.record("Expected .configuredExecutableNotFound issue")
        }

        #expect(PreviewFixtures.notAuthenticatedState.issue == .notAuthenticated)
        #expect(PreviewFixtures.notConnectedState.issue == .notConnected)
        #expect(PreviewFixtures.waitingForDataState.issue == .waitingForData)
    }

    @Test func coversAllRequiredPopoverAndSettingsViewModelScenarios() {
        let populated = PreviewFixtures.populatedPopoverViewModel()
        #expect(populated.agentStates.count == 3)
        #expect(populated.now == PreviewFixtures.referenceDate)
        #expect(populated.lastRefreshedAt != nil)

        let loading = PreviewFixtures.loadingPopoverViewModel()
        #expect(loading.isRefreshing)
        #expect(loading.lastRefreshedAt == nil)

        let mixed = PreviewFixtures.mixedIssuesPopoverViewModel()
        #expect(mixed.agentStates.count == 3)

        let setupIssues = PreviewFixtures.setupIssuesPopoverViewModel()
        #expect(setupIssues.agentStates.count == 3)

        let allDisabled = PreviewFixtures.allDisabledPopoverViewModel()
        #expect(allDisabled.agentStates.isEmpty)

        let partiallyDisabled = PreviewFixtures.partiallyDisabledPopoverViewModel()
        #expect(partiallyDisabled.agentStates.map(\.agentID) == [PreviewFixtures.codexID, PreviewFixtures.claudeID])
        #expect(partiallyDisabled.isRefreshing)
        #expect(partiallyDisabled.agentStates.first?.snapshot != nil)

        let defaultSettings = PreviewFixtures.defaultSettingsViewModel()
        #expect(defaultSettings.refreshInterval == .fiveMinutes)
        #expect(defaultSettings.loginItemStatus == .notRegistered)
        #expect(defaultSettings.claudeIntegrationStatus == .notInstalled)
        #expect(defaultSettings.cliAgents.allSatisfy { $0.executablePath == nil })

        let configuredSettings = PreviewFixtures.configuredSettingsViewModel()
        #expect(configuredSettings.refreshInterval == .tenMinutes)
        #expect(configuredSettings.loginItemStatus == .enabled)
        #expect(configuredSettings.claudeIntegrationStatus == .installed(wrapsExistingCommand: true))
        #expect(configuredSettings.executablePath(for: PreviewFixtures.codexID) != nil)
        #expect(configuredSettings.executablePath(for: PreviewFixtures.agyID) == nil)

        let approvalSettings = PreviewFixtures.loginItemRequiresApprovalSettingsViewModel()
        #expect(approvalSettings.loginItemStatus == .requiresApproval)
        #expect(approvalSettings.refreshInterval == .fifteenMinutes)
        #expect(approvalSettings.claudeIntegrationStatus == .installed(wrapsExistingCommand: false))

        let externallyModified = PreviewFixtures.claudeExternallyModifiedSettingsViewModel()
        #expect(externallyModified.refreshInterval == .manual)
        #expect(externallyModified.loginItemStatus == .notFound)
        #expect(externallyModified.loginItemErrorMessage != nil)
        #expect(
            externallyModified.claudeIntegrationStatus == .externallyModified(currentCommand: "npx custom-statusline")
        )

        let claudeError = PreviewFixtures.claudeErrorSettingsViewModel()
        #expect(claudeError.isClaudeIntegrationError)
        #expect(claudeError.claudeIntegrationMessage != nil)
        #expect(claudeError.claudeIntegrationStatus == .externallyModified(currentCommand: nil))
    }
}
