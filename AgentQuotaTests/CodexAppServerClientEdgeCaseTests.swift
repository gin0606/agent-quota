import Darwin
import Foundation
import Testing

@testable import AgentQuota

@Suite(.timeLimit(.minutes(1)))
struct CodexAppServerClientEdgeCaseTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    @Test func reassemblesSplitChunksAndTrailingLineWithoutNewline() async throws {
        let script = try directory.makeScript(
            "codex-chunked",
            body: """
                IFS= read -r _ || exit 1
                printf '{"id":1,'
                sleep 0.05
                printf '"result":{}}\\n'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '{"id":2,"result":{"rateLimits":'
                sleep 0.05
                printf '{"primary":{"usedPercent":15,"windowDurationMins":300}}}}'
                """,
        )

        let line = try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(10))

        let text = try #require(String(bytes: line, encoding: .utf8))
        #expect(text.contains(#""usedPercent":15"#))
    }

    @Test func rejectsLineExceedingMaxLineBytesAndTerminatesChild() async throws {
        let pidFile = directory.file("oversize.pid")
        let script = try directory.makeScript(
            "codex-oversize",
            body: """
                echo $$ > "\(pidFile.path)"
                IFS= read -r _ || exit 1
                printf '{"id":1,"result":{"padding":"%080d"}}\\n' 0
                sleep 30
                """,
        )
        var client = CodexAppServerClient()
        client.maxLineBytes = 64

        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await client.fetchRateLimits(executableURL: script, timeout: .seconds(10))
        }

        let pid = try await directory.waitForPID(in: "oversize.pid")
        #expect(try await !processExists(pid, waitingUpTo: .milliseconds(200)))
    }

    @Test func failsPromptlyOnNullIDRPCErrorAndMissingIDPayload() async throws {
        let nullIDErrorScript = try directory.makeScript(
            "codex-null-id-error",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":null,"error":{"code":-32700,"message":"parse error"}}'
                sleep 30
                """,
        )
        let start = ContinuousClock.now
        await #expect(throws: CodexAppServerClientError.rpcError(code: -32_700, message: "parse error")) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: nullIDErrorScript, timeout: .seconds(10))
        }
        #expect(ContinuousClock.now - start < .seconds(5))

        let missingIDScript = try directory.makeScript(
            "codex-missing-id",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"result":{}}'
                sleep 30
                """,
        )
        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: missingIDScript, timeout: .seconds(10))
        }
    }

    @Test func closesStdinImmediatelyOnCompletionSoEOFDrivenChildExitsWithoutSIGKILL() async throws {
        let markerFile = directory.file("stdin-eof.marker")
        let pidFile = directory.file("eof-child.pid")
        let script = try directory.makeScript(
            "codex-eof-shutdown",
            body: """
                trap '' TERM
                echo $$ > "\(pidFile.path)"
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10}}}}'
                while IFS= read -r _; do :; done
                echo eof > "\(markerFile.path)"
                exit 0
                """,
        )

        _ = try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(10))

        #expect(FileManager.default.fileExists(atPath: markerFile.path))
        let pid = try await directory.waitForPID(in: "eof-child.pid")
        #expect(try await !processExists(pid, waitingUpTo: .milliseconds(200)))
    }

    @Test func rejectsUnterminatedOversizedStreamPromptlyWithoutWaitingForTimeout() async throws {
        let pidFile = directory.file("unterminated.pid")
        let script = try directory.makeScript(
            "codex-unterminated",
            body: """
                echo $$ > "\(pidFile.path)"
                IFS= read -r _ || exit 1
                printf '%080d' 0
                sleep 30
                """,
        )
        var client = CodexAppServerClient()
        client.maxLineBytes = 64
        let start = ContinuousClock.now

        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await client.fetchRateLimits(executableURL: script, timeout: .seconds(10))
        }

        #expect(ContinuousClock.now - start < .seconds(5))
        let pid = try await directory.waitForPID(in: "unterminated.pid")
        #expect(try await !processExists(pid, waitingUpTo: .milliseconds(200)))
    }

    @Test func reportsTimedOutRatherThanInvalidResponseWhenTimeoutInterruptsPartialOutput() async throws {
        let pidFile = directory.file("partial-timeout.pid")
        let partialMarker = directory.file("partial-emitted.marker")
        let script = try directory.makeScript(
            "codex-partial-timeout",
            body: """
                trap '' TERM
                echo $$ > "\(pidFile.path)"
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '{"id":2,"partial":'
                echo partial > "\(partialMarker.path)"
                while IFS= read -r _; do :; done
                exit 0
                """,
        )

        await #expect(throws: CodexAppServerClientError.timedOut) {
            try await CodexAppServerClient()
                .fetchRateLimits(
                    executableURL: script,
                    timeout: .seconds(1),
                )
        }

        #expect(FileManager.default.fileExists(atPath: partialMarker.path))
        let pid = try await directory.waitForPID(in: "partial-timeout.pid")
        #expect(try await !processExists(pid, waitingUpTo: .milliseconds(200)))
    }

    @Test func enforcesExactMaxLineBytesBoundaryForTerminatedAndUnterminatedLines() async throws {
        let payload = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10}}}}"#
        let exactLimit = payload.utf8.count
        let terminatedScript = try directory.makeScript(
            "codex-exact-terminated",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '\(payload)'
                """,
        )
        let unterminatedScript = try directory.makeScript(
            "codex-exact-unterminated",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s' '\(payload)'
                """,
        )

        var exactClient = CodexAppServerClient()
        exactClient.maxLineBytes = exactLimit
        let terminatedLine = try await exactClient.fetchRateLimits(
            executableURL: terminatedScript,
            timeout: .seconds(10),
        )
        #expect(String(bytes: terminatedLine, encoding: .utf8) == payload)
        let unterminatedLine = try await exactClient.fetchRateLimits(
            executableURL: unterminatedScript,
            timeout: .seconds(10),
        )
        #expect(String(bytes: unterminatedLine, encoding: .utf8) == payload)

        var oneShortClient = CodexAppServerClient()
        oneShortClient.maxLineBytes = exactLimit - 1
        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await oneShortClient.fetchRateLimits(executableURL: terminatedScript, timeout: .seconds(10))
        }
        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await oneShortClient.fetchRateLimits(executableURL: unterminatedScript, timeout: .seconds(10))
        }
    }

    @Test func resolveOutcomePreservesProtocolResultsOnLateTimeoutAndPrioritizesCancellation() throws {
        let payload = Data(#"{"id":2,"result":{}}"#.utf8)
        let authError = CodexAppServerClientError.rpcError(code: -32_600, message: "auth required")

        #expect(try CodexAppServerClient.resolveOutcome(.success(payload), stopReason: .timedOut) == payload)
        #expect(throws: authError) {
            try CodexAppServerClient.resolveOutcome(.failure(authError), stopReason: .timedOut)
        }
        #expect(throws: CodexAppServerClientError.invalidResponse) {
            try CodexAppServerClient.resolveOutcome(.failure(.invalidResponse), stopReason: .timedOut)
        }
        #expect(throws: CodexAppServerClientError.timedOut) {
            try CodexAppServerClient.resolveOutcome(.failure(.unexpectedEOF), stopReason: .timedOut)
        }
        #expect(throws: CodexAppServerClientError.timedOut) {
            try CodexAppServerClient.resolveOutcome(
                .failure(.communicationFailed("stdin closed")),
                stopReason: .timedOut,
            )
        }
        #expect(throws: CancellationError.self) {
            try CodexAppServerClient.resolveOutcome(.success(payload), stopReason: .cancelled)
        }
        #expect(throws: CancellationError.self) {
            try CodexAppServerClient.resolveOutcome(.failure(authError), stopReason: .cancelled)
        }
    }
}
