import Darwin
import Foundation
import Testing

@testable import AgentQuota

private let sampleRateLimitsResult =
    #"{"rateLimits":{"limitId":"codex","#
    + #""primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1797122697},"#
    + #""secondary":{"usedPercent":10,"windowDurationMins":10080,"resetsAt":1797724800},"#
    + #""planType":"plus"}}"#

@Suite(.timeLimit(.minutes(1)))
struct CodexAppServerClientTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    @Test func exchangesJSONRPCWhileSkippingNotificationsAndTerminatesChild() async throws {
        let logFile = directory.file("received.log")
        let parentPIDFile = directory.file("parent.pid")
        let childPIDFile = directory.file("child.pid")
        let script = try directory.makeScript(
            "codex",
            body: """
                [ "$1 $2" = "app-server --stdio" ] || { echo "unexpected args: $*" >&2; exit 64; }
                echo $$ > "\(parentPIDFile.path)"
                sleep 30 &
                echo $! > "\(childPIDFile.path)"

                IFS= read -r line1 || exit 1
                printf '%s\\n' "$line1" >> "\(logFile.path)"
                printf '%s\\n' '{"method":"startup/notice","params":{"stage":"boot"}}'
                printf '\\n'
                printf '%s\\n' '{"id":1,"method":"server/ping","params":{}}'
                printf '%s\\n' '{"id":1,"result":{"userAgent":"stub-codex"}}'

                IFS= read -r line2 || exit 1
                printf '%s\\n' "$line2" >> "\(logFile.path)"
                IFS= read -r line3 || exit 1
                printf '%s\\n' "$line3" >> "\(logFile.path)"
                printf '%s\\n' '{"method":"remoteControl/status/changed","params":{"status":"disabled"}}'
                printf '%s\\n' '{"id":99,"result":{"unrelated":true}}'
                printf '%s\\n' '{"id":2,"result":\(sampleRateLimitsResult)}'

                sleep 30
                """,
        )
        let launchedPID = LockedValue<pid_t?>(nil)
        var client = CodexAppServerClient()
        client.didLaunch = { launchedPID.set($0) }

        let responseLine = try await client.fetchRateLimits(executableURL: script, timeout: .seconds(10))

        let parentPID = try await directory.waitForPID(in: "parent.pid")
        let childPID = try await directory.waitForPID(in: "child.pid")
        #expect(launchedPID.value == parentPID)
        #expect(try await !processExists(parentPID, waitingUpTo: .milliseconds(200)))
        #expect(try await !processExists(childPID, waitingUpTo: .milliseconds(200)))

        let receivedLines = try String(contentsOf: logFile, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        #expect(receivedLines.count == 3)
        #expect(receivedLines[0].contains(#""method":"initialize""#))
        #expect(receivedLines[0].contains(#""id":1"#))
        #expect(receivedLines[1].contains(#""method":"initialized""#))
        #expect(receivedLines[2].contains(#""method":"account/rateLimits/read""#))
        #expect(receivedLines[2].contains(#""id":2"#))

        let responseText = try #require(String(bytes: responseLine, encoding: .utf8))
        #expect(responseText.contains(#""id":2"#))
        #expect(responseText.contains(#""usedPercent":25"#))
    }

