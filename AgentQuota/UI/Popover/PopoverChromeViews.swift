import SwiftUI

struct PopoverSlimTopBar: View {
    let subtitle: String?
    let isRefreshing: Bool
    let isRefreshDisabled: Bool
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(alignment: .center, spacing: 4) {
                refreshButton
                actionsMenu
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var refreshButton: some View {
        Button(action: onRefresh) {
            Group {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRefreshDisabled)
        .keyboardShortcut("r", modifiers: .command)
        .help("Refresh All (⌘R)")
        .accessibilityLabel("Refresh All")
    }

    private var actionsMenu: some View {
        Menu {
            Button(action: onOpenSettings) {
                Label("Settings…", systemImage: "gearshape")
            }

            Divider()

            Button("Quit AgentQuota", action: onQuit)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More Actions")
        .accessibilityLabel("More Actions")
    }
}

struct PopoverEmptyStateView: View {
    let onOpenSettings: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("No Agents Enabled")
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
            }
        } description: {
            Text("Enable one or more agents in Settings to monitor their quota.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } actions: {
            Button("Open Settings…", action: onOpenSettings)
                .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, minHeight: 200)
    }
}
