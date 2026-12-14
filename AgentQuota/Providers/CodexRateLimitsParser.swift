import Foundation

/// Normalizes `account/rateLimits/read` responses and JSON-RPC errors from `codex app-server`.
nonisolated enum CodexRateLimitsParser {
    private static let primaryLimitID = "codex"

    /// Parses a full JSON-RPC response line containing `"result": { ... }`.
    static func parseRPCResponse(_ data: Data, fetchedAt: Date) -> ProviderFetchResult {
        decodeAndNormalize(RPCResultEnvelope.self, from: data, fetchedAt: fetchedAt, extract: \.result)
    }

    /// Parses the decoded `result` payload of `account/rateLimits/read`.
    static func parseResult(_ data: Data, fetchedAt: Date) -> ProviderFetchResult {
        decodeAndNormalize(RateLimitsResponse.self, from: data, fetchedAt: fetchedAt) { $0 }
    }

    private static func decodeAndNormalize<Payload: Decodable>(
        _ type: Payload.Type,
        from data: Data,
        fetchedAt: Date,
        extract: (Payload) -> RateLimitsResponse,
    ) -> ProviderFetchResult {
        let decoded: Payload
        do {
            decoded = try JSONDecoder().decode(type, from: data)
        } catch {
            return .failure(.unavailable(reason: "codex returned output that could not be read"))
        }
        return normalize(extract(decoded), fetchedAt: fetchedAt)
    }

    /// Classifies a JSON-RPC error returned by `codex app-server`.
    static func classifyRPCError(code: Int, message: String) -> ProviderIssue {
        if indicatesUnauthenticated(message) {
            return .notAuthenticated
        }
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty {
            return .unavailable(reason: "codex returned RPC error \(code)")
        }
        return .unavailable(reason: "codex returned RPC error \(code): \(detail)")
    }

    private static func normalize(_ response: RateLimitsResponse, fetchedAt: Date) -> ProviderFetchResult {
        let entries: [(key: String, snapshot: RateLimitSnapshot)]
        if let byLimitID = response.rateLimitsByLimitId, !byLimitID.isEmpty {
            entries = sortedLimitEntries(byLimitID)
        } else if let fallback = response.rateLimits {
            let key = nonEmpty(fallback.limitId) ?? primaryLimitID
            entries = [(key: key, snapshot: fallback)]
        } else {
            return .failure(.unavailable(reason: "codex response did not include rate limits"))
        }

        var groups = entries.compactMap { entry in
            makeQuotaGroup(key: entry.key, snapshot: entry.snapshot)
        }
        guard !groups.isEmpty else {
            // A response whose snapshots have neither primary nor secondary windows indicates a
            // non-subscription or unauthenticated account state.
            return .failure(.notAuthenticated)
        }

        if groups.count == 1 {
            groups = groups.map { QuotaGroup(id: $0.id, title: nil, buckets: $0.buckets) }
        }
        return .success(AgentQuotaSnapshot(agentID: .codex, groups: groups, updatedAt: fetchedAt))
    }

    private static func sortedLimitEntries(
        _ map: [String: RateLimitSnapshot]
    ) -> [(key: String, snapshot: RateLimitSnapshot)] {
        map.sorted { lhs, rhs in
            if lhs.key == primaryLimitID {
                return rhs.key != primaryLimitID
            }
            if rhs.key == primaryLimitID {
                return false
            }
            return lhs.key < rhs.key
        }
        .map { (key: $0.key, snapshot: $0.value) }
    }

    private static func makeQuotaGroup(key: String, snapshot: RateLimitSnapshot) -> QuotaGroup? {
        var buckets: [QuotaBucket] = []
        if let primary = snapshot.primary {
            buckets.append(primary.quotaBucket(id: "\(key)-primary", fallbackTitle: "Primary Limit"))
        }
        if let secondary = snapshot.secondary {
            buckets.append(secondary.quotaBucket(id: "\(key)-secondary", fallbackTitle: "Secondary Limit"))
        }
        guard !buckets.isEmpty else { return nil }

        let title: String
        if let limitName = nonEmpty(snapshot.limitName) {
            title = limitName
        } else if let limitID = nonEmpty(snapshot.limitId) {
            title = limitID == primaryLimitID ? "Codex" : limitID
        } else if let nonEmptyKey = nonEmpty(key) {
            title = nonEmptyKey == primaryLimitID ? "Codex" : nonEmptyKey
        } else {
            title = "Codex"
        }
        return QuotaGroup(id: key, title: title, buckets: buckets)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let unauthenticatedPhrases = [
        "authentication required",
        "not authenticated",
        "unauthenticated",
        "not logged in",
        "not signed in",
        "login required",
        "sign in required",
        "unauthorized",
        "token_expired",
        "token expired",
        "refresh token has expired",
    ]

    private static func indicatesUnauthenticated(_ message: String) -> Bool {
        let lowered = message.lowercased()
        if lowered.contains("proxy authentication required") {
            return false
        }
        return unauthenticatedPhrases.contains { lowered.contains($0) }
    }
}

extension CodexRateLimitsParser {
    nonisolated private struct RPCResultEnvelope: Decodable {
        let result: RateLimitsResponse
    }

    nonisolated private struct RateLimitsResponse: Decodable {
        let rateLimits: RateLimitSnapshot?
        let rateLimitsByLimitId: [String: RateLimitSnapshot]?
    }

    nonisolated private struct RateLimitSnapshot: Decodable {
        let limitId: String?
        let limitName: String?
        let primary: RateLimitWindow?
        let secondary: RateLimitWindow?
        // Kept as a free-form string so unknown plan types never fail decoding.
        let planType: String?
    }

    nonisolated private struct RateLimitWindow: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Double?

        func quotaBucket(id: String, fallbackTitle: String) -> QuotaBucket {
            let (window, title) = resolvedWindow(fallbackTitle: fallbackTitle)
            let resetDate: Date? =
                if let resetsAt, resetsAt > 0 {
                    Date(timeIntervalSince1970: resetsAt)
                } else {
                    nil
                }
            return QuotaBucket(
                id: id,
                title: title,
                window: window,
                remainingFraction: 1.0 - usedPercent / 100.0,
                resetsAt: resetDate,
            )
        }

        private func resolvedWindow(fallbackTitle: String) -> (QuotaWindow, String) {
            switch windowDurationMins {
            case 300:
                (.fiveHour, "5-Hour Limit")
            case 10_080:
                (.weekly, "Weekly Limit")
            case let mins? where mins > 0:
                (.other("\(mins)m"), Self.customWindowTitle(minutes: mins))
            default:
                (.other(""), fallbackTitle)
            }
        }

        private static func customWindowTitle(minutes: Int) -> String {
            if minutes.isMultiple(of: 24 * 60) {
                return "\(minutes / (24 * 60))-Day Limit"
            }
            if minutes.isMultiple(of: 60) {
                return "\(minutes / 60)-Hour Limit"
            }
            return "\(minutes)-Minute Limit"
        }
    }
}
