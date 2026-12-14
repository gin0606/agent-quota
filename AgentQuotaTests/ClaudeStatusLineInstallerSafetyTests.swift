import Foundation
import Testing

@testable import AgentQuota

@Suite(.timeLimit(.minutes(1)))
struct ClaudeStatusLineInstallerSafetyTests {
    private let tempDir: TemporaryDirectory
    private let claudeDir: URL
    private let supportDir: URL

    init() throws {
        tempDir = try TemporaryDirectory()
        claudeDir = tempDir.url.appendingPathComponent(".claude", isDirectory: true)
        supportDir = tempDir.url.appendingPathComponent("Application Support/Agent Quota", isDirectory: true)
    }

    private func makeInstaller() -> ClaudeStatusLineInstaller {
        ClaudeStatusLineInstaller(claudeDirectoryURL: claudeDir, supportDirectoryURL: supportDir, clock: ManualClock())
    }

    @Test func detectsExternalRemovalOfStatusLine() async throws {
        let installer = makeInstaller()
        _ = try await installer.install()
        try Data(#"{"other":true}"#.utf8).write(to: installer.settingsFileURL)
        #expect(await installer.status() == .externallyModified(currentCommand: nil))
    }

    @Test(arguments: ["{broken json", "", "[]", "\"just a string\"", "null"])
    func rejectsCorruptedSettingsWithoutModifyingFile(content: String) async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = makeInstaller()
        let originalBytes = Data(content.utf8)
        try originalBytes.write(to: installer.settingsFileURL)

        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.install()
        }

