import Foundation
import SwiftUI

enum QuotaHealthLevel: Equatable {
    case healthy
    case caution
    case critical

    init(remainingPercent: Int) {
        switch remainingPercent {
        case 50...:
            self = .healthy
        case 20..<50:
            self = .caution
        default:
            self = .critical
        }
    }

    var barColor: Color {
        switch self {
        case .healthy:
            Color(red: 0.44, green: 0.56, blue: 0.70)
        case .caution:
            .orange
        case .critical:
            .red
        }
    }

    func barColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .healthy:
            if colorScheme == .dark {
                Color(red: 0.63, green: 0.72, blue: 0.82)
            } else {
                Color(red: 0.29, green: 0.42, blue: 0.58)
            }
        case .caution:
            .orange
        case .critical:
            if colorScheme == .dark {
                Color(red: 1.0, green: 0.36, blue: 0.36)
            } else {
                Color(red: 0.84, green: 0.16, blue: 0.16)
            }
        }
    }

    /// Adaptive high-contrast foreground color for numeric percentages across Light and Dark modes.
    func valueColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .healthy:
            return .primary
        case .caution:
            if colorScheme == .dark {
                return .orange
            }
            return Color(red: 0.72, green: 0.36, blue: 0.0)
        case .critical:
            if colorScheme == .dark {
                return Color(red: 1.0, green: 0.42, blue: 0.38)
            }
            return Color(red: 0.78, green: 0.12, blue: 0.12)
        }
    }

    var showsLowIndicator: Bool {
        self == .critical
    }

    var accessibilityQualifier: String? {
        switch self {
        case .healthy:
            nil
        case .caution:
            "moderate"
        case .critical:
            "low"
        }
    }
}

/// Deterministic, timezone-independent relative time formatting for popover timestamps and resets.
enum QuotaFormatting {
    static func resetCountdown(until resetsAt: Date, from now: Date) -> String {
        let totalSeconds = clampedNonNegativeSeconds(resetsAt.timeIntervalSince(now))
        if totalSeconds < 60 {
            return "Resets in <1m"
        }

        let totalMinutes = totalSeconds / 60
        if totalMinutes < 60 {
            return "Resets in \(totalMinutes)m"
        }

        let totalHours = totalMinutes / 60
        let remainingMinutes = totalMinutes % 60
        if totalHours < 24 {
            if remainingMinutes == 0 {
                return "Resets in \(totalHours)h"
            }
            return "Resets in \(totalHours)h \(remainingMinutes)m"
        }

        let days = totalHours / 24
        let remainingHours = totalHours % 24
        if remainingHours == 0 {
            return "Resets in \(days)d"
        }
        return "Resets in \(days)d \(remainingHours)h"
    }

    static func timestampDescription(for date: Date, relativeTo now: Date, sourceKind: QuotaSourceKind) -> String {
        let prefix = sourceKind == .passive ? "Received" : "Updated"
        let elapsedSeconds = clampedNonNegativeSeconds(now.timeIntervalSince(date))
        if elapsedSeconds < 60 {
            return "\(prefix) just now"
        }

        let elapsedMinutes = elapsedSeconds / 60
        if elapsedMinutes < 60 {
            return "\(prefix) \(elapsedMinutes)m ago"
        }

        let elapsedHours = elapsedMinutes / 60
        if elapsedHours < 24 {
            return "\(prefix) \(elapsedHours)h ago"
        }

        let elapsedDays = elapsedHours / 24
        return "\(prefix) \(elapsedDays)d ago"
    }

    static func expiredBucketSubtitle(for sourceKind: QuotaSourceKind) -> String {
        switch sourceKind {
        case .passive:
            "Updates on next use"
        case .polled:
            "Refresh to update"
        }
    }

    private static func clampedNonNegativeSeconds(_ interval: TimeInterval) -> Int {
        guard interval.isFinite, interval > 0 else { return 0 }
        let rounded = interval.rounded()
        let maxSeconds = Double(Int.max / 2)
        guard rounded < maxSeconds else {
            return Int.max / 2
        }
        return Int(rounded)
    }
}
