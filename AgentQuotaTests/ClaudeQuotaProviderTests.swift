import Foundation
import Testing

@testable import AgentQuota

private struct StubClaudeIntegration: ClaudeIntegrationControlling {
    let currentStatus: ClaudeIntegrationStatus

    @concurrent
    func status() async -> ClaudeIntegrationStatus {
        currentStatus
    }

    @concurrent
    func install() async -> ClaudeIntegrationStatus {
        currentStatus
    }

    @concurrent
    func uninstall() async -> ClaudeIntegrationUninstallResult {
        .cleanedUpWithoutModifyingSettings
    }
}

private func parseCache(_ json: String) -> ProviderFetchResult {
    ClaudeRateLimitsParser.parse(Data(json.utf8))
}

private func cacheJSON(
    rateLimits: String,
    schemaVersion: Int = 1,
    recordedAt: String = "2026-12-14T10:30:00Z",
) -> String {
    #"{"schema_version":\#(schemaVersion),"recorded_at":"\#(recordedAt)","rate_limits":\#(rateLimits)}"#
}

private func extractSnapshot(_ result: ProviderFetchResult) throws -> AgentQuotaSnapshot {
    guard case .success(let snapshot) = result else {
        throw TestFailure("Expected a snapshot, got \(result)")
    }
    return snapshot
}

private func isUnavailable(_ result: ProviderFetchResult) -> Bool {
    if case .failure(.unavailable) = result { true } else { false }
}

