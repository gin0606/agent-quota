import Foundation

/// Separates the state of development builds from that of the installed release.
///
/// The bundle identifier, which separates `UserDefaults` and login items, is set per build
/// configuration in the Xcode project.
nonisolated enum AppVariant {
    case release
    case development

    static var current: Self {
        #if DEBUG
            .development
        #else
            .release
        #endif
    }

    func supportDirectoryURL(home: URL) -> URL {
        let name =
            switch self {
            case .release: "AgentQuota"
            case .development: "AgentQuota Dev"
            }
        return home.appendingPathComponent("Library/Application Support/\(name)", isDirectory: true)
    }

    /// The directory whose `settings.json` receives the Claude Code integration.
    ///
    /// `settings.json` holds a single `statusLine`, so two builds sharing it would each see the
    /// other's wrapper as an external modification.
    func claudeDirectoryURL(home: URL) -> URL {
        switch self {
        case .release:
            home.appendingPathComponent(".claude", isDirectory: true)
        case .development:
            supportDirectoryURL(home: home).appendingPathComponent("claude", isDirectory: true)
        }
    }
}
