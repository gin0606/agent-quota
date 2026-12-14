import AppKit
import Foundation
import SwiftUI

struct SettingsView: View {
    let viewModel: SettingsViewModel
    let autoReloadExternalState: Bool

    init(
        viewModel: SettingsViewModel,
        autoReloadExternalState: Bool = true,
    ) {
        self.viewModel = viewModel
        self.autoReloadExternalState = autoReloadExternalState
    }

    var body: some View {
        Form {
            GeneralSettingsSection(viewModel: viewModel)
            AgentOrderSettingsSection(viewModel: viewModel)
            CLIExecutableSettingsSection(viewModel: viewModel)
            ClaudeIntegrationSettingsSection(viewModel: viewModel)
        }
        .formStyle(.grouped)
        .frame(width: Self.windowWidth)
        .task {
            guard autoReloadExternalState else { return }
            await viewModel.reloadExternalState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard autoReloadExternalState else { return }
            Task {
                await viewModel.reloadExternalState()
            }
        }
    }

    static let windowWidth: CGFloat = 540
    static let minWindowHeight: CGFloat = 480
    static let idealWindowHeight: CGFloat = 680
    static let maxWindowHeight: CGFloat = 820
}

#Preview("Default") {
    SettingsView(
        viewModel: PreviewFixtures.defaultSettingsViewModel(),
        autoReloadExternalState: false,
    )
}

#Preview("Configured") {
    SettingsView(
        viewModel: PreviewFixtures.configuredSettingsViewModel(),
        autoReloadExternalState: false,
    )
}

#Preview("Requires Approval") {
    SettingsView(
        viewModel: PreviewFixtures.loginItemRequiresApprovalSettingsViewModel(),
        autoReloadExternalState: false,
    )
}

#Preview("Externally Modified") {
    SettingsView(
        viewModel: PreviewFixtures.claudeExternallyModifiedSettingsViewModel(),
        autoReloadExternalState: false,
    )
}

#Preview("Claude Error") {
    SettingsView(
        viewModel: PreviewFixtures.claudeErrorSettingsViewModel(),
        autoReloadExternalState: false,
    )
}