struct ClaudeRateLimitsParserTests {
    @Test func parsesBothWindowsWithNumericAndISO8601ResetTimes() throws {
        let json = """
            {
              "schema_version": 1,
              "recorded_at": "2026-12-14T10:30:00Z",
              "rate_limits": {
                "five_hour": {
                  "used_percentage": 23.5,
                  "resets_at": 1797122697,
                  "unknown_window_field": true
                },
                "seven_day": {
                  "used_percentage": 41.2,
                  "resets_at": "2026-12-20T00:00:00.250Z"
                },
                "unknown_limit": {"used_percentage": 99}
              }
            }
            """

        let snapshot = try extractSnapshot(parseCache(json))

        #expect(snapshot.agentID == .claude)
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_797_244_200))
        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].title == nil)
        let buckets = snapshot.groups[0].buckets
        #expect(buckets.map(\.id) == ["five_hour", "seven_day"])
        #expect(buckets.map(\.window) == [.fiveHour, .weekly])
        #expect(abs(buckets[0].remainingFraction - 0.765) < 0.000_001)
        #expect(buckets[0].remainingPercent == 77)
        #expect(buckets[0].resetsAt == Date(timeIntervalSince1970: 1_797_122_697))
        #expect(abs(buckets[1].remainingFraction - 0.588) < 0.000_001)
        #expect(buckets[1].remainingPercent == 59)
        #expect(buckets[1].resetsAt == Date(timeIntervalSince1970: 1_797_724_800.25))
    }

    @Test func parsesSingleWindowAndKeepsValidWindowWhenOtherIsMalformed() throws {
        let fiveHourOnly = cacheJSON(
            rateLimits: #"{"five_hour":{"used_percentage":0,"resets_at":"2026-12-14T15:30:00Z"},"seven_day":null}"#
        )
        let fiveSnapshot = try extractSnapshot(parseCache(fiveHourOnly))
        #expect(fiveSnapshot.groups[0].buckets.map(\.window) == [.fiveHour])
        #expect(fiveSnapshot.groups[0].buckets[0].remainingPercent == 100)

        let sevenDayOnly = cacheJSON(
            rateLimits: #"{"seven_day":{"used_percentage":100}}"#,
            recordedAt: "2026-12-14T10:30:00.500Z",
        )
        let sevenSnapshot = try extractSnapshot(parseCache(sevenDayOnly))
        #expect(sevenSnapshot.groups[0].buckets.map(\.window) == [.weekly])
        #expect(sevenSnapshot.groups[0].buckets[0].remainingPercent == 0)
        #expect(sevenSnapshot.groups[0].buckets[0].resetsAt == nil)

        // Malformed seven_day must not discard a valid five_hour window.
        let partialMalformed = cacheJSON(
            rateLimits: #"{"five_hour":{"used_percentage":20},"seven_day":{"resets_at":1797122697}}"#
        )
        let partialSnapshot = try extractSnapshot(parseCache(partialMalformed))
        #expect(partialSnapshot.groups[0].buckets.map(\.window) == [.fiveHour])
        #expect(partialSnapshot.groups[0].buckets[0].remainingPercent == 80)
    }

    @Test(arguments: [(-10.0, 1.0), (0.0, 1.0), (100.0, 0.0), (125.0, 0.0)])
    func clampsUsedPercentageOutside0To100(used: Double, expectedRemaining: Double) throws {
        let json = cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":\#(used)}}"#)

        let bucket = try extractSnapshot(parseCache(json)).groups[0].buckets[0]
        #expect(bucket.remainingFraction == expectedRemaining)
    }

    @Test(arguments: ["0", "-5", #""1970-01-01T00:00:00Z""#, #""not-a-date""#, "null", "true", #"{"epoch":1}"#])
    func treatsInvalidOrEpochResetTimeAsNil(rawReset: String) throws {
        let json = cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":20,"resets_at":\#(rawReset)}}"#)

        let bucket = try extractSnapshot(parseCache(json)).groups[0].buckets[0]
        #expect(bucket.resetsAt == nil)
    }

    @Test(arguments: [
        "",
        "not json",
        cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":10}}"#, schemaVersion: 2),
        cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":10}}"#, recordedAt: "not-a-date"),
        cacheJSON(rateLimits: "{}"),
        cacheJSON(rateLimits: #"{"five_hour":null,"seven_day":null}"#),
        cacheJSON(rateLimits: #"{"five_hour":{}}"#),
        cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":NaN}}"#),
    ])
    func reportsMalformedCacheAsUnavailable(json: String) {
        #expect(isUnavailable(parseCache(json)))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ClaudeQuotaProviderTests {
    private let tempDir: TemporaryDirectory

    init() throws {
        tempDir = try TemporaryDirectory()
    }

    @Test(arguments: [
        ClaudeIntegrationStatus.notInstalled,
        .externallyModified(currentCommand: "echo custom"),
        .externallyModified(currentCommand: nil),
    ])
    func reportsNotInstalledOrExternallyModifiedAsNotConnected(status: ClaudeIntegrationStatus) async throws {
        let cacheURL = tempDir.file("claude-rate-limits.json")
        let validCache = cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":10}}"#)
        try Data(validCache.utf8).write(to: cacheURL)
        let provider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: status),
            cacheFileURL: cacheURL,
        )

        let result = await provider.fetchQuota()

        #expect(result == .failure(.notConnected))
    }

    @Test func reportsMissingCacheAsWaitingForDataWhenInstalled() async {
        let provider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: false)),
            cacheFileURL: tempDir.file("claude-rate-limits.json"),
        )

        let result = await provider.fetchQuota()

        #expect(result == .failure(.waitingForData))
    }

    @Test func reportsNotConnectedWhenUninstalledBetweenStatusCheckAndCacheRead() async {
        struct TransitioningIntegration: ClaudeIntegrationControlling {
            let calls = LockedValue(0)

            @concurrent
            func status() async -> ClaudeIntegrationStatus {
                var current = 0
                calls.update { count in
                    count += 1
                    current = count
                }
                return current == 1 ? .installed(wrapsExistingCommand: false) : .notInstalled
            }

            @concurrent
            func install() async -> ClaudeIntegrationStatus {
                .notInstalled
            }

            @concurrent
            func uninstall() async -> ClaudeIntegrationUninstallResult {
                .cleanedUpWithoutModifyingSettings
            }
        }
        let provider = ClaudeQuotaProvider(
            integration: TransitioningIntegration(),
            cacheFileURL: tempDir.file("claude-rate-limits.json"),
        )

        let result = await provider.fetchQuota()

        #expect(result == .failure(.notConnected))
    }

    @Test func readsCacheAndEvaluatesExpirationAfterResetsAt() async throws {
        let cacheURL = tempDir.file("claude-rate-limits.json")
        let resetTimestamp = 1_797_122_697.0
        let json = """
            {
              "schema_version": 1,
              "recorded_at": "2026-12-12T20:00:00Z",
              "rate_limits": {
                "five_hour": {"used_percentage": 35.0, "resets_at": \(Int(resetTimestamp))},
                "seven_day": {"used_percentage": 60.0, "resets_at": "2026-12-20T00:00:00Z"}
              }
            }
            """
        try Data(json.utf8).write(to: cacheURL)

        let provider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: true)),
            cacheFileURL: cacheURL,
        )

        let snapshot = try extractSnapshot(await provider.fetchQuota())

        #expect(snapshot.agentID == .claude)
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_797_105_600))
        let fiveHour = snapshot.groups[0].buckets[0]
        #expect(fiveHour.remainingPercent == 65)
        let resetDate = Date(timeIntervalSince1970: resetTimestamp)
        #expect(!fiveHour.isExpired(at: resetDate.addingTimeInterval(-1)))
        #expect(fiveHour.isExpired(at: resetDate))
        #expect(fiveHour.isExpired(at: resetDate.addingTimeInterval(60)))
    }

    @Test func reportsCorruptedOrUnreadableCacheAsUnavailable() async throws {
        let corruptURL = tempDir.file("corrupt.json")
        try Data("{corrupt".utf8).write(to: corruptURL)
        let corruptProvider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: false)),
            cacheFileURL: corruptURL,
        )
        #expect(isUnavailable(await corruptProvider.fetchQuota()))

        // Valid JSON file made unreadable (000) and a directory path must both return .unavailable, not .waitingForData.
        let unreadableURL = tempDir.file("unreadable.json")
        try Data(cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":10}}"#).utf8).write(to: unreadableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadableURL.path)
        }
        let unreadableProvider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: false)),
            cacheFileURL: unreadableURL,
        )
        #expect(isUnavailable(await unreadableProvider.fetchQuota()))

        let dirProvider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: false)),
            cacheFileURL: tempDir.url,
        )
        #expect(isUnavailable(await dirProvider.fetchQuota()))
    }

    @Test @MainActor func readsCacheFileOffTheMainActor() async throws {
        let cacheURL = tempDir.file("claude-rate-limits.json")
        let payload = cacheJSON(rateLimits: #"{"five_hour":{"used_percentage":25}}"#)
        try Data(payload.utf8).write(to: cacheURL)
        let readOnMainThread = LockedValue<Bool?>(nil)
        let provider = ClaudeQuotaProvider(
            integration: StubClaudeIntegration(currentStatus: .installed(wrapsExistingCommand: false)),
            cacheFileURL: cacheURL,
        ) { url in
            readOnMainThread.set(isOnMainThread())
            return try Data(contentsOf: url)
        }

        #expect(isOnMainThread())
        let snapshot = try extractSnapshot(await provider.fetchQuota())

        #expect(readOnMainThread.value == false)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 75)
    }
}
