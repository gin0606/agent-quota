import Darwin
import Foundation
import Testing

@testable import AgentQuota

private struct WrapperRunResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

/// Runs `/bin/sh -c <command>` feeding `stdin` to the command and capturing stdout, stderr, and exit status.
private func runWrapperCommand(
    _ command: String,
    stdin: String,
    tmpDir: String? = nil,
    pathOverride: String? = nil,
) throws -> WrapperRunResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    if tmpDir != nil || pathOverride != nil {
        var env = ProcessInfo.processInfo.environment
        if let tmpDir {
            env["TMPDIR"] = tmpDir
        }
        if let pathOverride {
            env["PATH"] = pathOverride
        }
        process.environment = env
    }

    let inputPipe = Pipe()
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardInput = inputPipe
    process.standardOutput = outputPipe
    process.standardError = errorPipe

    try process.run()
    try inputPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
    try inputPipe.fileHandleForWriting.close()

    let stdoutData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    let stderrData = errorPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    return WrapperRunResult(
        exitCode: process.terminationStatus,
        stdout: String(bytes: stdoutData, encoding: .utf8) ?? "",
        stderr: String(bytes: stderrData, encoding: .utf8) ?? "",
    )
}

@Suite(.timeLimit(.minutes(1)))
struct ClaudeStatusLineWrapperTests {
    private let tempDir: TemporaryDirectory
    private let claudeDir: URL
    private let supportDir: URL
    private let isolatedTmpDir: URL

