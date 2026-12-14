import Foundation

extension AgentID {
    nonisolated static let codex = AgentID(rawValue: "codex")
}

/// Reads quota via `codex app-server --stdio` JSON-RPC (`account/rateLimits/read`).
nonisolated struct CodexQuotaProvider: QuotaProvider {
    static let defaultTimeout: Duration = .seconds(15)
    private static let executableName = "codex"

    let descriptor = AgentDescriptor(
        id: .codex,
        displayName: "Codex",
        sourceKind: .polled,
        defaultExecutableName: executableName,
    )
    let locator: ExecutableLocator
    var client = CodexAppServerClient()
    var clock: any WallClock = SystemWallClock()
    var timeout = Self.defaultTimeout
    var environment: [String: String]?

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        await fetchQuota(executablePath: nil)
    }

    @concurrent
    func fetchQuota(executablePath: String?) async -> ProviderFetchResult {
        await locator.locate(Self.executableName, customPath: executablePath)
            .mapToFetchResult { executable in
                do {
                    let responseLine = try await client.fetchRateLimits(
                        executableURL: executable,
                        environment: Self.childEnvironment(for: executable, base: environment),
                        timeout: timeout,
                    )
                    return CodexRateLimitsParser.parseRPCResponse(responseLine, fetchedAt: clock.now)
                } catch let error as CodexAppServerClientError {
                    return .failure(Self.mapClientError(error))
                } catch is CancellationError {
                    return .failure(.unavailable(reason: "codex was stopped before it finished"))
                } catch {
                    return .failure(.unavailable(reason: "codex failed unexpectedly"))
                }
            }
    }

    /// Appends the directory holding `codex` (and its resolved symlink target, plus standard install
    /// directories) after the inherited `PATH` so launchers like `#!/usr/bin/env node` work under
    /// Finder's minimal `PATH` without overriding explicit user `PATH` precedence.
    static func childEnvironment(for executable: URL, base: [String: String]?) -> [String: String] {
        var env = base ?? ProcessInfo.processInfo.environment
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let standardDirectories = ExecutableLocator.Configuration.live(environment: env).standardDirectories
        let candidates =
            existing
            + [
                executable.deletingLastPathComponent().path,
                executable.resolvingSymlinksInPath().deletingLastPathComponent().path,
            ] + standardDirectories

        var seen = Set<String>()
        let merged = candidates.filter { !$0.isEmpty && seen.insert($0).inserted }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    private static func mapClientError(_ error: CodexAppServerClientError) -> ProviderIssue {
        switch error {
        case .timedOut:
            .unavailable(reason: "codex did not respond in time")
        case .launchFailed(let message):
            .unavailable(reason: "codex could not be started: \(message)")
        case .rpcError(let code, let message):
            CodexRateLimitsParser.classifyRPCError(code: code, message: message)
        case .unexpectedEOF:
            .unavailable(reason: "codex closed the connection before responding")
        case .invalidResponse:
            .unavailable(reason: "codex returned output that could not be read")
        case .communicationFailed(let message):
            .unavailable(reason: "codex communication failed: \(message)")
        }
    }
}