    @Test func returnsRPCErrorAndTerminatesChild() async throws {
        let parentPIDFile = directory.file("parent.pid")
        let childPIDFile = directory.file("child.pid")
        let errorPayload =
            #"{"id":2,"error":{"code":-32600,"#
            + #""message":"codex account authentication required to read rate limits"}}"#
        let script = try directory.makeScript(
            "codex",
            body: """
                echo $$ > "\(parentPIDFile.path)"
                sleep 30 &
                echo $! > "\(childPIDFile.path)"

                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"method":"remoteControl/status/changed","params":{"status":"disabled"}}'
                printf '%s\\n' '\(errorPayload)'
                sleep 30
                """,
        )

        await #expect(
            throws: CodexAppServerClientError.rpcError(
                code: -32_600,
                message: "codex account authentication required to read rate limits",
            )
        ) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(10))
        }

        let parentPID = try await directory.waitForPID(in: "parent.pid")
        let childPID = try await directory.waitForPID(in: "child.pid")
        #expect(try await !processExists(parentPID, waitingUpTo: .milliseconds(200)))
        #expect(try await !processExists(childPID, waitingUpTo: .milliseconds(200)))
    }

    @Test func returnsRPCErrorWhenInitializeFailsAndTerminatesChild() async throws {
        let parentPIDFile = directory.file("parent.pid")
        let script = try directory.makeScript(
            "codex",
            body: """
                echo $$ > "\(parentPIDFile.path)"
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"error":{"code":-32603,"message":"init failed"}}'
                sleep 30
                """,
        )

        await #expect(throws: CodexAppServerClientError.rpcError(code: -32_603, message: "init failed")) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(10))
        }

        let parentPID = try await directory.waitForPID(in: "parent.pid")
        #expect(try await !processExists(parentPID, waitingUpTo: .milliseconds(200)))
    }

    @Test func reportsMalformedJSONAndNullResultAsInvalidResponse() async throws {
        let malformedScript = try directory.makeScript(
            "codex-malformed",
            body: """
                echo $$ > "\(directory.file("malformed.pid").path)"
                IFS= read -r _ || exit 1
                printf 'not-json\\n'
                sleep 30
                """,
        )
        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: malformedScript, timeout: .seconds(10))
        }
        let malformedPID = try await directory.waitForPID(in: "malformed.pid")
        #expect(try await !processExists(malformedPID, waitingUpTo: .milliseconds(200)))

        let nullResultScript = try directory.makeScript(
            "codex-null-result",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"result":null}'
                """,
        )
        await #expect(throws: CodexAppServerClientError.invalidResponse) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: nullResultScript, timeout: .seconds(10))
        }
    }

    @Test func reportsUnexpectedEOFBrokenPipeAndLaunchFailureSafely() async throws {
        // Reads all requests then exits without answering id == 2.
        let eofScript = try directory.makeScript(
            "codex-eof",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                exit 0
                """,
        )
        await #expect(throws: CodexAppServerClientError.unexpectedEOF) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: eofScript, timeout: .seconds(10))
        }

        // Closes stdin right after initialize, then stays alive: must hit EPIPE without SIGPIPE crash.
        let brokenPipePIDFile = directory.file("broken-pipe.pid")
        let brokenPipeScript = try directory.makeScript(
            "codex-broken-pipe",
            body: """
                echo $$ > "\(brokenPipePIDFile.path)"
                IFS= read -r _ || exit 1
                exec <&-
                printf '%s\\n' '{"id":1,"result":{}}'
                sleep 30
                """,
        )
        await #expect {
            try await CodexAppServerClient().fetchRateLimits(executableURL: brokenPipeScript, timeout: .seconds(10))
        } throws: { error in
            if case CodexAppServerClientError.communicationFailed = error { true } else { false }
        }
        let brokenPipePID = try await directory.waitForPID(in: "broken-pipe.pid")
        #expect(try await !processExists(brokenPipePID, waitingUpTo: .milliseconds(200)))

        let missing = directory.file("missing-codex")
        await #expect {
            try await CodexAppServerClient().fetchRateLimits(executableURL: missing, timeout: .seconds(5))
        } throws: { error in
            if case CodexAppServerClientError.launchFailed = error { true } else { false }
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct CodexAppServerClientLifecycleTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    @Test func timeoutTerminatesChildAndGrandchildEvenWhenIgnoringSIGTERM() async throws {
        let parentPIDFile = directory.file("parent.pid")
        let childPIDFile = directory.file("child.pid")
        let script = try directory.makeScript(
            "codex",
            body: """
                trap '' TERM
                echo $$ > "\(parentPIDFile.path)"
                sh -c 'trap "" TERM; echo $$ > "\(childPIDFile.path)"; exec sleep 30' >/dev/null 2>&1 &
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                while :; do sleep 0.05; done
                """,
        )
        let start = ContinuousClock.now

        await #expect(throws: CodexAppServerClientError.timedOut) {
            try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .milliseconds(800))
        }

        #expect(ContinuousClock.now - start < .seconds(5))
        let parentPID = try await directory.waitForPID(in: "parent.pid")
        let childPID = try await directory.waitForPID(in: "child.pid")
        #expect(try await !processExists(parentPID, waitingUpTo: .milliseconds(200)))
        #expect(try await !processExists(childPID, waitingUpTo: .milliseconds(200)))
    }

    @Test func taskCancellationTerminatesChildAndGrandchild() async throws {
        let parentPIDFile = directory.file("parent.pid")
        let childPIDFile = directory.file("child.pid")
        let script = try directory.makeScript(
            "codex",
            body: """
                echo $$ > "\(parentPIDFile.path)"
                sleep 30 &
                echo $! > "\(childPIDFile.path)"
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                wait
                """,
        )

        let task = Task {
            try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(30))
        }
        let parentPID = try await directory.waitForPID(in: "parent.pid")
        let childPID = try await directory.waitForPID(in: "child.pid")
        let start = ContinuousClock.now

        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(try await !processExists(parentPID, waitingUpTo: .milliseconds(200)))
        #expect(try await !processExists(childPID, waitingUpTo: .milliseconds(200)))
    }

    @Test func preCancelledTaskDoesNotLaunchProcess() async throws {
        let script = try directory.makeScript("codex", body: "exit 0")
        let launched = LockedValue(false)
        var client = CodexAppServerClient()
        client.willLaunch = { launched.set(true) }

        let task = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await client.fetchRateLimits(executableURL: script, timeout: .seconds(5))
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!launched.value)
    }

    @Test func drainsLargeStderrWithoutDeadlocking() async throws {
        // Emit >128 KB to stderr during the handshake so the child would block unless stderr is drained.
        let script = try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                i=0
                while [ $i -lt 20 ]; do
                  head -c 8192 /dev/zero | tr '\\0' 'e' >&2
                  i=$((i + 1))
                done
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                i=0
                while [ $i -lt 20 ]; do
                  head -c 8192 /dev/zero | tr '\\0' 'e' >&2
                  i=$((i + 1))
                done
                printf '%s\\n' '{"id":2,"result":\(sampleRateLimitsResult)}'
                """,
        )

        let line = try await CodexAppServerClient().fetchRateLimits(executableURL: script, timeout: .seconds(15))

        #expect(String(bytes: line, encoding: .utf8)?.contains(#""usedPercent":25"#) == true)
    }

    @MainActor
    @Test func launchesOffTheMainThreadWhenCalledFromTheMainActor() async throws {
        let script = try directory.makeScript(
            "codex",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"result":\(sampleRateLimitsResult)}'
                """,
        )
        let launchedOnMainThread = LockedValue<Bool?>(nil)
        var client = CodexAppServerClient()
        client.willLaunch = { launchedOnMainThread.set(isOnMainThread()) }

        #expect(isOnMainThread())
        _ = try await client.fetchRateLimits(executableURL: script, timeout: .seconds(10))

        #expect(launchedOnMainThread.value == false)
    }

    @Test func handlesConcurrentRequestsCleanly() async throws {
        let successScript = try directory.makeScript(
            "codex-ok",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"result":\(sampleRateLimitsResult)}'
                """,
        )
        let errorScript = try directory.makeScript(
            "codex-err",
            body: """
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":1,"result":{}}'
                IFS= read -r _ || exit 1
                IFS= read -r _ || exit 1
                printf '%s\\n' '{"id":2,"error":{"code":-32603,"message":"temporary"}}'
                """,
        )

        await withTaskGroup(of: Bool.self) { group in
            for iteration in 0..<6 {
                let script = iteration.isMultiple(of: 2) ? successScript : errorScript
                let expectSuccess = iteration.isMultiple(of: 2)
                group.addTask {
                    do {
                        _ = try await CodexAppServerClient()
                            .fetchRateLimits(
                                executableURL: script,
                                timeout: .seconds(10),
                            )
                        return expectSuccess
                    } catch CodexAppServerClientError.rpcError(code: -32_603, message: "temporary") {
                        return !expectSuccess
                    } catch {
                        return false
                    }
                }
            }
            for await matched in group {
                #expect(matched)
            }
        }
    }
}
