import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct QuotaFormattingTests {
    private let referenceDate = PreviewFixtures.referenceDate

    @Test func healthLevelClassifiesRemainingPercentBoundaries() {
        #expect(QuotaHealthLevel(remainingPercent: 100) == .healthy)
        #expect(QuotaHealthLevel(remainingPercent: 50) == .healthy)
        #expect(QuotaHealthLevel(remainingPercent: 49) == .caution)
        #expect(QuotaHealthLevel(remainingPercent: 20) == .caution)
        #expect(QuotaHealthLevel(remainingPercent: 19) == .critical)
        #expect(QuotaHealthLevel(remainingPercent: 0) == .critical)

        #expect(!QuotaHealthLevel.healthy.showsLowIndicator)
        #expect(!QuotaHealthLevel.caution.showsLowIndicator)
        #expect(QuotaHealthLevel.critical.showsLowIndicator)

        #expect(QuotaHealthLevel.healthy.accessibilityQualifier == nil)
        #expect(QuotaHealthLevel.caution.accessibilityQualifier == "moderate")
        #expect(QuotaHealthLevel.critical.accessibilityQualifier == "low")
    }

    @Test func resetCountdownFormatsSubMinuteAndMinuteBoundaries() {
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(-30), from: referenceDate)
                == "Resets in <1m"
        )
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(59), from: referenceDate)
                == "Resets in <1m"
        )
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(60), from: referenceDate)
                == "Resets in 1m"
        )
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(45 * 60), from: referenceDate)
                == "Resets in 45m"
        )
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(59 * 60), from: referenceDate)
                == "Resets in 59m"
        )
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(60 * 60), from: referenceDate)
                == "Resets in 1h"
        )
    }

    @Test func resetCountdownFormatsHourAndDayBoundaries() {
        #expect(
            QuotaFormatting.resetCountdown(until: referenceDate.addingTimeInterval(2 * 3_600), from: referenceDate)
                == "Resets in 2h"
        )
        #expect(
            QuotaFormatting.resetCountdown(
                until: referenceDate.addingTimeInterval(2 * 3_600 + 15 * 60),
                from: referenceDate,
            ) == "Resets in 2h 15m"
        )
        #expect(
            QuotaFormatting.resetCountdown(
                until: referenceDate.addingTimeInterval(23 * 3_600 + 59 * 60),
                from: referenceDate,
            ) == "Resets in 23h 59m"
        )
        #expect(
            QuotaFormatting.resetCountdown(
                until: referenceDate.addingTimeInterval(24 * 3_600),
                from: referenceDate,
            ) == "Resets in 1d"
        )
        #expect(
            QuotaFormatting.resetCountdown(
                until: referenceDate.addingTimeInterval(3 * 24 * 3_600),
                from: referenceDate,
            ) == "Resets in 3d"
        )
        #expect(
            QuotaFormatting.resetCountdown(
                until: referenceDate.addingTimeInterval(36 * 3_600),
                from: referenceDate,
            ) == "Resets in 1d 12h"
        )
    }

    @Test func formattingDoesNotTrapOnExtremeDateIntervals() {
        let extremeFuture = Date(timeIntervalSince1970: 1e19)
        let extremePast = Date(timeIntervalSince1970: -1e19)

        let extremeFutureCountdown = QuotaFormatting.resetCountdown(until: extremeFuture, from: referenceDate)
        let distantFutureCountdown = QuotaFormatting.resetCountdown(until: .distantFuture, from: referenceDate)
        #expect(extremeFutureCountdown.hasPrefix("Resets in ") && extremeFutureCountdown.contains("d"))
        #expect(distantFutureCountdown.hasPrefix("Resets in ") && distantFutureCountdown.contains("d"))
        #expect(QuotaFormatting.resetCountdown(until: extremePast, from: referenceDate) == "Resets in <1m")

        let extremePastTimestamp = QuotaFormatting.timestampDescription(
            for: extremePast,
            relativeTo: referenceDate,
            sourceKind: .polled,
        )
        #expect(extremePastTimestamp.hasPrefix("Updated ") && extremePastTimestamp.hasSuffix("d ago"))
        #expect(
            QuotaFormatting.timestampDescription(for: extremeFuture, relativeTo: referenceDate, sourceKind: .passive)
                == "Received just now"
        )
    }

    @Test func timestampDescriptionDistinguishesPolledAndPassiveSources() {
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(10),
                relativeTo: referenceDate,
                sourceKind: .polled,
            ) == "Updated just now"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-59),
                relativeTo: referenceDate,
                sourceKind: .polled,
            ) == "Updated just now"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-60),
                relativeTo: referenceDate,
                sourceKind: .polled,
            ) == "Updated 1m ago"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-59 * 60),
                relativeTo: referenceDate,
                sourceKind: .passive,
            ) == "Received 59m ago"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-60 * 60),
                relativeTo: referenceDate,
                sourceKind: .passive,
            ) == "Received 1h ago"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-23 * 3_600),
                relativeTo: referenceDate,
                sourceKind: .passive,
            ) == "Received 23h ago"
        )
        #expect(
            QuotaFormatting.timestampDescription(
                for: referenceDate.addingTimeInterval(-24 * 3_600),
                relativeTo: referenceDate,
                sourceKind: .polled,
            ) == "Updated 1d ago"
        )
    }

    @Test func expiredBucketSubtitleDistinguishesPassiveAndPolledSources() {
        #expect(QuotaFormatting.expiredBucketSubtitle(for: .passive) == "Updates on next use")
        #expect(QuotaFormatting.expiredBucketSubtitle(for: .polled) == "Refresh to update")
    }
}
