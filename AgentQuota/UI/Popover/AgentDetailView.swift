import Foundation
import SwiftUI

struct AgentDetailView: View {
    let state: AgentQuotaState
    let descriptor: AgentDescriptor?
    let now: Date
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private static let cardHorizontalPadding: CGFloat = 10
    private static let cellHorizontalPadding: CGFloat = 6
    private static let columnSpacing: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            detailHeader
            detailBody
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(displayName)
    }

    private var displayName: String {
        descriptor?.displayName ?? state.agentID.rawValue
    }

    private var sourceKind: QuotaSourceKind {
        descriptor?.sourceKind ?? .polled
    }

    private var detailHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(displayName)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            headerMetadata
        }
    }

    @ViewBuilder private var headerMetadata: some View {
        if state.isRefreshing, state.snapshot != nil {
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                Text("Updating…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Updating quota")
        } else if let snapshot = state.snapshot {
            Text(
                QuotaFormatting.timestampDescription(
                    for: snapshot.updatedAt,
                    relativeTo: now,
                    sourceKind: sourceKind,
                )
            )
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if state.isRefreshing {
            Text("Checking…")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var detailBody: some View {
        if let snapshot = state.snapshot {
            snapshotContent(snapshot)
        } else if state.isAwaitingFirstResult {
            awaitingFirstResultContent
        } else if let issue = state.issue {
            AgentIssueStatusView(
                issue: issue,
                displayName: displayName,
                defaultExecutableName: descriptor?.defaultExecutableName,
                onOpenSettings: onOpenSettings,
            )
        }
    }

    private func snapshotContent(_ snapshot: AgentQuotaSnapshot) -> some View {
        let hasWeekly = snapshotHasWindow(.weekly, in: snapshot)
        let hasFiveHour = snapshotHasWindow(.fiveHour, in: snapshot)

        return VStack(alignment: .leading, spacing: 8) {
            if case .unavailable(let reason) = state.issue {
                RetainedSnapshotWarningBanner(reason: reason)
            }

            if hasWeekly || hasFiveHour {
                windowColumnHeader(hasWeekly: hasWeekly, hasFiveHour: hasFiveHour)
            }

            ForEach(Array(snapshot.groups.enumerated()), id: \.offset) { _, group in
                quotaGroupCard(group, hasWeekly: hasWeekly, hasFiveHour: hasFiveHour)
            }
        }
    }

    private func snapshotHasWindow(_ window: QuotaWindow, in snapshot: AgentQuotaSnapshot) -> Bool {
        snapshot.groups.contains { group in
            group.buckets.contains { $0.window == window }
        }
    }

    private func windowColumnHeader(hasWeekly: Bool, hasFiveHour: Bool) -> some View {
        HStack(spacing: Self.columnSpacing) {
            if hasWeekly {
                columnHeaderLabel(icon: "calendar", title: "Weekly Limit")
                if hasFiveHour {
                    columnHeaderLabel(icon: "clock", title: "5-Hour Limit")
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: 0)
                }
            } else if hasFiveHour {
                columnHeaderLabel(icon: "clock", title: "5-Hour Limit")
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: 0)
            }
        }
        .padding(.horizontal, Self.cardHorizontalPadding)
    }

    private func columnHeaderLabel(icon: String, title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .accessibilityHidden(true)
            Text(title)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, Self.cellHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quotaGroupCard(_ group: QuotaGroup, hasWeekly: Bool, hasFiveHour: Bool) -> some View {
        let partitioned = PartitionedGroupBuckets(buckets: group.buckets)

        return VStack(alignment: .leading, spacing: 4) {
            if let title = group.title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Self.cellHorizontalPadding)
                    .padding(.top, 2)
            }

            if hasWeekly || hasFiveHour {
                standardWindowColumns(partitioned, hasWeekly: hasWeekly, hasFiveHour: hasFiveHour)
            }

            ForEach(Array(partitioned.others.enumerated()), id: \.offset) { _, bucket in
                QuotaBucketRowView(
                    bucket: bucket,
                    now: now,
                    sourceKind: sourceKind,
                )
                .padding(.horizontal, Self.cellHorizontalPadding)
            }
        }
        .padding(.horizontal, Self.cardHorizontalPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func standardWindowColumns(
        _ partitioned: PartitionedGroupBuckets,
        hasWeekly: Bool,
        hasFiveHour: Bool,
    ) -> some View {
        HStack(alignment: .top, spacing: Self.columnSpacing) {
            if hasWeekly {
                bucketColumnSlot(partitioned.weekly)
                if hasFiveHour {
                    bucketColumnSlot(partitioned.fiveHour)
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: 0)
                }
            } else if hasFiveHour {
                bucketColumnSlot(partitioned.fiveHour)
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: 0)
            }
        }
    }

    @ViewBuilder
    private func bucketColumnSlot(_ bucket: QuotaBucket?) -> some View {
        if let bucket {
            QuotaBucketCellView(
                bucket: bucket,
                now: now,
                sourceKind: sourceKind,
                horizontalPadding: Self.cellHorizontalPadding,
            )
        } else {
            Text("—")
                .font(.headline)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.cellHorizontalPadding)
                .padding(.vertical, 6)
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                lineWidth: 0.5,
            )
    }

    @ViewBuilder private var awaitingFirstResultContent: some View {
        if state.isRefreshing {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Fetching quota…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
            .accessibilityElement(children: .combine)
        } else {
            AgentStatusMessageView(
                icon: "clock.arrow.circlepath",
                tint: .secondary,
                title: "Not Checked Yet",
                message: "Refresh to check current quota.",
            )
        }
    }
}

private struct RetainedSnapshotWarningBanner: View {
    let reason: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Refresh failed — showing last known quota")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.30), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct PartitionedGroupBuckets {
    let fiveHour: QuotaBucket?
    let weekly: QuotaBucket?
    let others: [QuotaBucket]

    init(buckets: [QuotaBucket]) {
        var foundFiveHour: QuotaBucket?
        var foundWeekly: QuotaBucket?
        var remaining: [QuotaBucket] = []

        for bucket in buckets {
            switch bucket.window {
            case .fiveHour where foundFiveHour == nil:
                foundFiveHour = bucket
            case .weekly where foundWeekly == nil:
                foundWeekly = bucket
            case .fiveHour, .weekly, .other:
                remaining.append(bucket)
            }
        }

        fiveHour = foundFiveHour
        weekly = foundWeekly
        others = remaining
    }
}
