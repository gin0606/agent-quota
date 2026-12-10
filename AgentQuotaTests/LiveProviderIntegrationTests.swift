import Foundation
import Testing

@testable import AgentQuota

/// Runs the real agent CLIs installed on this machine. Skipped unless `xcodebuild` is given
/// `TEST_RUNNER_AGENT_QUOTA_RUN_LIVE_CLI_TESTS=1`, which reaches the tests without the prefix.
@Suite(
    .enabled(
        if: ProcessInfo.processInfo.environment["AGENT_QUOTA_RUN_LIVE_CLI_TESTS"] == "1",
        "Set TEST_RUNNER_AGENT_QUOTA_RUN_LIVE_CLI_TESTS=1 to run the installed agent CLIs",
    )
)
struct LiveProviderIntegrationTests {
    @Test func agyLiveFetch() async {
        let provider = AgyQuotaProvider(locator: ExecutableLocator(configuration: .live()))

        let result = await provider.fetchQuota()

        guard case .success(let snapshot) = result else {
            Issue.record("agy did not return quota: \(result)")
            return
        }
        #expect(snapshot.agentID == .agy)
        #expect(!snapshot.groups.isEmpty)
        let buckets = snapshot.groups.flatMap(\.buckets)
        #expect(!buckets.isEmpty)
        for bucket in buckets {
            #expect((0...100).contains(bucket.remainingPercent), "\(bucket.title): \(bucket.remainingPercent)%")
        }
    }

    /// The model clamps fractions and reads a missing one as nothing remaining, so a change in how agy
    /// reports them (as percentages, or under another name) would only show up in its raw output.
    @Test func agyReportsBucketsInTheFormatTheParserReads() async throws {
        guard case .found(let agy) = await ExecutableLocator(configuration: .live()).locate("agy") else {
            Issue.record("agy is not installed")
            return
        }

        let output = try await ProcessRunner()
            .run(ProcessRequest(executableURL: agy, arguments: ["usage", "--json"], timeout: .seconds(15)))

        let json = try #require(try JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any])
        let command = try #require(json["command"] as? [String: Any])
        let data = try #require(command["data"] as? [String: Any])
        let groups = try #require(data["groups"] as? [[String: Any]])
        let buckets = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }
        #expect(!buckets.isEmpty)
        let knownKeys: Set = ["id", "name", "description", "window", "remaining_fraction", "reset_time"]
        for bucket in buckets {
            let id = bucket["id"] ?? "?"
            #expect(Set(bucket.keys).isSubset(of: knownKeys), "\(id): \(bucket.keys.sorted())")
            // agy omits the field when nothing remains.
            let fraction = bucket["remaining_fraction"] as? Double ?? 0
            #expect((0...1).contains(fraction), "\(id): \(fraction)")
        }
    }
}
