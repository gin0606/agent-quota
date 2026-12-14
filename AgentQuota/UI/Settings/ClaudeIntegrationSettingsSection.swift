import SwiftUI

struct ClaudeIntegrationSettingsSection: View {
    let viewModel: SettingsViewModel

    var body: some View {
        Section("Claude Code Integration") {
            VStack(alignment: .leading, spacing: 10) {
                statusHeaderRow
                statusBody
                feedbackBanner
            }
        }
    }

    private var statusHeaderRow: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIconName)
                .font(.subheadline)
                .foregroundStyle(statusTintColor)
                .accessibilityHidden(true)

            Text(statusTitle)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)

            Spacer()

            if viewModel.isUpdatingClaudeIntegration {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Updating…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var statusBody: some View {
        switch viewModel.claudeIntegrationStatus {
        case .notInstalled:
            notInstalledContent
        case .installed(let wrapsExistingCommand):
            installedContent(wrapsExistingCommand: wrapsExistingCommand)
        case .externallyModified(let currentCommand):
            externallyModifiedContent(currentCommand: currentCommand)
        }
    }

    private var notInstalledContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                "Optionally connects to Claude Code's statusLine setting to capture quota passively. "
                    + "Any existing statusLine command is wrapped and preserved, and disabling restores settings.json."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Enable Integration") {
                    Task {
                        await viewModel.enableClaudeIntegration()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isUpdatingClaudeIntegration)
            }
        }
    }

    private func installedContent(wrapsExistingCommand: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(installedDescription(wrapsExistingCommand: wrapsExistingCommand))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Disable Integration") {
                    Task {
                        await viewModel.disableClaudeIntegration()
                    }
                }
                .disabled(viewModel.isUpdatingClaudeIntegration)
            }
        }
    }

    private func externallyModifiedContent(currentCommand: String?) -> some View {
        let displayCommand = normalizedCommand(currentCommand)
        return VStack(alignment: .leading, spacing: 10) {
            SettingsCalloutView(
                tone: .warning,
                message: externallyModifiedDescription(hasCurrentCommand: displayCommand != nil),
                codeSnippet: displayCommand,
            )

            HStack(spacing: 8) {
                Spacer()
                Button("Clean Up") {
                    Task {
                        await viewModel.disableClaudeIntegration()
                    }
                }
                .disabled(viewModel.isUpdatingClaudeIntegration)

                Button("Re-enable Integration") {
                    Task {
                        await viewModel.enableClaudeIntegration()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isUpdatingClaudeIntegration)
            }
        }
    }

    @ViewBuilder private var feedbackBanner: some View {
        if let message = viewModel.claudeIntegrationMessage {
            SettingsCalloutView(
                tone: viewModel.isClaudeIntegrationError ? .error : .info,
                message: message,
            )
        }
    }

    private var statusIconName: String {
        switch viewModel.claudeIntegrationStatus {
        case .notInstalled:
            "link.badge.plus"
        case .installed:
            "checkmark.circle.fill"
        case .externallyModified:
            "exclamationmark.triangle.fill"
        }
    }

    private var statusTintColor: Color {
        switch viewModel.claudeIntegrationStatus {
        case .notInstalled:
            .secondary
        case .installed:
            .green
        case .externallyModified:
            .orange
        }
    }

    private var statusTitle: String {
        switch viewModel.claudeIntegrationStatus {
        case .notInstalled:
            "Not Connected"
        case .installed(let wrapsExistingCommand):
            wrapsExistingCommand ? "Connected (Wrapping Existing Command)" : "Connected"
        case .externallyModified:
            "Modified Externally"
        }
    }

    private func installedDescription(wrapsExistingCommand: Bool) -> String {
        if wrapsExistingCommand {
            return "Wrapping your existing Claude Code statusLine command and forwarding its output. "
                + "Disabling restores your previous settings.json configuration."
        }
        return "Receiving passive quota updates from Claude Code's statusLine. "
            + "Disabling removes the managed integration and restores settings.json."
    }

    private func normalizedCommand(_ command: String?) -> String? {
        guard let trimmed = command?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func externallyModifiedDescription(hasCurrentCommand: Bool) -> String {
        if hasCurrentCommand {
            return "Claude Code's statusLine setting and AgentQuota's managed files are out of sync. "
                + "Clean Up removes managed files (restoring or clearing statusLine if settings.json still points "
                + "to AgentQuota's wrapper, or leaving settings.json untouched otherwise), or Re-enable Integration "
                + "repairs the integration (wrapping any external command)."
        }
        return "Claude Code's statusLine setting or managed integration files were modified or removed outside "
            + "AgentQuota. Clean Up removes managed files, or Re-enable Integration resyncs the integration."
    }
}