    init() throws {
        tempDir = try TemporaryDirectory()
        claudeDir = tempDir.url.appendingPathComponent(".claude", isDirectory: true)
        supportDir =
            tempDir.url
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Agent Quota", isDirectory: true)
        isolatedTmpDir = tempDir.url.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedTmpDir, withIntermediateDirectories: true)
    }

    private func installWithExistingScript(body: String) async throws -> (ClaudeStatusLineInstaller, String) {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let existingScript = try tempDir.makeScript("existing-statusline.sh", body: body)
        let installer = ClaudeStatusLineInstaller(claudeDirectoryURL: claudeDir, supportDirectoryURL: supportDir)
        let initialSettings = #"{"statusLine":{"type":"command","command":"\#(existingScript.path)"}}"#
        try Data(initialSettings.utf8).write(to: installer.settingsFileURL)
        _ = try await installer.install()
        let settings = try jsonObject(at: installer.settingsFileURL)
        let command = try #require((settings["statusLine"] as? [String: Any])?["command"] as? String)
        return (installer, command)
    }

    @Test func worksWithNoPreviousStatusLineAndCleansUpTempFiles() async throws {
        let installer = ClaudeStatusLineInstaller(claudeDirectoryURL: claudeDir, supportDirectoryURL: supportDir)
        _ = try await installer.install()
        let settings = try jsonObject(at: installer.settingsFileURL)
        let command = try #require((settings["statusLine"] as? [String: Any])?["command"] as? String)

        let payload = #"{"rate_limits":{"five_hour":{"used_percentage":12.5,"resets_at":1797122697}}}"#
        let run = try runWrapperCommand(command, stdin: payload, tmpDir: isolatedTmpDir.path)

        #expect(run.exitCode == 0)
        #expect(run.stdout.isEmpty)
        #expect(run.stderr.isEmpty)
        #expect(try posixPermissions(at: installer.rateLimitsFileURL) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)
    }

    @Test func cachesRateLimitsWith0600PermissionsAndPassesThroughExistingStatusLine() async throws {
        let (installer, command) = try await installWithExistingScript(
            body: """
                input=$(cat)
                model=$(printf '%s' "$input" | /usr/bin/jq -r '.model.display_name // "unknown"')
                printf 'model=%s\\n' "$model"
                printf 'diag-stderr\\n' >&2
                exit 7
                """
        )

        let payload = """
            {
              "model": {"display_name": "Opus"},
              "rate_limits": {
                "five_hour": {"used_percentage": 23.5, "resets_at": 1797122697},
                "seven_day": {"used_percentage": 41.0, "resets_at": "2026-12-20T00:00:00Z"},
                "extra_field": "ignored"
              }
            }
            """
        let run = try runWrapperCommand(command, stdin: payload, tmpDir: isolatedTmpDir.path)

        #expect(run.exitCode == 7)
        #expect(run.stdout == "model=Opus\n")
        #expect(run.stderr == "diag-stderr\n")
        #expect(try posixPermissions(at: installer.rateLimitsFileURL) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)

        let cached = try jsonObject(at: installer.rateLimitsFileURL)
        #expect(cached["schema_version"] as? Int == 1)
        #expect(cached["recorded_at"] is String)

        let provider = ClaudeQuotaProvider(installer: installer)
        guard case .success(let snapshot) = await provider.fetchQuota() else {
            Issue.record("Expected snapshot from real wrapper cache")
            return
        }
        #expect(snapshot.agentID == .claude)
        #expect(snapshot.groups[0].buckets.map(\.remainingPercent) == [77, 59])

        let supportFiles = try FileManager.default.contentsOfDirectory(atPath: supportDir.path).sorted()
        #expect(
            supportFiles == [
                "claude-rate-limits.json",
                "claude-statusline-state.json",
                "claude-statusline-wrapper.sh",
            ]
        )
    }

    @Test func preservesPriorCacheOnNullEmptyOrIncompleteInputAndForwardsOutput() async throws {
        let (installer, command) = try await installWithExistingScript(
            body: """
                input=$(cat)
                model=$(printf '%s' "$input" | /usr/bin/jq -r '.model.display_name // "none"' 2>/dev/null) || model=none
                printf 'model=%s' "$model"
                """
        )

        let initial = #"{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":30}}}"#
        let first = try runWrapperCommand(command, stdin: initial, tmpDir: isolatedTmpDir.path)
        #expect(first.exitCode == 0)
        #expect(first.stdout == "model=Opus")
        let cachedBytes = try Data(contentsOf: installer.rateLimitsFileURL)

        let cases: [(input: String, expectedStdout: String)] = [
            (#"{"model":{"display_name":"Sonnet"},"rate_limits":null}"#, "model=Sonnet"),
            (#"{"model":{"display_name":"Haiku"},"rate_limits":{"five_hour":null,"seven_day":null}}"#, "model=Haiku"),
            (#"{"model":{"display_name":"EmptyWindow"},"rate_limits":{"five_hour":{}}}"#, "model=EmptyWindow"),
            ("", "model="),
            ("   \n\t ", "model="),
        ]
        for item in cases {
            let run = try runWrapperCommand(command, stdin: item.input, tmpDir: isolatedTmpDir.path)
            #expect(run.exitCode == 0)
            #expect(run.stdout == item.expectedStdout)
            #expect(run.stderr.isEmpty)
            #expect(try Data(contentsOf: installer.rateLimitsFileURL) == cachedBytes)
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)
        let supportFiles = try FileManager.default.contentsOfDirectory(atPath: supportDir.path).sorted()
        #expect(
            supportFiles == [
                "claude-rate-limits.json",
                "claude-statusline-state.json",
                "claude-statusline-wrapper.sh",
            ]
        )
    }

    @Test func isolatesUnwritableCacheTmpDirFallbackAndFailingMktemp() async throws {
        let (installer, command) = try await installWithExistingScript(
            body: """
                input=$(cat)
                model=$(printf '%s' "$input" | /usr/bin/jq -r '.model.display_name // "none"')
                printf 'ok:%s' "$model"
                """
        )
        let stdin = #"{"model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":50}}}"#

        // (a) Invalid TMPDIR and TMPDIR="/" fall back to /tmp and still update cache cleanly.
        for badTmpDir in ["/nonexistent/agent-quota-tmpdir", "/"] {
            try? FileManager.default.removeItem(at: installer.rateLimitsFileURL)
            let fallbackRun = try runWrapperCommand(command, stdin: stdin, tmpDir: badTmpDir)
            #expect(fallbackRun.exitCode == 0)
            #expect(fallbackRun.stdout == "ok:Opus")
            #expect(fallbackRun.stderr.isEmpty)
            #expect(FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
        }

        // (b) When mktemp itself fails, unconsumed stdin passes directly to prev_cmd.
        try FileManager.default.removeItem(at: installer.rateLimitsFileURL)
        let fakeBinDir = tempDir.url.appendingPathComponent("fake-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBinDir, withIntermediateDirectories: true)
        let fakeMktemp = fakeBinDir.appendingPathComponent("mktemp")
        try "#!/bin/sh\nexit 1\n".write(to: fakeMktemp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeMktemp.path)
        let noMktempRun = try runWrapperCommand(
            command,
            stdin: stdin,
            tmpDir: isolatedTmpDir.path,
            pathOverride: "\(fakeBinDir.path):/usr/bin:/bin",
        )
        #expect(noMktempRun.exitCode == 0)
        #expect(noMktempRun.stdout == "ok:Opus")
        #expect(noMktempRun.stderr.isEmpty)

        // (c) Unwritable supportDir swallows cache write failure while prev_cmd succeeds and tmp_in cleans up.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: supportDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: supportDir.path)
        }
        let readOnlyRun = try runWrapperCommand(command, stdin: stdin, tmpDir: isolatedTmpDir.path)
        #expect(readOnlyRun.exitCode == 0)
        #expect(readOnlyRun.stdout == "ok:Opus")
        #expect(readOnlyRun.stderr.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)
    }

    @Test func supportsSingleQuoteInPathAndGuardsAgainstDirectAndIndirectRecursion() async throws {
        let quotedSupportDir = tempDir.url.appendingPathComponent("O'Brien Support", isDirectory: true)
        let installer = ClaudeStatusLineInstaller(claudeDirectoryURL: claudeDir, supportDirectoryURL: quotedSupportDir)
        _ = try await installer.install()
        let settings = try jsonObject(at: installer.settingsFileURL)
        let command = try #require((settings["statusLine"] as? [String: Any])?["command"] as? String)
        let encodedSelf = try encodeJSONString(installer.wrapperCommand)

        // Direct self-reference (both quoted command and raw path): direct guard skips exec (2 mktemp calls, not 4).
        let (countingBinDir, countLog) = try makeCountingMktempBin(in: tempDir)

        for selfRef in [installer.wrapperCommand, installer.wrapperScriptURL.path] {
            try? FileManager.default.removeItem(at: countLog)
            try writeSelfReferencingState(installer: installer, encodedSelf: encodedSelf, previousCommand: selfRef)
            let directRun = try runWrapperCommand(
                command,
                stdin: #"{"rate_limits":{"seven_day":{"used_percentage":15}}}"#,
                tmpDir: isolatedTmpDir.path,
                pathOverride: "\(countingBinDir.path):/usr/bin:/bin",
            )
            #expect(directRun.exitCode == 0)
            #expect(directRun.stdout.isEmpty)
            #expect(directRun.stderr.isEmpty)
            let mktempCalls = try String(contentsOf: countLog, encoding: .utf8).split(whereSeparator: \.isNewline).count
            #expect(mktempCalls == 2)
        }

        // Indirect recursion: previous command invokes our wrapper through /bin/sh -c.
        let indirectWrapper = try tempDir.makeScript(
            "indirect.sh",
            body: """
                printf 'indirect-ran\\n'
                /bin/sh -c \(ClaudeStatusLineInstaller.posixSingleQuoted(command))
                """,
        )
        try writeSelfReferencingState(
            installer: installer,
            encodedSelf: encodedSelf,
            previousCommand: indirectWrapper.path,
        )
        let indirectRun = try runWrapperCommand(
            command,
            stdin: #"{"rate_limits":{"seven_day":{"used_percentage":15}}}"#,
            tmpDir: isolatedTmpDir.path,
        )
        #expect(indirectRun.exitCode == 0)
        #expect(indirectRun.stdout == "indirect-ran\n")
        #expect(indirectRun.stderr.isEmpty)
        #expect(FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
    }

    @Test func terminatesPromptlyOnSigtermDuringStdinAndPreviousCommandWithoutLeakingTempFiles() async throws {
        let markerFile = tempDir.file("prev-ran")
        let (installer, _) = try await installWithExistingScript(
            body: "touch \(markerFile.path); exec sleep 30"
        )

        // (a) SIGTERM while reading stdin prevents prev_cmd from running and cleans tmp_in.
        let catProcess = launchWrapper(installer.wrapperScriptURL, tmpDir: isolatedTmpDir.path)
        try await waitUntil("wrapper creates tmp_in") {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path)) ?? []
            return !files.isEmpty
        }
        kill(catProcess.process.processIdentifier, SIGTERM)
        try? catProcess.inputPipe.fileHandleForWriting.close()
        catProcess.process.waitUntilExit()
        #expect(catProcess.process.terminationStatus == 143)
        #expect(!FileManager.default.fileExists(atPath: markerFile.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)

        // (b) SIGTERM after exec into prev_cmd stops prev_cmd immediately without waiting 30s.
        let execProcess = launchWrapper(installer.wrapperScriptURL, tmpDir: isolatedTmpDir.path)
        try execProcess.inputPipe.fileHandleForWriting.write(contentsOf: Data(#"{}"#.utf8))
        try execProcess.inputPipe.fileHandleForWriting.close()
        try await waitUntil("prev_cmd starts") {
            FileManager.default.fileExists(atPath: markerFile.path)
        }
        let start = ContinuousClock.now
        kill(execProcess.process.processIdentifier, SIGTERM)
        execProcess.process.waitUntilExit()
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty)
    }
}

