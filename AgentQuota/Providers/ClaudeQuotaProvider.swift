import Darwin
import Foundation

extension AgentID {
    nonisolated static let claude = AgentID(rawValue: "claude")
}

/// Reads cached Claude Code quota written by the `statusLine` wrapper script.
nonisolated struct ClaudeQuotaProvider: QuotaProvider {
    let descriptor = AgentDescriptor(id: .claude, displayName: "Claude", sourceKind: .passive)
    let integration: any ClaudeIntegrationControlling
    let cacheFileURL: URL
    /// Reads the cache file synchronously on the executor running ``fetchQuota()``.
    var readCacheData: @Sendable (URL) throws -> Data

    init(
        integration: any ClaudeIntegrationControlling,
        cacheFileURL: URL,
        readCacheData: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) },
    ) {
        self.integration = integration
        self.cacheFileURL = cacheFileURL
        self.readCacheData = readCacheData
    }

    init(installer: ClaudeStatusLineInstaller) {
        self.init(integration: installer, cacheFileURL: installer.rateLimitsFileURL)
    }

    @concurrent
    func fetchQuota() async -> ProviderFetchResult {
        switch await integration.status() {
        case .notInstalled, .externallyModified:
            return .failure(.notConnected)
        case .installed:
            break
        }

        let data: Data
        do {
            data = try readCacheData(cacheFileURL)
        } catch  where Self.isFileNotFound(error) {
            // Re-check status in case uninstall() removed the cache right after the initial check.
            guard case .installed = await integration.status() else {
                return .failure(.notConnected)
            }
            return .failure(.waitingForData)
        } catch {
            return .failure(
                .unavailable(reason: "Could not read Claude rate-limit cache: \(error.localizedDescription)")
            )
        }

        return ClaudeRateLimitsParser.parse(data)
    }

    private static func isFileNotFound(_ error: any Error) -> Bool {
        if let cocoaError = error as? CocoaError, cocoaError.code == .fileReadNoSuchFile {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT)
    }
}
