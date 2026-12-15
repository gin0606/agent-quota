import SwiftUI

struct AgentIssueStatusView: View {
    let issue: ProviderIssue
    let displayName: String
    let defaultExecutableName: String?
    let onOpenSettings: () -> Void

    var body: some View {
        switch issue {
        case .notInstalled:
            AgentStatusMessageView(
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
            AgentStatusMessageView(
                icon: "person.crop.circle.badge.exclamationmark",
                tint: .orange,
                title: "Sign-In Required",
                message: "Sign in to \(displayName) in your terminal, then refresh.",
            )
        case .notConnected:
            AgentStatusMessageView(
                icon: "link.badge.plus",
                tint: .blue,
                title: "Integration Not Connected",
                message: "Enable integration for \(displayName) in Settings to receive quota updates.",
                actionTitle: "Open Settings…",
                onAction: onOpenSettings,
            )
        case .waitingForData:
            AgentStatusMessageView(
                icon: "hourglass",
                tint: .blue,
                title: "Waiting for Initial Data",
                message: "Connected. Quota will appear here after your next \(displayName) prompt.",
            )
        case .unavailable(let reason):
            AgentStatusMessageView(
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
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.magnifyingglass")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Configured Executable Not Found")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                Text(path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }

            Button("Open Settings…", action: onOpenSettings)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}

struct AgentStatusMessageView: View {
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
        ContentUnavailableView {
            Label {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(tint)
            }
        } description: {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}
