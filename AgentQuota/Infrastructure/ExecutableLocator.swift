import Foundation

/// The result of resolving a command-line tool.
nonisolated enum ExecutableLocation: Hashable, Sendable {
    case found(URL)
    case notFound
    /// A user-configured path was not an absolute or `~/`-prefixed executable regular file.
    case configuredPathNotFound(String)

    func mapToFetchResult(_ use: (URL) async -> ProviderFetchResult) async -> ProviderFetchResult {
        switch self {
        case .found(let url):
            await use(url)
        case .notFound:
            .failure(.notInstalled)
        case .configuredPathNotFound(let path):
            .failure(.configuredExecutableNotFound(path: path))
        }
    }
}

/// Resolves command-line tools from a user-configured path, or from the inherited `PATH` and
/// standard install directories without launching a shell.
nonisolated struct ExecutableLocator: Sendable {
    nonisolated struct Configuration: Sendable {
        var environment: [String: String]
        var standardDirectories: [String]

        static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
            let home = Self.homeDirectory(from: environment)
            return Self(
                environment: environment,
                standardDirectories: [
                    "\(home)/.local/bin",
                    "/opt/homebrew/bin",
                    "/usr/local/bin",
                    "/usr/bin",
                    "/bin",
                ],
            )
        }

        static func homeDirectory(from environment: [String: String]) -> String {
            environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        }
    }

    let configuration: Configuration

    func locate(_ name: String, customPath: String? = nil) -> ExecutableLocation {
        if let configuredPath = AppSettings.normalizedExecutablePath(customPath) {
            let home = Configuration.homeDirectory(from: configuration.environment)
            let expanded = Self.expandingTilde(in: configuredPath, home: home)
            guard expanded.hasPrefix("/") else {
                return .configuredPathNotFound(configuredPath)
            }
            let url = URL(fileURLWithPath: expanded)
            return Self.isExecutableRegularFile(at: url) ? .found(url) : .configuredPathNotFound(configuredPath)
        }
        let inheritedPath = Self.splitPath(configuration.environment["PATH"])
        if let url = Self.firstExecutable(named: name, in: inheritedPath + configuration.standardDirectories) {
            return .found(url)
        }
        return .notFound
    }

    private static func splitPath(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").map(String.init)
    }

    private static func expandingTilde(in path: String, home: String) -> String {
        if path == "~" {
            return home
        }
        if path.hasPrefix("~/") {
            return home + String(path.dropFirst())
        }
        return path
    }

    private static func firstExecutable(named name: String, in directories: [String]) -> URL? {
        directories.lazy
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name) }
            .first(where: isExecutableRegularFile)
    }

    private static func isExecutableRegularFile(at url: URL) -> Bool {
        // Tools are often installed as symlinks, so check the file they point to.
        let target = url.resolvingSymlinksInPath()
        let isRegularFile = (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
        return isRegularFile == true && FileManager.default.isExecutableFile(atPath: target.path)
    }
}
