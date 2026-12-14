import SwiftUI

struct GeneralSettingsSection: View {
    let viewModel: SettingsViewModel

    var body: some View {
        Section("General") {
            launchAtLoginRow
            refreshIntervalRow
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isLaunchAtLoginEnabled },
            set: { viewModel.setLaunchAtLogin($0) },
        )
    }

    private var refreshIntervalBinding: Binding<RefreshInterval> {
        Binding(
            get: { viewModel.refreshInterval },
            set: { viewModel.setRefreshInterval($0) },
        )
    }

    private var launchAtLoginRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: launchAtLoginBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch at login")
                    if let statusCaption = loginItemStatusCaption {
                        Text(statusCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)

            if viewModel.loginItemStatus == .requiresApproval {
                requiresApprovalCallout
            }

            if let errorMessage = viewModel.loginItemErrorMessage {
                SettingsCalloutView(
                    tone: .error,
                    message: errorMessage,
                )
            }
        }
    }

    private var requiresApprovalCallout: some View {
        SettingsCalloutView(
            tone: .warning,
            message: "Allow AgentQuota under System Settings → General → Login Items to start automatically.",
            title: "Approval Required in System Settings",
        ) {
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel Request") {
                    viewModel.setLaunchAtLogin(false)
                }
                .controlSize(.small)

                Button("Open Login Items…") {
                    viewModel.openLoginItemsSettings()
                }
                .controlSize(.small)
            }
        }
    }

    private var loginItemStatusCaption: String? {
        switch viewModel.loginItemStatus {
        case .enabled:
            "AgentQuota opens in the menu bar automatically when you log in."
        case .notRegistered:
            nil
        case .requiresApproval:
            "Waiting for approval in System Settings."
        case .notFound:
            "Launch at login status could not be found. Try enabling it or check System Settings."
        }
    }

    private var refreshIntervalRow: some View {
        Picker("Refresh interval", selection: refreshIntervalBinding) {
            ForEach(RefreshInterval.allCases, id: \.self) { interval in
                Text(interval.displayLabel)
                    .tag(interval)
            }
        }
        .pickerStyle(.menu)
    }
}

extension RefreshInterval {
    fileprivate var displayLabel: String {
        switch self {
        case .fiveMinutes:
            "Every 5 minutes"
        case .tenMinutes:
            "Every 10 minutes"
        case .fifteenMinutes:
            "Every 15 minutes"
        case .manual:
            "Manual only"
        }
    }
}
