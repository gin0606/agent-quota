import Foundation
import Testing

@testable import AgentQuota

func posixPermissions(at url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attrs[.posixPermissions] as? Int) & 0o777
}

func jsonObject(at url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite(.timeLimit(.minutes(1)))
struct ClaudeStatusLineInstallerTests {
    private let tempDir: TemporaryDirectory
    private let claudeDir: URL
    private let supportDir: URL

    init() throws {
        tempDir = try TemporaryDirectory()
        claudeDir = tempDir.url.appendingPathComponent(".claude", isDirectory: true)
        // Include spaces to exercise POSIX quoting on realistic Application Support paths.
        supportDir =
            tempDir.url
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Agent Quota", isDirectory: true)
    }

    private func makeInstaller(
        claudeDirectoryURL: URL? = nil,
        supportDirectoryURL: URL? = nil,
    ) -> ClaudeStatusLineInstaller {
        ClaudeStatusLineInstaller(
            claudeDirectoryURL: claudeDirectoryURL ?? claudeDir,
            supportDirectoryURL: supportDirectoryURL ?? supportDir,
            clock: ManualClock(),
        )
    }

    @Test func installsIntoMissingSettingsFileAndRestoresOnUninstall() async throws {
        let installer = makeInstaller()
        #expect(await installer.status() == .notInstalled)

        let installedStatus = try await installer.install()

        #expect(installedStatus == .installed(wrapsExistingCommand: false))
        #expect(await installer.status() == .installed(wrapsExistingCommand: false))
        #expect(try posixPermissions(at: installer.wrapperScriptURL) == 0o755)

        let settings = try jsonObject(at: installer.settingsFileURL)
        let statusLine = try #require(settings["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == installer.wrapperCommand)
        #expect(statusLine["command"] as? String == "'\(installer.wrapperScriptURL.path)'")

        let state = try jsonObject(at: installer.stateFileURL)
        #expect(state["schema_version"] as? Int == 1)
        #expect(state["wrapper_command"] as? String == installer.wrapperCommand)
        #expect(state["installed_at"] is String)
        #expect(state["previous_status_line"] is NSNull)

        let uninstallResult = try await installer.uninstall()

        #expect(uninstallResult == .restoredSettings)
        #expect(await installer.status() == .notInstalled)
        let restoredSettings = try jsonObject(at: installer.settingsFileURL)
        #expect(restoredSettings["statusLine"] == nil)
        #expect(!FileManager.default.fileExists(atPath: installer.stateFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
    }

    @Test func preservesExistingKeysAndWrapsExistingStatusLineWithExtraOptions() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let originalJSON = """
            {
              "enabled": true,
              "count": 42,
              "nested": {"keep": ["a", "b"]},
              "statusLine": {
                "type": "command",
                "command": "echo 'hello world'",
                "padding": 0,
                "customFlag": true
              }
            }
            """
        let installer = makeInstaller()
        try Data(originalJSON.utf8).write(to: installer.settingsFileURL)

        let status = try await installer.install()

        #expect(status == .installed(wrapsExistingCommand: true))
        let updatedSettings = try jsonObject(at: installer.settingsFileURL)
        #expect(updatedSettings["enabled"] as? Bool == true)
        #expect(updatedSettings["count"] as? Int == 42)
        let nested = try #require(updatedSettings["nested"] as? [String: Any])
        #expect(nested["keep"] as? [String] == ["a", "b"])
        let statusLine = try #require(updatedSettings["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == installer.wrapperCommand)
        #expect(statusLine["padding"] as? Int == 0)
        #expect(statusLine["customFlag"] as? Bool == true)

        let uninstallResult = try await installer.uninstall()
        #expect(uninstallResult == .restoredSettings)

        let restored = try jsonObject(at: installer.settingsFileURL)
        #expect(restored["enabled"] as? Bool == true)
        #expect(restored["count"] as? Int == 42)
        let restoredStatusLine = try #require(restored["statusLine"] as? [String: Any])
        #expect(restoredStatusLine["command"] as? String == "echo 'hello world'")
        #expect(restoredStatusLine["padding"] as? Int == 0)
        #expect(restoredStatusLine["customFlag"] as? Bool == true)
    }

    @Test func installIsIdempotentAndDoesNotDoubleWrap() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = makeInstaller()
        let initialJSON = #"{"statusLine":{"type":"command","command":"my-statusline --compact","padding":2}}"#
        try Data(initialJSON.utf8).write(to: installer.settingsFileURL)

        let first = try await installer.install()
        let stateAfterFirst = try Data(contentsOf: installer.stateFileURL)
        let second = try await installer.install()
        let stateAfterSecond = try Data(contentsOf: installer.stateFileURL)

        #expect(first == .installed(wrapsExistingCommand: true))
        #expect(second == .installed(wrapsExistingCommand: true))
        #expect(stateAfterFirst == stateAfterSecond)

        let uninstallResult = try await installer.uninstall()
        #expect(uninstallResult == .restoredSettings)
        let restored = try jsonObject(at: installer.settingsFileURL)
        let restoredStatusLine = try #require(restored["statusLine"] as? [String: Any])
        #expect(restoredStatusLine["command"] as? String == "my-statusline --compact")
        #expect(restoredStatusLine["padding"] as? Int == 2)
    }

    @Test func preservesSymlinksIncludingSymlinkedParentDirAndPermissions() async throws {
        let dotfilesRoot = tempDir.url.appendingPathComponent("dotfiles", isDirectory: true)
        let dotfilesClaudeDir = dotfilesRoot.appendingPathComponent("claude", isDirectory: true)
        let sharedDir = dotfilesRoot.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: dotfilesClaudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)

        let realSettingsURL = sharedDir.appendingPathComponent("claude-settings.json")
        try Data(#"{"theme":"dark","statusLine":{"type":"command","command":"printf ok"}}"#.utf8)
            .write(to: realSettingsURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realSettingsURL.path)

        // Both ~/.claude and ~/.claude/settings.json are symlinks; relative `..` resolves against dotfiles/claude.
        let relativeTarget = "../shared/claude-settings.json"
        try FileManager.default.createSymbolicLink(
            atPath: dotfilesClaudeDir.appendingPathComponent("settings.json").path,
            withDestinationPath: relativeTarget,
        )
        try FileManager.default.createSymbolicLink(atPath: claudeDir.path, withDestinationPath: dotfilesClaudeDir.path)

        let installer = makeInstaller()
        let settingsPath = installer.settingsFileURL.path

        _ = try await installer.install()

        let linkAttrsAfterInstall = try FileManager.default.attributesOfItem(atPath: settingsPath)
        #expect(linkAttrsAfterInstall[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settingsPath) == relativeTarget)
        #expect(try posixPermissions(at: realSettingsURL) == 0o600)
        let installedReal = try jsonObject(at: realSettingsURL)
        #expect((installedReal["statusLine"] as? [String: Any])?["command"] as? String == installer.wrapperCommand)

        let uninstallResult = try await installer.uninstall()
        #expect(uninstallResult == .restoredSettings)

        let linkAttrsAfterUninstall = try FileManager.default.attributesOfItem(atPath: settingsPath)
        #expect(linkAttrsAfterUninstall[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settingsPath) == relativeTarget)
        #expect(try posixPermissions(at: realSettingsURL) == 0o600)
        let restoredReal = try jsonObject(at: realSettingsURL)
        #expect((restoredReal["statusLine"] as? [String: Any])?["command"] as? String == "printf ok")
        #expect(restoredReal["theme"] as? String == "dark")
    }

    @Test func detectsExternalEditCleansUpNonDestructivelyAndReinstallsClearingStaleCache() async throws {
        let installer = makeInstaller()
        _ = try await installer.install()

        let manualData = Data(
            #"{"keep":1,"statusLine":{"type":"command","command":"echo manual-v2","padding":1}}"#.utf8
        )
        try manualData.write(to: installer.settingsFileURL)
        try Data("{}".utf8).write(to: installer.rateLimitsFileURL)

        #expect(await installer.status() == .externallyModified(currentCommand: "echo manual-v2"))

        let cleanupResult = try await installer.uninstall()
        #expect(cleanupResult == .cleanedUpWithoutModifyingSettings)
        #expect(try Data(contentsOf: installer.settingsFileURL) == manualData)
        #expect(!FileManager.default.fileExists(atPath: installer.stateFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
        #expect(await installer.status() == .notInstalled)

        // Re-install from externallyModified captures manual-v3 and clears stale cache.
        _ = try await installer.install()
        try Data(#"{"stale":true}"#.utf8).write(to: installer.rateLimitsFileURL)
        try Data(#"{"statusLine":{"type":"command","command":"echo manual-v3","padding":3}}"#.utf8)
            .write(to: installer.settingsFileURL)
        #expect(await installer.status() == .externallyModified(currentCommand: "echo manual-v3"))

        let reinstalled = try await installer.install()
        #expect(reinstalled == .installed(wrapsExistingCommand: true))
        #expect(!FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
        let settingsAfterReinstall = try jsonObject(at: installer.settingsFileURL)
        let statusLineAfterReinstall = try #require(settingsAfterReinstall["statusLine"] as? [String: Any])
        #expect(statusLineAfterReinstall["command"] as? String == installer.wrapperCommand)
        #expect(statusLineAfterReinstall["padding"] as? Int == 3)

        let restored = try await installer.uninstall()
        #expect(restored == .restoredSettings)
        let finalSettings = try jsonObject(at: installer.settingsFileURL)
        let finalStatusLine = try #require(finalSettings["statusLine"] as? [String: Any])
        #expect(finalStatusLine["command"] as? String == "echo manual-v3")
        #expect(finalStatusLine["padding"] as? Int == 3)
    }

    @Test func repairsMissingOrNonExecutableWrapperWithoutLosingPreviousStatusLine() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = makeInstaller()
        try Data(#"{"statusLine":{"type":"command","command":"echo orig"}}"#.utf8)
            .write(to: installer.settingsFileURL)

        _ = try await installer.install()

        // Drop execute permission on existing wrapper: replaceItemAt must restore 0755.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: installer.wrapperScriptURL.path,
        )
        #expect(await installer.status() == .externallyModified(currentCommand: installer.wrapperCommand))

        let repairedPerms = try await installer.install()
        #expect(repairedPerms == .installed(wrapsExistingCommand: true))
        #expect(try posixPermissions(at: installer.wrapperScriptURL) == 0o755)
        #expect(await installer.status() == .installed(wrapsExistingCommand: true))

        // Delete wrapper completely: install repairs it while keeping previous_status_line.
        try FileManager.default.removeItem(at: installer.wrapperScriptURL)
        #expect(await installer.status() == .externallyModified(currentCommand: installer.wrapperCommand))
        #expect(try await installer.install() == .installed(wrapsExistingCommand: true))

        // Unquoted wrapper path in settings.json: install re-quotes settings.json and restores .installed.
        let unquotedSettings = try JSONSerialization.data(
            withJSONObject: ["statusLine": ["type": "command", "command": installer.wrapperScriptURL.path]]
        )
        try unquotedSettings.write(to: installer.settingsFileURL)
        #expect(await installer.status() == .externallyModified(currentCommand: installer.wrapperScriptURL.path))
        #expect(try await installer.install() == .installed(wrapsExistingCommand: true))
        #expect(await installer.status() == .installed(wrapsExistingCommand: true))
        let repairedSettings = try jsonObject(at: installer.settingsFileURL)
        #expect((repairedSettings["statusLine"] as? [String: Any])?["command"] as? String == installer.wrapperCommand)

        _ = try await installer.uninstall()
        let restored = try jsonObject(at: installer.settingsFileURL)
        #expect((restored["statusLine"] as? [String: Any])?["command"] as? String == "echo orig")
    }

    @Test func migratesMovedHomeDirectoryWrapperWithoutLosingBackup() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let oldSupportDir = tempDir.url.appendingPathComponent("Old Support/AgentQuota", isDirectory: true)
        let oldInstaller = makeInstaller(supportDirectoryURL: oldSupportDir)
        try Data(#"{"statusLine":{"type":"command","command":"echo original-cmd"}}"#.utf8)
            .write(to: oldInstaller.settingsFileURL)
        _ = try await oldInstaller.install()

        try FileManager.default.createDirectory(
            at: supportDir.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try FileManager.default.moveItem(at: oldSupportDir, to: supportDir)

        let newInstaller = makeInstaller(supportDirectoryURL: supportDir)
        #expect(await newInstaller.status() == .externallyModified(currentCommand: oldInstaller.wrapperCommand))

        #expect(try await newInstaller.install() == .installed(wrapsExistingCommand: true))
        #expect(await newInstaller.status() == .installed(wrapsExistingCommand: true))
        #expect(try await newInstaller.uninstall() == .restoredSettings)
        let restored = try jsonObject(at: newInstaller.settingsFileURL)
        #expect((restored["statusLine"] as? [String: Any])?["command"] as? String == "echo original-cmd")

        // Direct uninstall after HOME move (without re-installing first) also restores original-cmd.
        try FileManager.default.removeItem(at: supportDir)
        _ = try await oldInstaller.install()
        try FileManager.default.moveItem(at: oldSupportDir, to: supportDir)
        #expect(await newInstaller.status() == .externallyModified(currentCommand: oldInstaller.wrapperCommand))
        #expect(try await newInstaller.uninstall() == .restoredSettings)
        let directRestored = try jsonObject(at: newInstaller.settingsFileURL)
        #expect((directRestored["statusLine"] as? [String: Any])?["command"] as? String == "echo original-cmd")
        #expect(!FileManager.default.fileExists(atPath: newInstaller.stateFileURL.path))
    }
}
