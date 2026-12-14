import Foundation
import Testing

@testable import AgentQuota

let codexTestFetchedAt = Date(timeIntervalSince1970: 2_000_000_000)

func codexExtractSnapshot(_ result: ProviderFetchResult) throws -> AgentQuotaSnapshot {
    guard case .success(let snapshot) = result else {
        throw TestFailure("Expected a snapshot, got \(result)")
    }
    return snapshot
}

func codexIsUnavailable(_ result: ProviderFetchResult) -> Bool {
    if case .failure(.unavailable) = result { true } else { false }
}

@Suite(.timeLimit(.minutes(1)))
struct CodexQuotaProviderTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func provider(
        client: CodexAppServerClient = CodexAppServerClient(),
        timeout: Duration = .seconds(10),
    ) -> CodexQuotaProvider {
        let locator = ExecutableLocator(
            configuration: .init(
                environment: ["PATH": "/usr/bin:/bin", "HOME": directory.path],
                standardDirectories: [directory.path],
            )
        )
        return CodexQuotaProvider(
            locator: locator,
            client: client,
            clock: CodexFixedClock(now: codexTestFetchedAt),
            timeout: timeout,
        )
    }

    @Test func reportsMissingCLIAsNotInstalled() async {
        #expect(await provider().fetchQuota() == .failure(.notInstalled))
    }

    @Test func usesCustomExecutablePathOverDiscoveredBinary() async throws {
        try directory.makeScript("codex", body: "exit 1")
        let customDir = try TemporaryDirectory()
        let reply = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300}}}}"#
        let customBinary = try customDir.makeScript(
            "custom-codex",
            body: """
                [ "$1 $2" = "app-server --stdio" ] || exit 64
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '\(reply)'
                """,
        )

        let result = await provider().fetchQuota(executablePath: customBinary.path)

        let snapshot = try codexExtractSnapshot(result)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 88)
    }

    @Test func reportsInvalidCustomExecutablePathSeparatelyFromNotInstalled() async throws {
        try directory.makeScript("codex", body: "exit 0")
        let missingPath = directory.file("does-not-exist").path

        let result = await provider().fetchQuota(executablePath: missingPath)

        #expect(result == .failure(.configuredExecutableNotFound(path: missingPath)))
    }

    @Test func fetchesAndNormalizesQuotaFromCodexStub() async throws {
        let payload =
            #"{"rateLimits":{"limitId":"codex","#
            + #""primary":{"usedPercent":22,"windowDurationMins":300,"resetsAt":1797122697},"#
            + #""secondary":{"usedPercent":45,"windowDurationMins":10080,"resetsAt":1797724800},"#
            + #""planType":"pro"}}"#
        try directory.makeScript(
            "codex",
            body: """
                [ "$1 $2" = "app-server --stdio" ] || exit 64
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"method":"remoteControl/status/changed","params":{"status":"disabled"}}'
                printf '%s\\n' '{"id":2,"result":\(payload)}'
                """,
        )

        let result = await provider().fetchQuota()

        let snapshot = try codexExtractSnapshot(result)
        #expect(snapshot.agentID == .codex)
        #expect(snapshot.updatedAt == codexTestFetchedAt)
        #expect(snapshot.groups.count == 1)
        #expect(snapshot.groups[0].title == nil)
        #expect(snapshot.groups[0].buckets.map(\.remainingPercent) == [78, 55])
    }

    @Test func reportsUnauthenticatedRPCErrorAsNotAuthenticated() async throws {
        let errorPayload =
            #"{"id":2,"error":{"code":-32600,"#
            + #""message":"codex account authentication required to read rate limits"}}"#
        try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '\(errorPayload)'
                """,
        )

        #expect(await provider().fetchQuota() == .failure(.notAuthenticated))
    }

    @Test func reportsEmptyWindowsAsNotAuthenticated() async throws {
        try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}'
                """,
        )

        #expect(await provider().fetchQuota() == .failure(.notAuthenticated))
    }

    @Test func reportsUnknownRPCErrorTimeoutAndMalformedOutputAsUnavailable() async throws {
        try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"error":{"code":-32603,"message":"backend overloaded"}}'
                """,
        )
        #expect(codexIsUnavailable(await provider().fetchQuota()))

        try directory.makeScript("codex", body: "sleep 30")
        let timeoutResult = await provider(timeout: .milliseconds(300)).fetchQuota()
        #expect(timeoutResult == .failure(.unavailable(reason: "codex did not respond in time")))

        try directory.makeScript("codex", body: "echo 'not-json'")
        #expect(codexIsUnavailable(await provider().fetchQuota()))
    }

    @MainActor
    @Test func fetchesOffTheMainThreadWhenCalledFromTheMainActor() async throws {
        let reply = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":300}}}}"#
        try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '\(reply)'
                """,
        )
        let launchedOnMainThread = LockedValue<Bool?>(nil)
        var client = CodexAppServerClient()
        client.willLaunch = { launchedOnMainThread.set(isOnMainThread()) }
        let codexProvider = provider(client: client)

        #expect(isOnMainThread())
        let snapshot = try codexExtractSnapshot(await codexProvider.fetchQuota())

        #expect(launchedOnMainThread.value == false)
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 90)
    }

    @Test func launchesEnvRuntimeWrapperUnderMinimalFinderPath() async throws {
        // Simulates `npm i -g @openai/codex` (`#!/usr/bin/env node`) when the app inherits Finder's minimal PATH.
        let reply = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":15,"windowDurationMins":300}}}}"#
        try directory.makeScript(
            "fake-node",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '\(reply)'
                """,
        )
        let codexURL = directory.file("codex")
        try "#!/usr/bin/env fake-node\n".write(to: codexURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codexURL.path)

        var codexProvider = provider()
        codexProvider.environment = ["PATH": "/usr/bin:/bin"]

        let snapshot = try codexExtractSnapshot(await codexProvider.fetchQuota())
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 85)
    }

    @Test func launchesSymlinkedEnvWrapperWhoseRuntimeLivesAtResolvedTargetDirectory() async throws {
        let targetDir = directory.url.appendingPathComponent("real-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let reply = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":25,"windowDurationMins":300}}}}"#
        let runtimeURL = targetDir.appendingPathComponent("fake-symlink-node")
        try
            ("""
        #!/bin/sh
        [ "$CODEX_HOME" = "/custom/codex" ] || exit 65
        IFS= read -r _ || exit 1
        printf '%s\\n' '{"id":1,"result":{}}'
        IFS= read -r _ || exit 1
        IFS= read -r _ || exit 1
        printf '%s\\n' '\(reply)'
        """)
        .write(to: runtimeURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runtimeURL.path)

        let targetCodex = targetDir.appendingPathComponent("codex-real")
        try "#!/usr/bin/env fake-symlink-node\n".write(to: targetCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetCodex.path)

        let symlinkCodex = directory.file("codex")
        try FileManager.default.createSymbolicLink(at: symlinkCodex, withDestinationURL: targetCodex)

        var codexProvider = provider()
        codexProvider.environment = ["PATH": "/usr/bin:/bin", "CODEX_HOME": "/custom/codex"]

        let snapshot = try codexExtractSnapshot(await codexProvider.fetchQuota())
        #expect(snapshot.groups[0].buckets[0].remainingPercent == 75)
    }

    @Test func childEnvironmentPreservesUserPathOrderAndOtherVariablesWhileAppendingFallbacks() throws {
        let targetDir = directory.url.appendingPathComponent("target-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let realBinary = targetDir.appendingPathComponent("codex")
        try Data().write(to: realBinary)
        let symlinkBinary = directory.file("codex")
        try FileManager.default.createSymbolicLink(at: symlinkBinary, withDestinationURL: realBinary)

        let fakeHome = directory.url.appendingPathComponent("home", isDirectory: true).path
        let env = CodexQuotaProvider.childEnvironment(
            for: symlinkBinary,
            base: [
                "PATH": "/custom/first::/usr/bin:/bin",
                "HOME": fakeHome,
                "CODEX_HOME": "/custom/codex",
            ],
        )

        #expect(env["HOME"] == fakeHome)
        #expect(env["CODEX_HOME"] == "/custom/codex")
        let entries = try #require(env["PATH"])
            .split(separator: ":", omittingEmptySubsequences: false)
            .map(String.init)
        let resolvedTargetDir = symlinkBinary.resolvingSymlinksInPath().deletingLastPathComponent().path
        #expect(!entries.contains(""))
        #expect(entries.starts(with: ["/custom/first", "/usr/bin", "/bin", directory.path, resolvedTargetDir]))
        let fallbacks = entries.dropFirst(5)
        #expect(fallbacks.contains("\(fakeHome)/.local/bin"))
        #expect(fallbacks.contains("/opt/homebrew/bin"))
        #expect(Set(entries).count == entries.count)
    }
}

private struct CodexFixedClock: WallClock {
    let now: Date

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
