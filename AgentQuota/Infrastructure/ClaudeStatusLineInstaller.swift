import Foundation

nonisolated enum ClaudeIntegrationError: Error, Equatable, LocalizedError {
    case invalidSettingsJSON(path: String)
    case invalidManagedState(path: String)
    case symlinkLoop(path: String)
    case fileOperationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidSettingsJSON(let path):
            "Claude settings file is not a valid JSON object: \(path)"
        case .invalidManagedState(let path):
            "Managed Claude integration state is corrupted or uses an unsupported schema: \(path)"
        case .symlinkLoop(let path):
            "Claude settings file symlink loop detected: \(path)"
        case .fileOperationFailed(let message):
            message
        }
    }
}

/// Installs, inspects, and uninstalls the Claude Code `statusLine` wrapper script.
///
/// Only the top-level `"statusLine"` key of `~/.claude/settings.json` is ever modified, preserving
/// all other settings, existing `statusLine` options such as `padding`, and symlinks to dotfiles.
nonisolated struct ClaudeStatusLineInstaller: ClaudeIntegrationControlling {
    static let defaultJQPath = "/usr/bin/jq"
    static let schemaVersion = 1

    let claudeDirectoryURL: URL
    let supportDirectoryURL: URL
    let jqPath: String

    private let clock: any WallClock
    private let serializer = OperationSerializer()

    init(
        claudeDirectoryURL: URL,
        supportDirectoryURL: URL,
        clock: any WallClock = SystemWallClock(),
        jqPath: String = Self.defaultJQPath,
    ) {
        self.claudeDirectoryURL = claudeDirectoryURL.standardizedFileURL
        self.supportDirectoryURL = supportDirectoryURL.standardizedFileURL
        self.clock = clock
        self.jqPath = jqPath
    }

    static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        clock: any WallClock = SystemWallClock(),
    ) -> Self {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        return Self(
            claudeDirectoryURL: homeURL.appendingPathComponent(".claude", isDirectory: true),
            supportDirectoryURL:
                homeURL
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent("AgentQuota", isDirectory: true),
            clock: clock,
        )
    }

    var settingsFileURL: URL {
        claudeDirectoryURL.appendingPathComponent("settings.json", isDirectory: false)
    }

    var wrapperScriptURL: URL {
        supportDirectoryURL.appendingPathComponent("claude-statusline-wrapper.sh", isDirectory: false)
    }

    var stateFileURL: URL {
        supportDirectoryURL.appendingPathComponent("claude-statusline-state.json", isDirectory: false)
    }

    var rateLimitsFileURL: URL {
        supportDirectoryURL.appendingPathComponent("claude-rate-limits.json", isDirectory: false)
    }

    /// POSIX single-quoted command pointing to the wrapper script, safe for spaces and metacharacters.
    var wrapperCommand: String {
        Self.posixSingleQuoted(wrapperScriptURL.path)
    }

    /// Identity of the underlying serializer shared across copies of this installer.
    var serializerID: ObjectIdentifier {
        ObjectIdentifier(serializer)
    }

    @concurrent
    func status() async -> ClaudeIntegrationStatus {
        await serializer.perform {
            readStatus()
        }
    }

    @concurrent
    func install() async throws -> ClaudeIntegrationStatus {
        try await serializer.perform {
            try performInstall()
        }
    }

    @concurrent
    func uninstall() async throws -> ClaudeIntegrationUninstallResult {
        try await serializer.perform {
            try performUninstall()
        }
    }

    static func posixSingleQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private func readStatus() -> ClaudeIntegrationStatus {
        let fileManager = FileManager.default
        let currentStatusLine = try? readSettingsStatusLineIfPresent()
        let currentCommand = currentStatusLine?.commandString

        guard fileManager.fileExists(atPath: stateFileURL.path) else {
            if matchesCurrentWrapper(statusLine: currentStatusLine) {
                return .externallyModified(currentCommand: currentCommand)
            }
            return .notInstalled
        }

        guard let state = try? readManagedStateIfPresent(),
            state.wrapperCommand == wrapperCommand,
            let statusLine = currentStatusLine,
            statusLine.typeString == "command",
            statusLine.commandString == state.wrapperCommand,
            fileManager.isExecutableFile(atPath: wrapperScriptURL.path)
        else {
            return .externallyModified(currentCommand: currentCommand)
        }

        return .installed(wrapsExistingCommand: state.wrapsExistingCommand)
    }

    private func performInstall() throws -> ClaudeIntegrationStatus {
        let resolvedSettingsURL = try ClaudeStatusLineStorage.resolveSymlinkDestination(of: settingsFileURL)
        var settings = try ClaudeStatusLineStorage.readSettingsObject(at: resolvedSettingsURL)
        let currentStatusLine = settings["statusLine"]
        let currentStatusLineDict = currentStatusLine as? [String: Any]
        let currentCommand = currentStatusLineDict?.commandString
        let expectedCommand = wrapperCommand

        let priorStateData = try ClaudeStatusLineStorage.readDataIfPresent(at: stateFileURL)
        let decodedState = priorStateData.flatMap { try? decodeManagedState($0) }
        let pointsToWrapper =
            matchesCurrentWrapper(statusLine: currentStatusLineDict)
            || (decodedState != nil && currentCommand == decodedState?.wrapperCommand)

        // When settings.json points to our wrapper and a managed state file exists, require that state
        // to be valid so a corrupted or newer-schema backup is never silently overwritten.
        if pointsToWrapper {
            if priorStateData != nil, decodedState == nil {
                throw ClaudeIntegrationError.invalidManagedState(path: stateFileURL.path)
            }
            if let existingState = decodedState,
                existingState.wrapperCommand == expectedCommand,
                currentStatusLineDict?.typeString == "command",
                currentCommand == expectedCommand
            {
                try writeWrapperScript()
                return .installed(wrapsExistingCommand: existingState.wrapsExistingCommand)
            }
        }

        let previousStatusLine = try resolvePreviousStatusLine(
            currentStatusLine: currentStatusLine,
            pointsToWrapper: pointsToWrapper,
            existingState: decodedState,
        )
        let newState = ClaudeStatusLineStorage.ManagedState(
            schemaVersion: Self.schemaVersion,
            installedAt: clock.now.formatted(.iso8601),
            wrapperCommand: expectedCommand,
            previousStatusLine: previousStatusLine,
        )

        var newStatusLine = currentStatusLineDict ?? [:]
        newStatusLine["type"] = "command"
        newStatusLine["command"] = expectedCommand
        settings["statusLine"] = newStatusLine

        try writeInstallFiles(
            state: newState,
            settings: settings,
            resolvedSettingsURL: resolvedSettingsURL,
            clearStaleCache: !pointsToWrapper,
            priorStateData: priorStateData,
        )
        return .installed(wrapsExistingCommand: newState.wrapsExistingCommand)
    }

    private func performUninstall() throws -> ClaudeIntegrationUninstallResult {
        let stateData = try ClaudeStatusLineStorage.readDataIfPresent(at: stateFileURL)
        let resolvedSettingsURL = try ClaudeStatusLineStorage.resolveSymlinkDestination(of: settingsFileURL)
        guard let settingsData = try ClaudeStatusLineStorage.readDataIfPresent(at: resolvedSettingsURL) else {
            try removeManagedFiles()
            return .cleanedUpWithoutModifyingSettings
        }

        let settingsOrNil = try? ClaudeStatusLineStorage.parseSettingsObject(
            settingsData,
            path: resolvedSettingsURL.path,
        )
        if stateData == nil, settingsOrNil == nil, !FileManager.default.fileExists(atPath: wrapperScriptURL.path) {
            try removeManagedFiles()
            return .cleanedUpWithoutModifyingSettings
        }

        var settings =
            try settingsOrNil
            ?? ClaudeStatusLineStorage.parseSettingsObject(settingsData, path: resolvedSettingsURL.path)
        let currentStatusLine = settings["statusLine"] as? [String: Any]
        let currentCommand = currentStatusLine?.commandString
        let decodedState = stateData.flatMap { try? decodeManagedState($0) }
        let pointsToWrapper =
            matchesCurrentWrapper(statusLine: currentStatusLine)
            || (decodedState != nil && currentCommand == decodedState?.wrapperCommand)

        guard pointsToWrapper else {
            try removeManagedFiles()
            return .cleanedUpWithoutModifyingSettings
        }

        if stateData == nil {
            settings.removeValue(forKey: "statusLine")
        } else if let state = decodedState {
            if state.previousStatusLine != .null {
                settings["statusLine"] = try state.previousStatusLine.toJSONObject()
            } else {
                settings.removeValue(forKey: "statusLine")
            }
        } else {
            throw ClaudeIntegrationError.invalidManagedState(path: stateFileURL.path)
        }

        try ClaudeStatusLineStorage.writeSettingsObject(settings, to: resolvedSettingsURL)
        try removeManagedFiles()
        return .restoredSettings
    }
}

