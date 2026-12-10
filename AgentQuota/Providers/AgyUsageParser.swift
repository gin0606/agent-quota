import Foundation

/// Interprets the result of `agy usage --json`.
nonisolated enum AgyUsageParser {
    /// Classifies a finished `agy usage --json` run.
    static func result(of output: ProcessOutput, fetchedAt: Date) -> ProviderFetchResult {
        guard output.succeeded else {
            let message = text(output.standardError) + "\n" + text(output.standardOutput)
            if indicatesSignedOut(message) {
                return .failure(.notAuthenticated)
            }
            let detail = firstLine(of: text(output.standardError)) ?? "no error output"
            return .failure(.unavailable(reason: "agy exited with status \(output.terminationStatus): \(detail)"))
        }
        return parse(output.standardOutput, fetchedAt: fetchedAt)
    }

    /// Parses the JSON that `agy usage --json` prints.
    static func parse(_ data: Data, fetchedAt: Date) -> ProviderFetchResult {
        let response: Response
        // JSONDecoder rejects NaN, infinities, and numbers too large for Double, so every decoded
        // fraction is finite.
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            return .failure(.unavailable(reason: "agy returned output that could not be read"))
        }
        guard response.status == "SUCCESS", response.command?.name == "usage" else {
            if indicatesSignedOut([response.status, response.response ?? ""].joined(separator: "\n")) {
                return .failure(.notAuthenticated)
            }
            return .failure(.unavailable(reason: "agy reported status \(response.status)"))
        }

        let rawGroups = response.command?.data?.groups ?? []
        var groups = rawGroups.enumerated().compactMap { index, group in group.quotaGroup(index: index) }
        guard !groups.isEmpty else {
            return .failure(.unavailable(reason: "agy reported no quota"))
        }
        if groups.count == 1 {
            groups = groups.map { QuotaGroup(id: $0.id, title: nil, buckets: $0.buckets) }
        }
        return .success(AgentQuotaSnapshot(agentID: .agy, groups: groups, updatedAt: fetchedAt))
    }

    /// Phrases from agy's own sign-out messages, matched whole. Shorter fragments such as "not signed
    /// in" also occur in agy's messages about other services (MCP servers, GitHub), and misreading a
    /// transient failure as signed out would discard the last values.
    private static let signedOutPhrases = [
        // What `agy usage` prints when nobody is signed in.
        "please sign in to view account usage",
        "stored cli credentials are expired or revoked",
        "stored credentials are expired or revoked",
        "authentication expired. please log back in",
        "please log out (/logout) and log back in",
        "please try signing in again",
        "you are currently not signed in",
        "not signed in; run",
        "not signed in (",
        "to sign in first",
        "not logged in and no controlling terminal",
        "not authenticated: no stored credentials found",
    ]

    private static func indicatesSignedOut(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return signedOutPhrases.contains { lowered.contains($0) }
    }

    private static func text(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? ""
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first.map(String.init)
    }
}

extension AgyUsageParser {
    nonisolated private struct Response: Decodable {
        let status: String
        let response: String?
        let command: Command?
    }

    nonisolated private struct Command: Decodable {
        let name: String
        let data: CommandData?
    }

    nonisolated private struct CommandData: Decodable {
        let groups: [Group]?
    }

    nonisolated private struct Group: Decodable {
        let name: String?
        let buckets: [Bucket]?

        /// `nil` for a group without buckets, which has nothing to show.
        func quotaGroup(index: Int) -> QuotaGroup? {
            let quotaBuckets = (buckets ?? []).enumerated()
                .map { bucketIndex, bucket in bucket.quotaBucket(fallbackID: "\(index)-\(bucketIndex)") }
            guard !quotaBuckets.isEmpty else { return nil }
            return QuotaGroup(id: name ?? "\(index)", title: name, buckets: quotaBuckets)
        }
    }

    nonisolated private struct Bucket: Decodable {
        let id: String?
        let name: String?
        let window: String?
        /// agy omits the field when nothing remains (Go `omitempty`).
        let remainingFraction: Double?
        let resetTime: ResetTime?

        enum CodingKeys: String, CodingKey {
            case id = "id"
            case name = "name"
            case window = "window"
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }

        func quotaBucket(fallbackID: String) -> QuotaBucket {
            QuotaBucket(
                id: id ?? fallbackID,
                title: name ?? window ?? "",
                window: quotaWindow,
                remainingFraction: remainingFraction ?? 0,
                resetsAt: resetTime?.date,
            )
        }

        private var quotaWindow: QuotaWindow {
            switch window {
            case "5h":
                .fiveHour
            case "weekly":
                .weekly
            default:
                .other(window ?? "")
            }
        }
    }

    /// A reset time given as an ISO 8601 string or as Unix seconds. Times at or before the Unix epoch
    /// mean that no reset time is set.
    nonisolated private struct ResetTime: Decodable {
        let date: Date?

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let parsed: Date?
            if let seconds = try? container.decode(Double.self) {
                parsed = Date(timeIntervalSince1970: seconds)
            } else {
                let string = try container.decode(String.self)
                parsed =
                    (try? Date(string, strategy: .iso8601))
                    ?? (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            }
            if let parsed, parsed.timeIntervalSince1970 > 0 {
                date = parsed
            } else {
                date = nil
            }
        }
    }
}
