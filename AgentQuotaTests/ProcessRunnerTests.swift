import Darwin
import Foundation
import Testing

@testable import AgentQuota

@Suite(.timeLimit(.minutes(1)))
struct ProcessRunnerTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func request(_ script: URL, timeout: Duration = .seconds(10)) -> ProcessRequest {
        ProcessRequest(executableURL: script, timeout: timeout)
    }

    @Test func returnsExitStatusAndBothOutputStreams() async throws {
        let script = try directory.makeScript("tool", body: "echo out; echo err >&2; exit 3")

        let output = try await ProcessRunner().run(request(script))

        #expect(output.terminationReason == .exit)
        #expect(output.terminationStatus == 3)
        #expect(!output.succeeded)
        #expect(String(bytes: output.standardOutput, encoding: .utf8) == "out\n")
        #expect(String(bytes: output.standardError, encoding: .utf8) == "err\n")
    }

    @Test func passesArgumentsAndEnvironment() async throws {
        let script = try directory.makeScript("tool", body: #"printf '%s|%s' "$1" "$AGENT_QUOTA_TEST""#)
        var request = request(script)
        request.arguments = ["first arg"]
        request.environment = ["AGENT_QUOTA_TEST": "value"]

        let output = try await ProcessRunner().run(request)

        #expect(output.succeeded)
        #expect(String(bytes: output.standardOutput, encoding: .utf8) == "first arg|value")
    }

    @Test func drainsOutputLargerThanThePipeBufferOnBothStreams() async throws {
        // Each stream gets well over the 64 KB pipe buffer, interleaved, so the child blocks unless both
        // pipes are read while it runs.
        let script = try directory.makeScript(
            "tool",
            body: """
                i=0
                while [ $i -lt 40 ]; do
                  head -c 8192 /dev/zero | tr '\\0' 'o'
                  head -c 8192 /dev/zero | tr '\\0' 'e' >&2
                  i=$((i + 1))
                done
                """,
        )

        let output = try await ProcessRunner().run(request(script, timeout: .seconds(20)))

        #expect(output.succeeded)
        #expect(output.standardOutput.count == 40 * 8192)
        #expect(output.standardError.count == 40 * 8192)
        #expect(output.standardOutput.allSatisfy { $0 == UInt8(ascii: "o") })
        #expect(output.standardError.allSatisfy { $0 == UInt8(ascii: "e") })
    }

    @Test func timeoutStopsTheProcessAndEverythingItSpawned() async throws {
        let script = try directory.makeScript(
            "tool",
            body: """
                echo $$ > "\(directory.file("parent").path)"
                sleep 30 &
                echo $! > "\(directory.file("child").path)"
                wait
                """,
        )
        let start = ContinuousClock.now

        // Long enough for the script to record its process IDs even on a loaded machine.
        await #expect(throws: ProcessRunnerError.timedOut) {
            try await ProcessRunner().run(request(script, timeout: .seconds(2)))
        }

        #expect(ContinuousClock.now - start < .seconds(5))
        let parent = try await directory.waitForPID(in: "parent")
        let child = try await directory.waitForPID(in: "child")
        #expect(try await !processExists(parent))
        #expect(try await !processExists(child))
    }

    @Test func timeoutKillsAProcessThatIgnoresTermination() async throws {
        let script = try directory.makeScript(
            "tool",
            body: """
                trap '' TERM
                echo $$ > "\(directory.file("parent").path)"
                while :; do sleep 0.05; done
                """,
        )

        // Long enough for the script to ignore SIGTERM before the timeout sends it.
        let runRequest = request(script, timeout: .seconds(2))
        let run = Task { try await ProcessRunner().run(runRequest) }
        let parent = try await directory.waitForPID(in: "parent")

        // Checked before awaiting the run, which would never return if the process survived.
        #expect(try await !processExists(parent, waitingUpTo: .seconds(5)))
        await #expect(throws: ProcessRunnerError.timedOut) {
            try await run.value
        }
    }

    @Test func timeoutKillsASpawnedProcessThatIgnoresTerminationAndClosedItsOutput() async throws {
        // Once the shell dies and the child has let go of the pipes, the output is complete although
        // the child still runs.
        let script = try directory.makeScript(
            "tool",
            body: """
                sh -c 'trap "" TERM; echo $$ > "\(directory.file("child").path)"; exec sleep 30' >/dev/null 2>&1 &
                echo $$ > "\(directory.file("parent").path)"
                sleep 30
                """,
        )

        await #expect(throws: ProcessRunnerError.timedOut) {
            try await ProcessRunner().run(request(script, timeout: .seconds(2)))
        }

        // Gone by the time the run returns, not only after the grace period.
        let child = try await directory.waitForPID(in: "child")
        #expect(try await !processExists(child, waitingUpTo: .milliseconds(200)))
    }

    @Test func timeoutAsksTheProcessToTerminateBeforeKillingIt() async throws {
        let marker = directory.file("terminated").path
        let script = try directory.makeScript(
            "tool",
            body: """
                trap 'echo terminated > "\(marker)"; exit 0' TERM
                sleep 30 &
                wait
                """,
        )

        await #expect(throws: ProcessRunnerError.timedOut) {
            try await ProcessRunner().run(request(script, timeout: .seconds(1)))
        }

        #expect(FileManager.default.fileExists(atPath: marker))
    }

    @Test func timeoutReturnsEvenIfADetachedProcessKeepsTheOutputOpen() async throws {
        // A daemon in its own session is out of the group's reach and holds stdout until it exits.
        let daemonPIDFile = directory.file("daemon").path
        let script = try directory.makeScript(
            "tool",
            body: """
                exec /usr/bin/perl -MPOSIX -e '
                  if (fork() == 0) {
                    POSIX::setsid();
                    open(my $f, ">", "\(daemonPIDFile)"); print $f $$; close $f;
                    sleep 20; exit 0;
                  }
                  sleep 60;'
                """,
        )
        let start = ContinuousClock.now

        await #expect(throws: ProcessRunnerError.timedOut) {
            try await ProcessRunner().run(request(script, timeout: .seconds(2)))
        }

        #expect(ContinuousClock.now - start < .seconds(5))
        let daemon = try await directory.waitForPID(in: "daemon")
        kill(daemon, SIGKILL)
    }

    @Test func cancellationStopsTheProcessAndEverythingItSpawned() async throws {
        let script = try directory.makeScript(
            "tool",
            body: """
                sleep 30 &
                echo $! > "\(directory.file("child").path)"
                echo $$ > "\(directory.file("parent").path)"
                wait
                """,
        )
        let runRequest = request(script, timeout: .seconds(30))
        let run = Task { try await ProcessRunner().run(runRequest) }
        let parent = try await directory.waitForPID(in: "parent")
        let child = try await directory.waitForPID(in: "child")
        let start = ContinuousClock.now

        run.cancel()

        await #expect(throws: CancellationError.self) {
            try await run.value
        }
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(try await !processExists(parent))
        #expect(try await !processExists(child))
    }

    @Test func cancellationBeforeLaunchDoesNotStartTheProcess() async throws {
        let script = try directory.makeScript("tool", body: "exit 0")
        let runRequest = request(script)
        let launched = LockedValue(false)
        let runner = ProcessRunner { launched.set(true) }
        let run = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await runner.run(runRequest)
        }
        run.cancel()

        await #expect(throws: CancellationError.self) {
            try await run.value
        }
        #expect(!launched.value)
    }

    @Test func reportsLaunchFailure() async throws {
        let missing = directory.file("missing")

        await #expect {
            try await ProcessRunner().run(request(missing))
        } throws: { error in
            if case ProcessRunnerError.launchFailed = error { true } else { false }
        }
    }

    @MainActor
    @Test func launchesOffTheMainThreadWhenCalledFromTheMainActor() async throws {
        let script = try directory.makeScript("tool", body: "exit 0")
        let launchedOnMainThread = LockedValue<Bool?>(nil)
        let runner = ProcessRunner { launchedOnMainThread.set(isOnMainThread()) }

        #expect(isOnMainThread())
        let output = try await runner.run(request(script))

        #expect(output.succeeded)
        #expect(launchedOnMainThread.value == false)
    }
}