private func launchWrapper(_ scriptURL: URL, tmpDir: String) -> (process: Process, inputPipe: Pipe) {
    let process = Process()
    process.executableURL = scriptURL
    var env = ProcessInfo.processInfo.environment
    env["TMPDIR"] = tmpDir
    process.environment = env
    let inputPipe = Pipe()
    process.standardInput = inputPipe
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try? process.run()
    return (process, inputPipe)
}

private func encodeJSONString(_ value: String) throws -> String {
    try #require(String(bytes: try JSONEncoder().encode(value), encoding: .utf8))
}

private func makeCountingMktempBin(in tempDir: TemporaryDirectory) throws -> (binDir: URL, logFile: URL) {
    let binDir = tempDir.url.appendingPathComponent("counting-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let logFile = tempDir.file("mktemp-calls.log")
    let shim = binDir.appendingPathComponent("mktemp")
    try "#!/bin/sh\necho x >> '\(logFile.path)'\nexec /usr/bin/mktemp \"$@\"\n"
        .write(to: shim, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
    return (binDir, logFile)
}

private func writeSelfReferencingState(
    installer: ClaudeStatusLineInstaller,
    encodedSelf: String,
    previousCommand: String,
) throws {
    let stateJSON = """
        {
          "schema_version": 1,
          "installed_at": "2026-12-14T00:00:00Z",
          "wrapper_command": \(encodedSelf),
          "previous_status_line": {"type": "command", "command": \(try encodeJSONString(previousCommand))}
        }
        """
    try Data(stateJSON.utf8).write(to: installer.stateFileURL)
}
