import Foundation
import SwiftUI

struct AgentSidebarView: View {
    let states: [AgentQuotaState]
    let selectedAgentID: AgentID?
    let descriptorForAgent: (AgentID) -> AgentDescriptor?
    let now: Date
    let onSelect: (AgentID) -> Void

    static let sidebarWidth: CGFloat = 188

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(states) { state in
                AgentSidebarRowView(
                    state: state,
                    descriptor: descriptorForAgent(state.agentID),
                    isSelected: state.agentID == selectedAgentID,
                    now: now,
                ) {
                    onSelect(state.agentID)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(width: Self.sidebarWidth, alignment: .topLeading)
    }
}

private struct AgentSidebarRowView: View {
    let state: AgentQuotaState
    let descriptor: AgentDescriptor?
    let isSelected: Bool
    let now: Date
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                titleRow
                summaryRow
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var displayName: String {
        descriptor?.displayName ?? state.agentID.rawValue
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(backgroundColor)
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.09)
        }
        if isHovering {
            return Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045)
        }
        return .clear
    }

    private var titleRow: some View {
        HStack(spacing: 5) {
            Text(displayName)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            trailingAccessory
        }
    }

    @ViewBuilder private var trailingAccessory: some View {
        if state.isRefreshing {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Refreshing")
        } else if case .unavailable = state.issue, state.snapshot != nil {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .accessibilityLabel("Refresh failed")
        }
    }

    @ViewBuilder private var summaryRow: some View {
        if let snapshot = state.snapshot {
            snapshotSummaryRow(snapshot)
        } else if state.isAwaitingFirstResult {
            Text(state.isRefreshing ? "Checking…" : "Not checked")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if let issue = state.issue {
            issueSummaryRow(issue)
        }
    }

    private func snapshotSummaryRow(_ snapshot: AgentQuotaSnapshot) -> some View {
        let allBuckets = snapshot.groups.flatMap(\.buckets)
        let weekly = worstBucket(in: allBuckets, matching: .weekly)
        let fiveHour = worstBucket(in: allBuckets, matching: .fiveHour)

        return HStack(spacing: 8) {
            if let weekly {
                windowStat(icon: "calendar", prefix: "Wk", bucket: weekly)
                    .frame(minWidth: 66, alignment: .leading)
            }
            if let fiveHour {
                windowStat(icon: "clock", prefix: "5h", bucket: fiveHour)
            }
            if weekly == nil, fiveHour == nil, let fallback = worstBucket(in: allBuckets) {
                windowStat(icon: "gauge.medium", prefix: nil, bucket: fallback)
            }
        }
    }

    private func windowStat(icon: String, prefix: String?, bucket: QuotaBucket) -> some View {
        let expired = bucket.isExpired(at: now)
        let level = QuotaHealthLevel(remainingPercent: bucket.remainingPercent)
        let isEmphasized = !expired && level != .healthy
        let foreground: Color = isEmphasized ? level.valueColor(for: colorScheme) : .secondary

        let valueText: String =
            if expired {
                "Reset"
            } else if let prefix {
                "\(prefix) \(bucket.remainingPercent)%"
            } else {
                "\(bucket.remainingPercent)%"
            }

        return HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: isEmphasized ? .semibold : .regular))
                .accessibilityHidden(true)
            Text(valueText)
                .font(.caption2.weight(isEmphasized ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
    }

    private func issueSummaryRow(_ issue: ProviderIssue) -> some View {
        let info = SidebarIssueSummary(issue: issue)
        return HStack(spacing: 4) {
            Image(systemName: info.icon)
                .font(.system(size: 9.5))
                .foregroundStyle(info.tint)
                .accessibilityHidden(true)
            Text(info.label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func worstBucket(in buckets: [QuotaBucket], matching window: QuotaWindow) -> QuotaBucket? {
        let matching = buckets.filter { $0.window == window }
        return worstBucket(in: matching)
    }

    private func worstBucket(in buckets: [QuotaBucket]) -> QuotaBucket? {
        let nonExpired = buckets.filter { !$0.isExpired(at: now) }
        if let lowestActive = nonExpired.min(by: { $0.remainingPercent < $1.remainingPercent }) {
            return lowestActive
        }
        return buckets.first
    }
}

private struct SidebarIssueSummary {
    let icon: String
    let tint: Color
    let label: String

    init(issue: ProviderIssue) {
        switch issue {
        case .notInstalled:
            icon = "terminal"
            tint = .secondary
            label = "CLI Not Found"
        case .configuredExecutableNotFound:
            icon = "exclamationmark.magnifyingglass"
            tint = .orange
            label = "Path Not Found"
        case .notAuthenticated:
            icon = "person.crop.circle.badge.exclamationmark"
            tint = .orange
            label = "Sign-In Required"
        case .notConnected:
            icon = "link.badge.plus"
            tint = .blue
            label = "Not Connected"
        case .waitingForData:
            icon = "hourglass"
            tint = .blue
            label = "Waiting for Data"
        case .unavailable:
            icon = "exclamationmark.triangle.fill"
            tint = .red
            label = "Unavailable"
        }
    }
}
