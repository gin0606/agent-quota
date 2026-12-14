/// State of the Claude Code `statusLine` integration managed by this app.
nonisolated enum ClaudeIntegrationStatus: Hashable, Sendable {
    /// No managed integration state is installed and `settings.json` does not point to the wrapper.
    case notInstalled
    /// Managed state, executable wrapper script, and Claude Code's `settings.json` are all in sync.
    case installed(wrapsExistingCommand: Bool)
    /// Managed state, the wrapper script, or `settings.json` has diverged.
    /// When `settings.json` still points to this installer's wrapper:
    /// - With a readable state file using a supported schema, `install()` repairs the integration while
    ///   preserving the saved backup and `uninstall()` restores `settings.json`.
    /// - With a corrupted or unsupported-schema state file, both `install()` and `uninstall()` throw to
    ///   avoid discarding the backup.
    /// - With no state file present, `install()` re-initializes without wrapping itself and `uninstall()`
    ///   removes the dangling `statusLine` entry.
    /// When `settings.json` no longer points to this installer's wrapper, `uninstall()` removes only
    /// managed files without modifying `settings.json`.
    case externallyModified(currentCommand: String?)
}

/// Outcome of removing the Claude Code `statusLine` integration.
nonisolated enum ClaudeIntegrationUninstallResult: Hashable, Sendable {
    /// Restored the previous `statusLine` entry (or removed the key if none existed) and deleted managed files.
    case restoredSettings
    /// Deleted managed files without modifying `settings.json`.
    case cleanedUpWithoutModifyingSettings
}

/// Manages the Claude Code `statusLine` wrapper and reports its current state.
nonisolated protocol ClaudeIntegrationControlling: Sendable {
    @concurrent
    func status() async -> ClaudeIntegrationStatus

    @concurrent
    func install() async throws -> ClaudeIntegrationStatus

    @concurrent
    func uninstall() async throws -> ClaudeIntegrationUninstallResult
}
