import Foundation
import SwiftUI

struct QuotaBucketCellView: View {
    let bucket: QuotaBucket
    let now: Date
    let sourceKind: QuotaSourceKind
    let horizontalPadding: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            valueHeader
            progressIndicator
            if let subtitle = footerSubtitle {
                Text(subtitle)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cellBackground)
        .overlay(cellBorder)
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

    private var isCriticalActive: Bool {
        !isExpired && healthLevel == .critical
    }

    private var usesSegmentedBar: Bool {
        bucket.window == .weekly
    }

    @ViewBuilder private var cellBackground: some View {
        if isCriticalActive {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.08))
        }
    }

    @ViewBuilder private var cellBorder: some View {
        if isCriticalActive {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.red.opacity(colorScheme == .dark ? 0.34 : 0.24), lineWidth: 0.5)
        }
    }

    private var valueHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isExpired {
                QuotaExpiredBadge()
            } else {
                Text("\(bucket.remainingPercent)%")
                    .font(.headline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(healthLevel.valueColor(for: colorScheme))
            }

            Spacer(minLength: 4)

            if isCriticalActive {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(healthLevel.valueColor(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var progressIndicator: some View {
        if usesSegmentedBar {
            QuotaSegmentedBar(
                fraction: isExpired ? 0 : bucket.remainingFraction,
                remainingPercent: bucket.remainingPercent,
                isExpired: isExpired,
                fillColor: healthLevel.barColor(for: colorScheme),
                segmentCount: 7,
            )
        } else {
            QuotaContinuousBar(
                fraction: isExpired ? 0 : bucket.remainingFraction,
                remainingPercent: bucket.remainingPercent,
                isExpired: isExpired,
                fillColor: healthLevel.barColor(for: colorScheme),
            )
        }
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

struct QuotaBucketRowView: View {
    let bucket: QuotaBucket
    let now: Date
    let sourceKind: QuotaSourceKind

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            rowHeader

            QuotaContinuousBar(
                fraction: isExpired ? 0 : bucket.remainingFraction,
                remainingPercent: bucket.remainingPercent,
                isExpired: isExpired,
                fillColor: healthLevel.barColor(for: colorScheme),
            )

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

    private var rowHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(bucket.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if isExpired {
                QuotaExpiredBadge()
            } else {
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
        }
    }

    private var isExpired: Bool {
        bucket.isExpired(at: now)
    }

    private var healthLevel: QuotaHealthLevel {
        QuotaHealthLevel(remainingPercent: bucket.remainingPercent)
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

struct QuotaExpiredBadge: View {
    var body: some View {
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
}

private struct QuotaContinuousBar: View {
    let fraction: Double
    let remainingPercent: Int
    let isExpired: Bool
    let fillColor: Color

    var body: some View {
        GeometryReader { geometry in
            let trackHeight: CGFloat = 6
            let rawFillWidth = geometry.size.width * fraction
            let fillWidth = remainingPercent > 0 ? max(rawFillWidth, 4) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(isExpired ? 0.06 : 0.12))
                    .frame(height: trackHeight)

                if !isExpired, fillWidth > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: min(fillWidth, geometry.size.width), height: trackHeight)
                }
            }
        }
        .frame(height: 6)
    }
}

private struct QuotaSegmentedBar: View {
    let fraction: Double
    let remainingPercent: Int
    let isExpired: Bool
    let fillColor: Color
    let segmentCount: Int

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<segmentCount, id: \.self) { index in
                segmentView(at: index)
            }
        }
        .frame(height: 6)
    }

    private func segmentView(at index: Int) -> some View {
        let segmentFill = fillFraction(forSegmentAt: index)
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)

        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                shape
                    .fill(Color.primary.opacity(isExpired ? 0.06 : 0.12))

                if !isExpired, segmentFill > 0 {
                    shape
                        .fill(fillColor)
                        .frame(width: max(geometry.size.width * segmentFill, 3))
                }
            }
            .clipShape(shape)
        }
    }

    private func fillFraction(forSegmentAt index: Int) -> Double {
        guard !isExpired, remainingPercent > 0 else { return 0 }
        let scaled = fraction * Double(segmentCount)
        let local = scaled - Double(index)
        if index == 0, local > 0, local < 0.35 {
            return 0.35
        }
        return min(max(local, 0), 1)
    }
}
