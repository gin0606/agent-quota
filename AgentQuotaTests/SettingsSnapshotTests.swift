import Foundation
import SnapshotTesting
import SwiftUI
import Testing

@testable import AgentQuota

@Suite(.snapshots)
@MainActor
struct SettingsSnapshotTests {
    @Test func normalWithCustomCLIPathLight() {
        let view = makeSnapshotHostView(
            SettingsView(viewModel: Self.normalWithCustomCLIPathViewModel(), autoReloadExternalState: false)
                .fixedSize(horizontal: false, vertical: true),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func normalWithCustomCLIPathDark() {
        let view = makeSnapshotHostView(
            SettingsView(viewModel: Self.normalWithCustomCLIPathViewModel(), autoReloadExternalState: false)
                .fixedSize(horizontal: false, vertical: true),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func claudeInstalledWrappingAndLoginApprovalLight() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: Self.claudeInstalledWrappingAndLoginApprovalViewModel(),
                autoReloadExternalState: false,
            )
            .fixedSize(horizontal: false, vertical: true),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func claudeInstalledWrappingAndLoginApprovalDark() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: Self.claudeInstalledWrappingAndLoginApprovalViewModel(),
                autoReloadExternalState: false,
            )
            .fixedSize(horizontal: false, vertical: true),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func claudeExternallyModifiedLight() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: PreviewFixtures.claudeExternallyModifiedSettingsViewModel(),
                autoReloadExternalState: false,
            )
            .fixedSize(horizontal: false, vertical: true),
            colorScheme: .light,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func claudeExternallyModifiedDark() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: PreviewFixtures.claudeExternallyModifiedSettingsViewModel(),
                autoReloadExternalState: false,
            )
            .fixedSize(horizontal: false, vertical: true),
            colorScheme: .dark,
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func scrollableWindowLight() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: PreviewFixtures.claudeExternallyModifiedSettingsViewModel(),
                autoReloadExternalState: false,
            ),
            colorScheme: .light,
            size: CGSize(width: SettingsView.windowWidth, height: SettingsView.idealWindowHeight),
        )
        assertSnapshot(of: view, as: .image)
    }

    @Test func scrollableWindowDark() {
        let view = makeSnapshotHostView(
            SettingsView(
                viewModel: PreviewFixtures.claudeExternallyModifiedSettingsViewModel(),
                autoReloadExternalState: false,
            ),
            colorScheme: .dark,
            size: CGSize(width: SettingsView.windowWidth, height: SettingsView.idealWindowHeight),
        )
        assertSnapshot(of: view, as: .image)
    }

    private static func normalWithCustomCLIPathViewModel() -> SettingsViewModel {
        PreviewFixtures.makeSettingsViewModel(
            settings: AppSettings(
                agentOrder: PreviewFixtures.sampleDescriptors.map(\.id),
                disabledAgentIDs: [],
                refreshInterval: .fiveMinutes,
                executablePaths: [PreviewFixtures.codexID: "/opt/homebrew/bin/codex"],
            ),
            loginItemStatus: .notRegistered,
            claudeIntegrationStatus: .notInstalled,
        )
    }

    private static func claudeInstalledWrappingAndLoginApprovalViewModel() -> SettingsViewModel {
        PreviewFixtures.makeSettingsViewModel(
            settings: AppSettings(
                agentOrder: [PreviewFixtures.codexID, PreviewFixtures.agyID, PreviewFixtures.claudeID],
                disabledAgentIDs: [PreviewFixtures.agyID],
                refreshInterval: .tenMinutes,
                executablePaths: [PreviewFixtures.agyID: "/Users/example/.local/bin/agy"],
            ),
            loginItemStatus: .requiresApproval,
            claudeIntegrationStatus: .installed(wrapsExistingCommand: true),
        )
    }
}
