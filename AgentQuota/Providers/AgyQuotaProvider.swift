import Foundation

extension AgentID {
    nonisolated static let agy = AgentID(rawValue: "agy")
}

/// Reads quota by running `agy usage --json`.
nonisolated struct AgyQuotaProvider: QuotaProvider {
    static let defaultTimeout: Duration = .seconds(15)

    let descriptor = AgentDescriptor(id: .agy, displayName: "agy", sourceKind: .polled)
    let locator: ExecutableLocator
    var runner = ProcessRunner()
    var clock: any WallClock = SystemWallClock()
    var timeout = Self.defaultTimeout

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        let executable: URL
        switch await locator.locate("agy") {
        case .found(let url):
            executable = url
        case .notFound:
            return .failure(.notInstalled)
        case .searchIncomplete:
            // Not known to be missing, so keep the last values rather than reporting it uninstalled.
            return .failure(.unavailable(reason: "agy was not found and the login shell's PATH could not be read"))
        }
        let request = ProcessRequest(executableURL: executable, arguments: ["usage", "--json"], timeout: timeout)
        let output: ProcessOutput
        do {
            output = try await runner.run(request)
        } catch ProcessRunnerError.timedOut {
            return .failure(.unavailable(reason: "agy did not respond in time"))
        } catch ProcessRunnerError.launchFailed(let message) {
            return .failure(.unavailable(reason: "agy could not be started: \(message)"))
        } catch {
            return .failure(.unavailable(reason: "agy was stopped before it finished"))
        }
        return AgyUsageParser.result(of: output, fetchedAt: clock.now)
    }
}
