import Foundation

/// The result of looking for a command-line tool.
nonisolated enum ExecutableLocation: Hashable, Sendable {
    case found(URL)
    case notFound
    /// Not found in the directories searched, but the login shell's `PATH` could not be read, so the
    /// tool may still be installed.
    case searchIncomplete
}

/// Finds command-line tools for an app that, when launched from Finder or at login, inherits only a
/// minimal `PATH`.
///
/// Searches the inherited `PATH` and well-known install directories first. If that fails, asks the
/// user's login shell for its `PATH`, reusing the answer once one has been read.
actor ExecutableLocator {
    nonisolated struct Configuration: Sendable {
        var environment: [String: String]
        var standardDirectories: [String]
        var shellTimeout: Duration = .seconds(2)
        var runner = ProcessRunner()

        static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
            let home = environment["HOME"] ?? NSHomeDirectory()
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
    }

    private static let pathBeginMarker = "__AGENT_QUOTA_PATH_BEGIN__"
    private static let pathEndMarker = "__AGENT_QUOTA_PATH_END__"

    private let configuration: Configuration
    private var loginShellPath: Task<[String]?, Never>?

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func locate(_ name: String) async -> ExecutableLocation {
        let inheritedPath = Self.splitPath(configuration.environment["PATH"])
        if let url = Self.firstExecutable(named: name, in: inheritedPath + configuration.standardDirectories) {
            return .found(url)
        }
        guard let shellPath = await shellPath() else {
            return .searchIncomplete
        }
        return Self.firstExecutable(named: name, in: shellPath).map(ExecutableLocation.found) ?? .notFound
    }

    /// The login shell's `PATH`, or `nil` if it could not be read in time. A `PATH` that was read is
    /// kept, because starting a login shell is slow and its `PATH` rarely changes while the app runs.
    /// A failure is not kept, so a shell that was slow once (for example right after login) is asked
    /// again on the next lookup.
    private func shellPath() async -> [String]? {
        if let loginShellPath {
            return await loginShellPath.value
        }
        let configuration = configuration
        let task = Task { await Self.readLoginShellPath(configuration: configuration) }
        loginShellPath = task
        let path = await task.value
        if path == nil, loginShellPath == task {
            loginShellPath = nil
        }
        return path
    }

    private static func readLoginShellPath(configuration: Configuration) async -> [String]? {
        let shell = configuration.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let markedPath: String
        if URL(fileURLWithPath: shell).lastPathComponent == "fish" {
            // fish keeps PATH as a list and has its own syntax.
            markedPath = "printf '%s%s%s' \(pathBeginMarker) (string join : $PATH) \(pathEndMarker)"
        } else {
            markedPath = "printf '%s%s%s' \(pathBeginMarker) \"$PATH\" \(pathEndMarker)"
        }
        // Login but not interactive: interactive startup files (~/.zshrc) may replace the shell, run
        // slowly, or start jobs, and an interactive zsh stops itself when the app has a controlling
        // terminal.
        let request = ProcessRequest(
            executableURL: URL(fileURLWithPath: shell),
            arguments: ["-l", "-c", markedPath],
            environment: configuration.environment,
            timeout: configuration.shellTimeout,
        )
        guard let output = try? await configuration.runner.run(request) else {
            return nil
        }
        // Markers separate PATH from anything the shell's startup files print, and a complete pair shows
        // PATH was printed in full even if a startup file made the shell report failure.
        guard let text = String(bytes: output.standardOutput, encoding: .utf8),
            let begin = text.range(of: pathBeginMarker),
            let end = text.range(of: pathEndMarker, range: begin.upperBound..<text.endIndex)
        else {
            return nil
        }
        return splitPath(String(text[begin.upperBound..<end.lowerBound]))
    }

    private static func splitPath(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").map(String.init)
    }

    private static func firstExecutable(named name: String, in directories: [String]) -> URL? {
        directories.lazy
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name) }
            .first { url in
                // Tools are often installed as symlinks, so check the file they point to.
                let target = url.resolvingSymlinksInPath()
                let isRegularFile = (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
                return isRegularFile == true && FileManager.default.isExecutableFile(atPath: target.path)
            }
    }
}
