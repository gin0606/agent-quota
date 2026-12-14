import Foundation
import OSLog

/// Persists `AppSettings` as `schema_version: 1` JSON in an injectable `UserDefaults`.
struct UserDefaultsSettingsPersistence: SettingsPersisting {
    static let currentSchemaVersion = 1
    static let defaultStorageKey = "agent_quota.app_settings.v1"

    private let userDefaults: UserDefaults
    private let storageKey: String

    private static let logger = Logger(
        subsystem: "com.gin0606.AgentQuota",
        category: "SettingsStore",
    )

    init(
        userDefaults: UserDefaults,
        storageKey: String = Self.defaultStorageKey,
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    func load() -> AppSettings? {
        guard let storedObject = userDefaults.object(forKey: storageKey) else {
            return nil
        }
        guard let data = storedObject as? Data else {
            Self.logger.error(
                "Stored app settings at key '\(storageKey, privacy: .public)' is not Data; falling back to defaults"
            )
            return nil
        }

        let decoded: StoredSettings
        do {
            decoded = try JSONDecoder().decode(StoredSettings.self, from: data)
        } catch {
            Self.logger.error(
                "Corrupted app settings JSON; falling back to defaults: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }

        guard decoded.schemaVersion == Self.currentSchemaVersion else {
            let version = decoded.schemaVersion
            Self.logger.error(
                "Unsupported app settings schema_version \(version, privacy: .public); falling back to defaults"
            )
            return nil
        }

        return AppSettings(
            agentOrder: decoded.agentOrder.map(AgentID.init(rawValue:)),
            disabledAgentIDs: Set(decoded.disabledAgentIDs.map(AgentID.init(rawValue:))),
            refreshInterval: decoded.refreshInterval,
            executablePaths: Dictionary(
                uniqueKeysWithValues: decoded.executablePaths.map { (AgentID(rawValue: $0.key), $0.value) }
            ),
        )
    }

    func save(_ settings: AppSettings) {
        let payload = StoredSettings(
            schemaVersion: Self.currentSchemaVersion,
            agentOrder: settings.agentOrder.map(\.rawValue),
            disabledAgentIDs: settings.disabledAgentIDs.map(\.rawValue).sorted(),
            refreshInterval: settings.refreshInterval,
            executablePaths: Dictionary(
                uniqueKeysWithValues: settings.executablePaths.map { ($0.key.rawValue, $0.value) }
            ),
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(payload)
            userDefaults.set(data, forKey: storageKey)
        } catch {
            Self.logger.error("Failed to encode app settings: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension SettingsStore {
    convenience init(
        userDefaults: UserDefaults,
        registeredAgentIDs: [AgentID],
        storageKey: String = UserDefaultsSettingsPersistence.defaultStorageKey,
    ) {
        self.init(
            persistence: UserDefaultsSettingsPersistence(userDefaults: userDefaults, storageKey: storageKey),
            registeredAgentIDs: registeredAgentIDs,
        )
    }
}

nonisolated private struct StoredSettings: Codable {
    let schemaVersion: Int
    let agentOrder: [String]
    let disabledAgentIDs: [String]
    let refreshInterval: RefreshInterval
    let executablePaths: [String: String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case agentOrder = "agent_order"
        case disabledAgentIDs = "disabled_agent_ids"
        case refreshInterval = "refresh_interval"
        case executablePaths = "executable_paths"
    }
}
