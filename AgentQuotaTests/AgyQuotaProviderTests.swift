import Foundation
import Testing

@testable import AgentQuota

private let fetchedAt = Date(timeIntervalSince1970: 2_000_000_000)

/// Output of `agy usage --json` (agy 1.5.27), with the long descriptions shortened.
private let twoGroupsJSON = """
    {"conversation_id":"","status":"SUCCESS","response":"Gemini Models\\tWeekly Limit Remaining\\t9%\\t\\n",
     "duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0},
     "command":{"name":"usage","data":{"description":"Within each group, models share limits.","groups":[
       {"name":"Gemini Models","description":"Models within this group: Gemini","buckets":[
         {"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"You have used some.",
          "window":"weekly","remaining_fraction":0.0871519222855568,"reset_time":"2026-12-13T00:44:57Z"},
         {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,
          "reset_time":"2026-12-10T14:43:12Z"}]},
       {"name":"Claude and GPT models","description":"Models within this group: Claude","buckets":[
         {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,
          "reset_time":"2026-12-11T08:18:24Z"},
         {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]}]}}}
    """

private func usageJSON(buckets: String, groupName: String = "Gemini Models", status: String = "SUCCESS") -> String {
    """
    {"status":"\(status)","command":{"name":"usage","data":{"groups":[
      {"name":"\(groupName)","buckets":[\(buckets)]}]}}}
    """
}

private func parse(_ json: String) -> ProviderFetchResult {
    AgyUsageParser.parse(Data(json.utf8), fetchedAt: fetchedAt)
}

private func snapshot(_ result: ProviderFetchResult) throws -> AgentQuotaSnapshot {
    guard case .success(let snapshot) = result else {
        throw TestFailure("Expected a snapshot, got \(result)")
    }
    return snapshot
}

private func isUnavailable(_ result: ProviderFetchResult) -> Bool {
    if case .failure(.unavailable) = result { true } else { false }
}

struct AgyUsageParserTests {
    @Test func parsesMultipleGroupsWithTitles() throws {
        let snapshot = try snapshot(parse(twoGroupsJSON))

        #expect(snapshot.agentID == .agy)
        #expect(snapshot.updatedAt == fetchedAt)
        #expect(snapshot.groups.map(\.title) == ["Gemini Models", "Claude and GPT models"])
        let gemini = snapshot.groups[0].buckets
        #expect(gemini.map(\.id) == ["gemini-weekly", "gemini-5h"])
        #expect(gemini.map(\.title) == ["Weekly Limit Remaining", "Five Hour Limit Remaining"])
        #expect(gemini.map(\.window) == [.weekly, .fiveHour])
        #expect(gemini[0].remainingFraction == 0.0871519222855568)
        #expect(gemini[0].remainingPercent == 9)
        #expect(gemini[0].resetsAt == Date(timeIntervalSince1970: 1_797_122_697))
        #expect(snapshot.groups[1].buckets[1].resetsAt == nil)
    }

