import SwiftUI

struct AgentIssueStatusView: View {
    let issue: ProviderIssue
    let displayName: String
    let defaultExecutableName: String?
    let onOpenSettings: () -> Void

    var body: some View {
        switch issue {
        case .notInstalled:
            AgentStatusMessageRow(
                icon: "terminal",
                tint: .secondary,
                title: "CLI Not Found",
                message: notInstalledMessage,
                actionTitle: "Open Settings…",
                onAction: onOpenSettings,
            )
        case .configuredExecutableNotFound(let path):
            configuredPathMissingView(path: path)
        case .notAuthenticated:
            AgentStatusMessageRow(
                icon: "person.crop.circle.badge.exclamationmark",
                tint: .orange,
                title: "Sign-In Required",
                message: "Sign in to \(displayName) in your terminal, then refresh.",
            )
        case .notConnected:
            AgentStatusMessageRow(
                icon: "link.badge.plus",
                tint: .blue,
                title: "Integration Not Connected",
                message: "Enable integration for \(displayName) in Settings to receive quota updates.",
                actionTitle: "Open Settings…",
                onAction: onOpenSettings,
            )
        case .waitingForData:
            AgentStatusMessageRow(
                icon: "hourglass",
                tint: .blue,
                title: "Waiting for Initial Data",
                message: "Connected. Quota will appear here after your next \(displayName) prompt.",
            )
        case .unavailable(let reason):
            AgentStatusMessageRow(
                icon: "exclamationmark.triangle.fill",
                tint: .red,
                title: "Unable to Load Quota",
                message: reason,
            )
        }
    }

    private var notInstalledMessage: String {
        if let defaultExecutableName {
            return "Could not find \"\(defaultExecutableName)\" in PATH or standard directories. "
                + "Configure a custom path in Settings."
        }
        return "Install the CLI or configure its executable path in Settings."
    }

    private func configuredPathMissingView(path: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            configuredPathHeader(path: path)

            HStack {
                Spacer()
                Button("Open Settings…", action: onOpenSettings)
                    .controlSize(.small)
            }
        }
    }

    private func configuredPathHeader(path: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .frame(width: 16, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Configured Executable Not Found")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }
        }
    }
}

struct AgentStatusMessageRow: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    let actionTitle: String?
    let onAction: (() -> Void)?

    init(
        icon: String,
        tint: Color,
        title: String,
        message: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
    ) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(tint)
                    .frame(width: 16, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let actionTitle, let onAction {
                HStack {
                    Spacer()
                    Button(actionTitle, action: onAction)
                        .controlSize(.small)
                }
            }
        }
    }
}