extension ClaudeStatusLineInstaller {
    private func writeInstallFiles(
        state: ClaudeStatusLineStorage.ManagedState,
        settings: [String: Any],
        resolvedSettingsURL: URL,
        clearStaleCache: Bool,
        priorStateData: Data?,
    ) throws {
        let priorWrapperData = try ClaudeStatusLineStorage.readDataIfPresent(at: wrapperScriptURL)
        let priorCacheData = try ClaudeStatusLineStorage.readDataIfPresent(at: rateLimitsFileURL)
        do {
            try writeWrapperScript()
            try writeManagedState(state)
            if clearStaleCache {
                try ClaudeStatusLineStorage.removeFileIfPresent(at: rateLimitsFileURL)
            }
            try ClaudeStatusLineStorage.writeSettingsObject(settings, to: resolvedSettingsURL)
        } catch {
            restoreManagedFiles(
                priorStateData: priorStateData,
                priorWrapperData: priorWrapperData,
                priorCacheData: clearStaleCache ? priorCacheData : nil,
            )
            throw error
        }
    }

    private func matchesCurrentWrapper(statusLine: [String: Any]?) -> Bool {
        guard statusLine?.typeString == "command", let command = statusLine?.commandString else {
            return false
        }
        return command == wrapperCommand || command == wrapperScriptURL.path
    }

