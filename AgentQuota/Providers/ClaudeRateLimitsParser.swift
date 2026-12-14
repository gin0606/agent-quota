import Foundation

/// Parses `claude-rate-limits.json` written by the Claude Code `statusLine` wrapper.
nonisolated enum ClaudeRateLimitsParser {
    static let supportedSchemaVersion = 1

    static func parse(_ data: Data) -> ProviderFetchResult {
        let payload: CachePayload
        do {
            payload = try JSONDecoder().decode(CachePayload.self, from: data)
        } catch {
            return .failure(.unavailable(reason: "Claude rate-limit cache could not be read"))
        }

        guard payload.schemaVersion == supportedSchemaVersion else {
            return .failure(
                .unavailable(reason: "Unsupported Claude rate-limit cache schema version \(payload.schemaVersion)")
            )
        }

        guard let recordedAt = Self.parseISO8601Date(payload.recordedAt) else {
            return .failure(.unavailable(reason: "Claude rate-limit cache has an invalid recorded_at timestamp"))
        }

        var buckets: [QuotaBucket] = []
        if let fiveHour = payload.rateLimits.fiveHour {
            buckets.append(fiveHour.quotaBucket(id: "five_hour", title: "5-Hour Limit", window: .fiveHour))
        }
        if let sevenDay = payload.rateLimits.sevenDay {
            buckets.append(sevenDay.quotaBucket(id: "seven_day", title: "7-Day Limit", window: .weekly))
        }

        guard !buckets.isEmpty else {
            return .failure(.unavailable(reason: "Claude rate-limit cache contains no quota windows"))
        }

        return .success(
            AgentQuotaSnapshot(
                agentID: .claude,
                groups: [QuotaGroup(id: "claude", title: nil, buckets: buckets)],
                updatedAt: recordedAt,
            )
        )
    }

    private static func parseISO8601Date(_ string: String) -> Date? {
        (try? Date(string, strategy: .iso8601))
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

extension ClaudeRateLimitsParser {
    nonisolated private struct CachePayload: Decodable {
        let schemaVersion: Int
        let recordedAt: String
        let rateLimits: RateLimits

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case recordedAt = "recorded_at"
            case rateLimits = "rate_limits"
        }
    }

    nonisolated private struct RateLimits: Decodable {
        let fiveHour: RateLimitWindow?
        let sevenDay: RateLimitWindow?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }

        /// Decodes each window independently so an incomplete or malformed field in one window does
        /// not discard valid quota data in the other.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fiveHour = try? container.decodeIfPresent(RateLimitWindow.self, forKey: .fiveHour)
            sevenDay = try? container.decodeIfPresent(RateLimitWindow.self, forKey: .sevenDay)
        }
    }

    nonisolated private struct RateLimitWindow: Decodable {
        let usedPercentage: Double
        let resetsAt: ResetTime?

        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
        }

        func quotaBucket(id: String, title: String, window: QuotaWindow) -> QuotaBucket {
            QuotaBucket(
                id: id,
                title: title,
                window: window,
                remainingFraction: 1.0 - usedPercentage / 100.0,
                resetsAt: resetsAt?.date,
            )
        }
    }

    /// A reset time given as Unix seconds or an ISO 8601 string. Times at or before the Unix epoch
    /// mean that no reset time is set.
    nonisolated private struct ResetTime: Decodable {
        let date: Date?

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let parsed: Date?
            if let seconds = try? container.decode(Double.self) {
                parsed = Date(timeIntervalSince1970: seconds)
            } else if let string = try? container.decode(String.self) {
                parsed = ClaudeRateLimitsParser.parseISO8601Date(string)
            } else {
                parsed = nil
            }
            if let parsed, parsed.timeIntervalSince1970 > 0 {
                date = parsed
            } else {
                date = nil
            }
        }
    }
}
