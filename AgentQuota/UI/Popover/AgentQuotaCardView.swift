import AppKit
import Foundation
import SwiftUI

struct AgentQuotaCardView: View {
    let state: AgentQuotaState
    let descriptor: AgentDescriptor?
    let now: Date
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader
            cardBody
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(displayName)
    }

    private var displayName: String {
        descriptor?.displayName ?? state.agentID.rawValue
    }

    private var sourceKind: QuotaSourceKind {
        descriptor?.sourceKind ?? .polled
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
                Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.75),
                lineWidth: 0.5,
            )
    }

    private var cardHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(displayName)
                .font(.subheadline.weight(.semibold))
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

    @ViewBuilder private var cardBody: some View {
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
        VStack(alignment: .leading, spacing: 10) {
            if case .unavailable(let reason) = state.issue {
                retainedSnapshotWarningBanner(reason: reason)
            }

            ForEach(Array(snapshot.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Divider()
                }
                quotaGroupSection(group)
            }
        }
    }

    private func quotaGroupSection(_ group: QuotaGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = group.title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(group.buckets.enumerated()), id: \.offset) { _, bucket in
                QuotaBucketRowView(
                    bucket: bucket,
                    now: now,
                    sourceKind: sourceKind,
                )
            }
        }
    }

    private func retainedSnapshotWarningBanner(reason: String) -> some View {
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
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var awaitingFirstResultContent: some View {
        if state.isRefreshing {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Fetching quota…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        } else {
            AgentStatusMessageRow(
                icon: "clock.arrow.circlepath",
                tint: .secondary,
                title: "Not Checked Yet",
                message: "Refresh to check current quota.",
            )
        }
    }
}