    private func resolvePreviousStatusLine(
        currentStatusLine: Any?,
        pointsToWrapper: Bool,
        existingState: ClaudeStatusLineStorage.ManagedState?,
    ) throws -> ClaudeStatusLineStorage.JSONValue {
        if pointsToWrapper {
            return existingState?.previousStatusLine ?? .null
        }
        guard let currentStatusLine, !(currentStatusLine is NSNull) else {
            return .null
        }
        return try ClaudeStatusLineStorage.JSONValue(jsonObject: currentStatusLine)
    }

    private func readManagedStateIfPresent() throws -> ClaudeStatusLineStorage.ManagedState? {
        guard let data = try ClaudeStatusLineStorage.readDataIfPresent(at: stateFileURL) else {
            return nil
        }
        return try decodeManagedState(data)
    }

    private func decodeManagedState(_ data: Data) throws -> ClaudeStatusLineStorage.ManagedState {
        let state: ClaudeStatusLineStorage.ManagedState
        do {
            state = try JSONDecoder().decode(ClaudeStatusLineStorage.ManagedState.self, from: data)
        } catch {
            throw ClaudeIntegrationError.invalidManagedState(path: stateFileURL.path)
        }
        guard state.schemaVersion == Self.schemaVersion else {
            throw ClaudeIntegrationError.invalidManagedState(path: stateFileURL.path)
        }
        return state
    }

    private func writeManagedState(_ state: ClaudeStatusLineStorage.ManagedState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(state)
        data.append(0x0A)
        try ClaudeStatusLineStorage.writeAtomically(data, to: stateFileURL, permissions: 0o600)
    }

    private func writeWrapperScript() throws {
        let script = ClaudeStatusLineWrapperScript.render(
            ClaudeStatusLineWrapperScript.Configuration(
                jqPath: jqPath,
                supportDirectoryPath: supportDirectoryURL.path,
                stateFilePath: stateFileURL.path,
                cacheFilePath: rateLimitsFileURL.path,
                wrapperCommand: wrapperCommand,
                wrapperScriptPath: wrapperScriptURL.path,
            )
        )
        try ClaudeStatusLineStorage.writeAtomically(Data(script.utf8), to: wrapperScriptURL, permissions: 0o755)
    }

    private func restoreManagedFiles(priorStateData: Data?, priorWrapperData: Data?, priorCacheData: Data?) {
        let targets = [
            (priorStateData, stateFileURL, 0o600),
            (priorWrapperData, wrapperScriptURL, 0o755),
        ]
        for (priorData, url, permissions) in targets {
            if let priorData {
                try? ClaudeStatusLineStorage.writeAtomically(priorData, to: url, permissions: permissions)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let priorCacheData {
            try? ClaudeStatusLineStorage.writeAtomically(priorCacheData, to: rateLimitsFileURL, permissions: 0o600)
        }
    }

    private func removeManagedFiles() throws {
        var firstError: (any Error)?
        for url in [stateFileURL, wrapperScriptURL, rateLimitsFileURL] {
            do {
                try ClaudeStatusLineStorage.removeFileIfPresent(at: url)
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw firstError
        }
    }

    private func readSettingsStatusLineIfPresent() throws -> [String: Any]? {
        let resolvedURL = try ClaudeStatusLineStorage.resolveSymlinkDestination(of: settingsFileURL)
        guard let data = try ClaudeStatusLineStorage.readDataIfPresent(at: resolvedURL) else {
            return nil
        }
        let dict = try ClaudeStatusLineStorage.parseSettingsObject(data, path: resolvedURL.path)
        return dict["statusLine"] as? [String: Any]
    }

    private actor OperationSerializer {
        func perform<T: Sendable>(_ operation: @Sendable () throws -> T) rethrows -> T {
            try operation()
        }
    }
}

extension [String: Any] {
    nonisolated fileprivate var typeString: String? {
        self["type"] as? String
    }

    nonisolated fileprivate var commandString: String? {
        self["command"] as? String
    }
}
