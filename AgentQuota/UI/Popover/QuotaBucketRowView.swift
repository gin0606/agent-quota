import Foundation
import SwiftUI

struct QuotaBucketRowView: View {
    let bucket: QuotaBucket
    let now: Date
    let sourceKind: QuotaSourceKind

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            headerRow
            progressBar
            if let subtitle = footerSubtitle {
                Text(subtitle)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bucket.title)
        .accessibilityValue(accessibilitySummary)
    }

    private var isExpired: Bool {
        bucket.isExpired(at: now)
    }

    private var healthLevel: QuotaHealthLevel {
        QuotaHealthLevel(remainingPercent: bucket.remainingPercent)
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(bucket.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if isExpired {
                expiredBadge
            } else {
                remainingPercentLabel
            }
        }
    }

    private var expiredBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text("Reset")
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    private var remainingPercentLabel: some View {
        HStack(spacing: 3) {
            if healthLevel.showsLowIndicator {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(healthLevel.valueColor(for: colorScheme))
                    .accessibilityHidden(true)
            }
            Text("\(bucket.remainingPercent)%")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(healthLevel.valueColor(for: colorScheme))
        }
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            let trackHeight: CGFloat = 6
            let fraction = isExpired ? 0 : bucket.remainingFraction
            let rawFillWidth = geometry.size.width * fraction
            let fillWidth = bucket.remainingPercent > 0 ? max(rawFillWidth, 4) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(isExpired ? 0.06 : 0.11))
                    .frame(height: trackHeight)

                if !isExpired, fillWidth > 0 {
                    Capsule()
                        .fill(healthLevel.barColor)
                        .frame(width: min(fillWidth, geometry.size.width), height: trackHeight)
                }
            }
        }
        .frame(height: 6)
    }

    private var footerSubtitle: String? {
        if isExpired {
            return QuotaFormatting.expiredBucketSubtitle(for: sourceKind)
        }
        guard let resetsAt = bucket.resetsAt else { return nil }
        return QuotaFormatting.resetCountdown(until: resetsAt, from: now)
    }

    private var accessibilitySummary: String {
        if isExpired {
            return "Reset, \(QuotaFormatting.expiredBucketSubtitle(for: sourceKind))"
        }
        var parts = ["\(bucket.remainingPercent) percent remaining"]
        if let qualifier = healthLevel.accessibilityQualifier {
            parts.append(qualifier)
        }
        if let resetsAt = bucket.resetsAt {
            parts.append(QuotaFormatting.resetCountdown(until: resetsAt, from: now))
        }
        return parts.joined(separator: ", ")
    }
}