    @Test func singleGroupHasNoTitle() throws {
        let json = usageJSON(buckets: #"{"id":"w","name":"Weekly","window":"weekly","remaining_fraction":0.5}"#)

        let snapshot = try snapshot(parse(json))

        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].title == nil)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 50)
    }

    @Test func treatsOmittedFractionAsNothingRemaining() throws {
        // agy leaves the field out when the limit is used up.
        let json = usageJSON(buckets: #"{"id":"w","window":"weekly","reset_time":"2026-12-13T00:44:57Z"}"#)

        let bucket = try snapshot(parse(json)).groups[0].buckets[0]

        #expect(bucket.remainingFraction == 0)
        #expect(bucket.remainingPercent == 0)
        #expect(bucket.resetsAt == Date(timeIntervalSince1970: 1_797_122_697))
    }

    @Test func keepsUnknownWindows() throws {
        let json = usageJSON(buckets: #"{"id":"m","name":"Monthly","window":"monthly","remaining_fraction":0.5}"#)

        #expect(try snapshot(parse(json)).groups[0].buckets[0].window == .other("monthly"))
    }

    @Test(arguments: [(-0.2, 0.0), (1.7, 1.0), (0.0, 0.0), (1.0, 1.0)])
    func clampsFiniteFractionsOutsideTheUnitRange(raw: Double, expected: Double) throws {
        let json = usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":\#(raw)}"#)

        #expect(try snapshot(parse(json)).groups[0].buckets[0].remainingFraction == expected)
    }

    @Test(arguments: [
        #""1970-01-01T00:00:00Z""#,
        #""0001-01-01T00:00:00Z""#,
        "0",
        "-5",
        #""not a date""#,
        "null",
    ])
    func treatsResetTimesAtOrBeforeTheEpochAsUnset(rawResetTime: String) throws {
        let json = usageJSON(
            buckets: #"{"id":"w","window":"weekly","remaining_fraction":0.5,"reset_time":\#(rawResetTime)}"#
        )

        #expect(try snapshot(parse(json)).groups[0].buckets[0].resetsAt == nil)
    }

    @Test(arguments: [
        (#""2026-12-13T00:44:57Z""#, 1_797_122_697.0),
        (#""2026-12-13T00:44:57.250Z""#, 1_797_122_697.25),
        ("1797122697", 1_797_122_697.0),
    ])
    func readsResetTimes(rawResetTime: String, seconds: Double) throws {
        let json = usageJSON(
            buckets: #"{"id":"w","window":"weekly","remaining_fraction":0.5,"reset_time":\#(rawResetTime)}"#
        )

        #expect(try snapshot(parse(json)).groups[0].buckets[0].resetsAt == Date(timeIntervalSince1970: seconds))
    }

    @Test func skipsGroupsWithoutBuckets() throws {
        let json = """
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Empty","buckets":[]},
              {"name":"Full","buckets":[{"id":"w","window":"weekly","remaining_fraction":0.5}]}]}}}
            """

        let snapshot = try snapshot(parse(json))

        #expect(snapshot.groups.map(\.id) == ["Full"])
        #expect(snapshot.groups[0].title == nil)
    }

    @Test(arguments: [
        usageJSON(buckets: ""),
        #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#,
        #"{"status":"SUCCESS","command":{"name":"usage","data":{}}}"#,
        #"{"status":"SUCCESS","command":{"name":"usage"}}"#,
    ])
    func reportsMissingQuotaAsUnavailable(json: String) {
        #expect(isUnavailable(parse(json)))
    }

    @Test(arguments: [
        "",
        "not json",
        usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":NaN}"#),
        usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":Infinity}"#),
        usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":1e999}"#),
        usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":"0.5"}"#),
    ])
    func reportsMalformedOutputAsUnavailable(json: String) {
        #expect(isUnavailable(parse(json)))
    }

    @Test func requiresTheUsageCommand() {
        let json = twoGroupsJSON.replacingOccurrences(of: #""name":"usage""#, with: #""name":"models""#)

        #expect(isUnavailable(parse(json)))
    }

    @Test func reportsFailedStatusAsUnavailable() {
        let json = usageJSON(buckets: #"{"id":"w","window":"weekly","remaining_fraction":0.5}"#, status: "ERROR")

        #expect(isUnavailable(parse(json)))
    }

    @Test func reportsSignedOutStatusAsNotAuthenticated() {
        let json = #"{"status":"ERROR","response":"Authentication expired. Please log back in."}"#

        #expect(parse(json) == .failure(.notAuthenticated))
    }

    @Test(arguments: [
        "Error: failed to open log in /Users/someone/.gemini/logs: permission denied",
        // Messages agy prints about other services.
        "not signed in to MCP server example with the current account",
        "Not signed in to github.com. Set GH_TOKEN or run 'gh auth login'.",
        "Print mode: not authenticated, trying silent auth",
        "doRefreshQuota: skipped (not logged in)",
        "rpc error: code = Unavailable desc = connection refused",
    ])
    func doesNotMistakeOtherErrorsMentioningSignInForSignedOut(message: String) {
        let output = ProcessOutput(
            terminationStatus: 1,
            terminationReason: .exit,
            standardOutput: Data(),
            standardError: Data(message.utf8),
        )

        #expect(isUnavailable(AgyUsageParser.result(of: output, fetchedAt: fetchedAt)))
    }

    @Test(arguments: [
        // Observed from `agy usage --json` with no account signed in.
        "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.",
        "stored CLI credentials are expired or revoked; run `agy` to sign in again",
        "stored credentials are expired or revoked: token revoked",
        "Welcome back! You are currently not signed in.",
        "not signed in (personal); run 'agy login' to sign in",
        "not authenticated: no stored credentials found",
        "Authentication expired. Please log back in.",
        "Please log out (/logout) and log back in.",
        "Unknown error. Please try signing in again.",
        "not signed in; run 'agy login' to sign in",
        "Error: shared CLI server is not authenticated (expired). Run `agy` to sign in first.",
        "Print mode: not logged in and no controlling terminal; cannot complete interactive login",
    ])
    func recognizesAgySignOutMessages(message: String) {
        let output = ProcessOutput(
            terminationStatus: 1,
            terminationReason: .exit,
            standardOutput: Data(),
            standardError: Data(message.utf8),
        )

        #expect(AgyUsageParser.result(of: output, fetchedAt: fetchedAt) == .failure(.notAuthenticated))
    }

    @Test func classifiesOtherFailedExitsAsUnavailable() {
        let output = ProcessOutput(
            terminationStatus: 2,
            terminationReason: .exit,
            standardOutput: Data(twoGroupsJSON.utf8),
            standardError: Data("network unreachable\nretrying\n".utf8),
        )

        #expect(
            AgyUsageParser.result(of: output, fetchedAt: fetchedAt)
                == .failure(.unavailable(reason: "agy exited with status 2: network unreachable"))
        )
    }

    @Test func classifiesCrashAsUnavailable() {
        let output = ProcessOutput(
            terminationStatus: 0,
            terminationReason: .uncaughtSignal,
            standardOutput: Data(twoGroupsJSON.utf8),
            standardError: Data(),
        )

        #expect(isUnavailable(AgyUsageParser.result(of: output, fetchedAt: fetchedAt)))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AgyQuotaProviderTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func provider(timeout: Duration = .seconds(10)) -> AgyQuotaProvider {
        let locator = ExecutableLocator(
            configuration: .init(
                environment: ["PATH": "/usr/bin:/bin", "HOME": directory.path],
                standardDirectories: [directory.path],
            )
        )
        return AgyQuotaProvider(locator: locator, clock: FixedClock(now: fetchedAt), timeout: timeout)
    }

    @Test func reportsMissingCLIAsNotInstalled() async {
        #expect(await provider().fetchQuota() == .failure(.notInstalled))
    }

    @Test func usesCustomExecutablePathOverDiscoveredBinary() async throws {
        try directory.makeScript("agy", body: "echo 'wrong binary' >&2; exit 1")
        let customDir = try TemporaryDirectory()
        let fixture = customDir.file("fixture.json")
        try twoGroupsJSON.write(to: fixture, atomically: true, encoding: .utf8)
        let customBinary = try customDir.makeScript(
            "custom-agy",
            body: """
                [ "$1 $2" = "usage --json" ] || exit 64
                cat "\(fixture.path)"
                """,
        )

        let result = await provider().fetchQuota(executablePath: customBinary.path)

        #expect(result == parse(twoGroupsJSON))
    }

    @Test func reportsInvalidCustomExecutablePathSeparatelyFromNotInstalled() async throws {
        try directory.makeScript("agy", body: "exit 0")
        let missingPath = directory.file("does-not-exist").path

        let result = await provider().fetchQuota(executablePath: missingPath)

        #expect(result == .failure(.configuredExecutableNotFound(path: missingPath)))
    }

    @Test func runsUsageCommandAndParsesItsOutput() async throws {
        let fixture = directory.file("fixture.json")
        try twoGroupsJSON.write(to: fixture, atomically: true, encoding: .utf8)
        try directory.makeScript(
            "agy",
            body: """
                [ "$1 $2" = "usage --json" ] || { echo "unexpected arguments: $*" >&2; exit 64; }
                cat "\(fixture.path)"
                """,
        )

        let result = await provider().fetchQuota()

        #expect(result == parse(twoGroupsJSON))
        #expect(try snapshot(result).groups.count == 2)
    }

    @Test func reportsTimeoutAsUnavailable() async throws {
        try directory.makeScript("agy", body: "sleep 30")
        let start = ContinuousClock.now

        let result = await provider(timeout: .milliseconds(300)).fetchQuota()

        #expect(result == .failure(.unavailable(reason: "agy did not respond in time")))
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func reportsSignedOutCLIAsNotAuthenticated() async throws {
        // What agy prints when nobody is signed in.
        try directory.makeScript(
            "agy",
            body: """
                echo 'Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.' >&2
                exit 1
                """,
        )

        #expect(await provider().fetchQuota() == .failure(.notAuthenticated))
    }

    @Test func reportsMalformedOutputAsUnavailable() async throws {
        try directory.makeScript("agy", body: "echo '{\"status\":'")

        #expect(isUnavailable(await provider().fetchQuota()))
    }
}

private struct FixedClock: WallClock {
    let now: Date

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