        #expect(try Data(contentsOf: installer.settingsFileURL) == originalBytes)
        #expect(await installer.status() == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: installer.stateFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
    }

    @Test func refusesToWipeManagedFilesWhenStateOrSettingsIsCorruptedOrUnreadable() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = makeInstaller()
        try Data(#"{"statusLine":{"type":"command","command":"echo orig"}}"#.utf8)
            .write(to: installer.settingsFileURL)
        _ = try await installer.install()

        // Future schema_version in state.json while settings.json points to wrapper: both install & uninstall throw.
        let futureStateJSON =
            #"{"schema_version":2,"installed_at":"2026-12-14T00:00:00Z","#
            + #""wrapper_command":"x","previous_status_line":null}"#
        let futureState = Data(futureStateJSON.utf8)
        try futureState.write(to: installer.stateFileURL)
        await #expect(throws: ClaudeIntegrationError.invalidManagedState(path: installer.stateFileURL.path)) {
            _ = try await installer.install()
        }
        await #expect(throws: ClaudeIntegrationError.invalidManagedState(path: installer.stateFileURL.path)) {
            _ = try await installer.uninstall()
        }
        #expect(try Data(contentsOf: installer.stateFileURL) == futureState)
        #expect(FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))

        // State missing required previous_status_line key is rejected as invalidManagedState.
        let missingKeyState = Data(
            #"{"schema_version":1,"installed_at":"2026-12-14T00:00:00Z","wrapper_command":"x"}"#.utf8
        )
        try missingKeyState.write(to: installer.stateFileURL)
        await #expect(throws: ClaudeIntegrationError.invalidManagedState(path: installer.stateFileURL.path)) {
            _ = try await installer.uninstall()
        }

        // Unreadable (000) state.json or settings.json throws fileOperationFailed without deleting files.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: installer.stateFileURL.path)
        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.uninstall()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: installer.stateFileURL.path)
        #expect(FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: installer.settingsFileURL.path)
        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.install()
        }
        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.uninstall()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: installer.settingsFileURL.path)
        #expect(FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))

        // Corrupted settings.json during uninstall must throw without deleting wrapper or state.
        try Data("{broken".utf8).write(to: installer.settingsFileURL)
        await #expect(throws: ClaudeIntegrationError.invalidSettingsJSON(path: installer.settingsFileURL.path)) {
            _ = try await installer.uninstall()
        }
        #expect(try Data(contentsOf: installer.stateFileURL) == missingKeyState)
        #expect(FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
    }

    @Test func detectsMissingStateFileAndHandlesInstallRecoveryAndUninstallCleanup() async throws {
        let installer = makeInstaller()
        _ = try await installer.install()
        try FileManager.default.removeItem(at: installer.stateFileURL)

        #expect(await installer.status() == .externallyModified(currentCommand: installer.wrapperCommand))

        // Install recovers without wrapping itself as previous_status_line.
        #expect(try await installer.install() == .installed(wrapsExistingCommand: false))
        let recoveredState = try jsonObject(at: installer.stateFileURL)
        #expect(recoveredState["previous_status_line"] is NSNull)

        // Deleting state.json again and uninstalling removes the dangling statusLine entry.
        try FileManager.default.removeItem(at: installer.stateFileURL)
        #expect(try await installer.uninstall() == .restoredSettings)
        let cleanedSettings = try jsonObject(at: installer.settingsFileURL)
        #expect(cleanedSettings["statusLine"] == nil)
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
    }

    @Test func rollsBackManagedFilesWhenSettingsWriteFailsAndReportsRemoveErrorsOnUninstall() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: claudeDir.path)
        let installer = makeInstaller()

        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.install()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claudeDir.path)
        #expect(await installer.status() == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: installer.stateFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))

        // Re-install failure from .externallyModified restores prior state, wrapper, and cache bytes.
        _ = try await installer.install()
        let priorState = try Data(contentsOf: installer.stateFileURL)
        let priorWrapper = try Data(contentsOf: installer.wrapperScriptURL)
        let priorCache = Data(#"{"schema_version":1}"#.utf8)
        try priorCache.write(to: installer.rateLimitsFileURL)
        try Data(#"{"statusLine":{"type":"command","command":"echo ext"}}"#.utf8).write(to: installer.settingsFileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: claudeDir.path)
        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.install()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claudeDir.path)
        #expect(try Data(contentsOf: installer.stateFileURL) == priorState)
        #expect(try Data(contentsOf: installer.wrapperScriptURL) == priorWrapper)
        #expect(try Data(contentsOf: installer.rateLimitsFileURL) == priorCache)

        // Uninstall failure on read-only supportDir still restores settings.json first and preserves files.
        _ = try await installer.install()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: supportDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: supportDir.path)
        }
        await #expect(throws: ClaudeIntegrationError.self) {
            _ = try await installer.uninstall()
        }
        let settingsAfterFailedUninstall = try jsonObject(at: installer.settingsFileURL)
        #expect((settingsAfterFailedUninstall["statusLine"] as? [String: Any])?["command"] as? String == "echo ext")
        #expect(FileManager.default.fileExists(atPath: installer.stateFileURL.path))
        #expect(FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
        #expect(await installer.status() == .externallyModified(currentCommand: "echo ext"))
    }

    @Test func rejectsSymlinkLoopAndUninstallWhenNotInstalledDoesNotTouchSettings() async throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = makeInstaller()
        let linkA = claudeDir.appendingPathComponent("settings.json")
        let linkB = claudeDir.appendingPathComponent("settings-b.json")
        try FileManager.default.createSymbolicLink(atPath: linkA.path, withDestinationPath: "settings-b.json")
        try FileManager.default.createSymbolicLink(atPath: linkB.path, withDestinationPath: "settings.json")

        await #expect(throws: ClaudeIntegrationError.symlinkLoop(path: linkA.path)) {
            _ = try await installer.install()
        }

        try FileManager.default.removeItem(at: linkA)
        try FileManager.default.removeItem(at: linkB)

        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try Data("stray".utf8).write(to: installer.wrapperScriptURL)
        try Data("stray".utf8).write(to: installer.rateLimitsFileURL)

        let result = try await installer.uninstall()

        #expect(result == .cleanedUpWithoutModifyingSettings)
        #expect(!FileManager.default.fileExists(atPath: installer.settingsFileURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.wrapperScriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: installer.rateLimitsFileURL.path))
    }
}
