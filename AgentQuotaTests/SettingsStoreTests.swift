import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct SettingsStoreTests {
    private let agy = AgentID(rawValue: "agy")
    private let claude = AgentID(rawValue: "claude")
    private let codex = AgentID(rawValue: "codex")
    private let fourth = AgentID(rawValue: "fourth-agent")

    @Test func usesDefaultSettingsWhenNothingIsSaved() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])

        #expect(store.settings.agentOrder == [agy, claude, codex])
        #expect(store.settings.disabledAgentIDs.isEmpty)
        #expect(store.settings.refreshInterval == .fiveMinutes)
        #expect(store.settings.executablePaths.isEmpty)
        #expect(storage.defaults.object(forKey: UserDefaultsSettingsPersistence.defaultStorageKey) == nil)
    }

    @Test func persistsAndRestoresAllFieldsWithSchemaVersion1JSON() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let writer = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        writer.setAgentOrder([codex, agy, claude])
        writer.setAgentEnabled(false, for: claude)
        writer.setRefreshInterval(.fifteenMinutes)
        writer.setExecutablePath("  /opt/custom/bin/codex  ", for: codex)
        writer.setExecutablePath("   ", for: agy)

        let rawData = try #require(storage.defaults.data(forKey: UserDefaultsSettingsPersistence.defaultStorageKey))
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        #expect(jsonObject["schema_version"] as? Int == 1)
        #expect(jsonObject["agent_order"] as? [String] == ["codex", "agy", "claude"])
        #expect(jsonObject["disabled_agent_ids"] as? [String] == ["claude"])
        #expect(jsonObject["refresh_interval"] as? String == "15m")
        #expect(jsonObject["executable_paths"] as? [String: String] == ["codex": "/opt/custom/bin/codex"])

        let reader = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        #expect(reader.settings.agentOrder == [codex, agy, claude])
        #expect(reader.settings.disabledAgentIDs == [claude])
        #expect(reader.settings.refreshInterval == .fifteenMinutes)
        #expect(reader.settings.executablePaths == [codex: "/opt/custom/bin/codex"])
        #expect(reader.settings.executablePath(for: agy) == nil)
    }

    @Test(arguments: [
        (RefreshInterval.fiveMinutes, "5m", Duration.seconds(300) as Duration?),
        (.tenMinutes, "10m", .seconds(600)),
        (.fifteenMinutes, "15m", .seconds(900)),
        (.manual, "manual", nil),
    ])
    func encodesAndDecodesAllRefreshIntervalSchemaV1Strings(
        interval: RefreshInterval,
        expectedJSON: String,
        expectedDuration: Duration?,
    ) throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")
        #expect(interval.duration == expectedDuration)

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy])
        // Ensure a save runs even when testing the default `.fiveMinutes`.
        store.setAgentEnabled(false, for: agy)
        store.setRefreshInterval(interval)

        let rawData = try #require(storage.defaults.data(forKey: UserDefaultsSettingsPersistence.defaultStorageKey))
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        #expect(jsonObject["refresh_interval"] as? String == expectedJSON)

        let literalJSON =
            #"{"schema_version":1,"agent_order":["agy"],"disabled_agent_ids":[],"#
            + #""refresh_interval":"\#(expectedJSON)","executable_paths":{}}"#
        storage.defaults.set(Data(literalJSON.utf8), forKey: UserDefaultsSettingsPersistence.defaultStorageKey)
        let decoded = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy])
        #expect(decoded.settings.refreshInterval == interval)
    }

    @Test func clearsExecutablePathWhenSetToEmptyOrNil() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, codex])
        store.setExecutablePath("/custom/agy", for: agy)
        #expect(store.settings.executablePath(for: agy) == "/custom/agy")

        store.setExecutablePath("", for: agy)
        #expect(store.settings.executablePath(for: agy) == nil)
        #expect(store.settings.executablePaths.isEmpty)

        store.setExecutablePath("/custom/codex", for: codex)
        store.setExecutablePath(nil, for: codex)
        #expect(store.settings.executablePaths.isEmpty)

        let reloaded = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, codex])
        #expect(reloaded.settings.executablePaths.isEmpty)
    }

    @Test(arguments: [
        "not valid json",
        "{}",
        #"{"schema_version":2,"agent_order":["codex"],"disabled_agent_ids":["agy"],"#
            + #""refresh_interval":"15m","executable_paths":{"codex":"/custom"}}"#,
        #"{"schema_version":1,"agent_order":["agy"],"disabled_agent_ids":[],"#
            + #""refresh_interval":"99m","executable_paths":{}}"#,
    ])
    func fallsBackToDefaultSettingsOnCorruptedOrUnsupportedData(rawJSON: String) throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")
        storage.defaults.set(Data(rawJSON.utf8), forKey: UserDefaultsSettingsPersistence.defaultStorageKey)

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])

        #expect(store.settings == AppSettings.defaultSettings(for: [agy, claude, codex]))
        #expect(store.settings.refreshInterval == .fiveMinutes)
    }

    @Test func fallsBackToDefaultSettingsWhenStoredValueIsNotData() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")
        storage.defaults.set("wrong-type", forKey: UserDefaultsSettingsPersistence.defaultStorageKey)

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])

        #expect(store.settings == AppSettings.defaultSettings(for: [agy, claude, codex]))
    }

    @Test func appendsNewlyAddedFourthAgentEnabledByDefaultWithoutBreakingExistingSettings() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let v1Store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        v1Store.setAgentOrder([codex, claude, agy])
        v1Store.setAgentEnabled(false, for: agy)
        v1Store.setRefreshInterval(.tenMinutes)
        v1Store.setExecutablePath("/custom/codex", for: codex)

        let v2Store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex, fourth])

        #expect(v2Store.settings.agentOrder == [codex, claude, agy, fourth])
        #expect(v2Store.settings.isEnabled(fourth))
        #expect(!v2Store.settings.isEnabled(agy))
        #expect(v2Store.settings.enabledAgentIDs(from: [agy, claude, codex, fourth]) == [codex, claude, fourth])
        #expect(v2Store.settings.refreshInterval == .tenMinutes)
        #expect(v2Store.settings.executablePath(for: codex) == "/custom/codex")
    }

    @Test func preservesUnknownAgentIDsAcrossLoadsAndReorders() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let initial = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex, fourth])
        initial.setAgentOrder([fourth, codex, agy, claude])
        initial.setAgentEnabled(false, for: fourth)
        initial.setExecutablePath("/custom/fourth", for: fourth)

        let subsetStore = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        #expect(subsetStore.settings.orderedRegisteredIDs(from: [agy, claude, codex]) == [codex, agy, claude])
        #expect(subsetStore.settings.agentOrder.contains(fourth))
        #expect(subsetStore.settings.disabledAgentIDs.contains(fourth))
        #expect(subsetStore.settings.executablePath(for: fourth) == "/custom/fourth")

        subsetStore.moveAgents(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(subsetStore.settings.orderedRegisteredIDs(from: [agy, claude, codex]) == [claude, codex, agy])

        let restoredFullStore = SettingsStore(
            userDefaults: storage.defaults,
            registeredAgentIDs: [agy, claude, codex, fourth],
        )
        #expect(restoredFullStore.settings.agentOrder == [claude, codex, agy, fourth])
        #expect(!restoredFullStore.settings.isEnabled(fourth))
        #expect(restoredFullStore.settings.executablePath(for: fourth) == "/custom/fourth")
    }

    @Test func partialOrderUpdatePreservesExistingRelativeOrderOfOmittedAgents() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")
        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])

        store.setAgentOrder([codex, claude, agy])
        store.setAgentOrder([agy])

        #expect(store.settings.agentOrder == [agy, codex, claude])
    }

    @Test func moveAgentsReordersUpAndDownAndIgnoresNoOpUpdates() throws {
        let storage = try IsolatedUserDefaults(prefix: "AgentQuotaTests.SettingsStore")

        let store = SettingsStore(userDefaults: storage.defaults, registeredAgentIDs: [agy, claude, codex])
        var changes: [SettingsChange] = []
        let observerID = store.observeChanges { changes.append($0) }
        defer { store.removeObserver(observerID) }

        store.moveAgents(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(store.settings.agentOrder == [claude, codex, agy])
        #expect(changes.count == 1)

        store.setRefreshInterval(.fiveMinutes)
        #expect(changes.count == 1)

        store.moveAgents(fromOffsets: IndexSet(integer: 2), toOffset: 1)
        #expect(store.settings.agentOrder == [claude, agy, codex])
        #expect(changes.count == 2)
    }
}
