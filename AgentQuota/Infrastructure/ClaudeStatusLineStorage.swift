import Darwin
import Foundation

/// File I/O, symlink resolution, and lossless state serialization helpers for ``ClaudeStatusLineInstaller``.
nonisolated enum ClaudeStatusLineStorage {
    nonisolated struct ManagedState: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let installedAt: String
        let wrapperCommand: String
        let previousStatusLine: JSONValue

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case installedAt = "installed_at"
            case wrapperCommand = "wrapper_command"
            case previousStatusLine = "previous_status_line"
        }

        init(
            schemaVersion: Int,
            installedAt: String,
            wrapperCommand: String,
            previousStatusLine: JSONValue = .null,
        ) {
            self.schemaVersion = schemaVersion
            self.installedAt = installedAt
            self.wrapperCommand = wrapperCommand
            self.previousStatusLine = previousStatusLine
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            installedAt = try container.decode(String.self, forKey: .installedAt)
            wrapperCommand = try container.decode(String.self, forKey: .wrapperCommand)
            previousStatusLine = try container.decode(JSONValue.self, forKey: .previousStatusLine)
        }

        var wrapsExistingCommand: Bool {
            guard case .object(let dictionary) = previousStatusLine,
                case .string(let command) = dictionary["command"]
            else {
                return false
            }
            return !command.isEmpty && command != wrapperCommand
        }
    }

    /// Lossless representation of arbitrary JSON values for preserving `previous_status_line`.
    nonisolated enum JSONValue: Codable, Equatable, Sendable {
        case null
        case bool(Bool)
        case int(Int64)
        case double(Double)
        case string(String)
        case array([Self])
        case object([String: Self])

        init(jsonObject: Any) throws {
            let wrapped = [jsonObject]
            guard JSONSerialization.isValidJSONObject(wrapped) else {
                throw ClaudeIntegrationError.fileOperationFailed("Unsupported JSON value in Claude settings")
            }
            let wrappedData = try JSONSerialization.data(withJSONObject: wrapped)
            let decoded = try JSONDecoder().decode([Self].self, from: wrappedData)
            guard let first = decoded.first else {
                throw ClaudeIntegrationError.fileOperationFailed("Failed to encode JSON value")
            }
            self = first
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let bool = try? container.decode(Bool.self) {
                self = .bool(bool)
            } else if let int = try? container.decode(Int64.self) {
                self = .int(int)
            } else if let double = try? container.decode(Double.self) {
                self = .double(double)
            } else if let string = try? container.decode(String.self) {
                self = .string(string)
            } else if let array = try? container.decode([Self].self) {
                self = .array(array)
            } else if let object = try? container.decode([String: Self].self) {
                self = .object(object)
            } else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null:
                try container.encodeNil()
            case .bool(let value):
                try container.encode(value)
            case .int(let value):
                try container.encode(value)
            case .double(let value):
                try container.encode(value)
            case .string(let value):
                try container.encode(value)
            case .array(let values):
                try container.encode(values)
            case .object(let values):
                try container.encode(values)
            }
        }

        func toJSONObject() throws -> Any {
            let wrappedData = try JSONEncoder().encode([self])
            guard let array = try JSONSerialization.jsonObject(with: wrappedData) as? [Any],
                let first = array.first
            else {
                throw ClaudeIntegrationError.fileOperationFailed("Failed to decode JSON value")
            }
            return first
        }
    }

    static func isFileNotFound(_ error: any Error) -> Bool {
        if let cocoaError = error as? CocoaError {
            if cocoaError.code == .fileReadNoSuchFile || cocoaError.code == .fileNoSuchFile {
                return true
            }
            if let underlying = cocoaError.userInfo[NSUnderlyingErrorKey] as? NSError {
                return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
            }
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT)
    }

    static func readDataIfPresent(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch {
            if isFileNotFound(error) {
                return nil
            }
            throw ClaudeIntegrationError.fileOperationFailed(
                "Could not read \(url.path): \(error.localizedDescription)"
            )
        }
    }

    static func removeFileIfPresent(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if isFileNotFound(error) {
                return
            }
            throw ClaudeIntegrationError.fileOperationFailed(
                "Could not remove \(url.path): \(error.localizedDescription)"
            )
        }
    }

    static func parseSettingsObject(_ data: Data, path: String) throws -> [String: Any] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ClaudeIntegrationError.invalidSettingsJSON(path: path)
        }
        guard let dictionary = parsed as? [String: Any] else {
            throw ClaudeIntegrationError.invalidSettingsJSON(path: path)
        }
        return dictionary
    }

    static func readSettingsObject(at resolvedURL: URL) throws -> [String: Any] {
        guard let data = try readDataIfPresent(at: resolvedURL) else {
            return [:]
        }
        return try parseSettingsObject(data, path: resolvedURL.path)
    }

    static func writeSettingsObject(_ dictionary: [String: Any], to resolvedURL: URL) throws {
        guard JSONSerialization.isValidJSONObject(dictionary) else {
            throw ClaudeIntegrationError.fileOperationFailed(
                "Claude settings could not be serialized as JSON: \(resolvedURL.path)"
            )
        }
        var data = try JSONSerialization.data(
            withJSONObject: dictionary,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes],
        )
        data.append(0x0A)
        let existingPermissions =
            (try? FileManager.default.attributesOfItem(atPath: resolvedURL.path)[.posixPermissions]) as? Int
        try writeAtomically(data, to: resolvedURL, permissions: existingPermissions ?? 0o644)
    }

    /// Follows any symlink chain (including relative symlinks inside symlinked parent directories and
    /// dangling symlinks) so atomic writes replace the real target file without breaking symlinks.
    static func resolveSymlinkDestination(of url: URL) throws -> URL {
        let fileManager = FileManager.default
        var current = url.standardizedFileURL
        for _ in 0..<40 {
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try fileManager.attributesOfItem(atPath: current.path)
            } catch {
                if isFileNotFound(error) {
                    return current
                }
                throw ClaudeIntegrationError.fileOperationFailed(
                    "Could not inspect \(current.path): \(error.localizedDescription)"
                )
            }
            guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else {
                return current
            }
            let destination = try fileManager.destinationOfSymbolicLink(atPath: current.path)
            if destination.hasPrefix("/") {
                current = URL(fileURLWithPath: destination).standardizedFileURL
            } else {
                // Resolve relative symlink targets against the physical parent directory, matching POSIX.
                let physicalParent = current.deletingLastPathComponent().resolvingSymlinksInPath()
                current = physicalParent.appendingPathComponent(destination).standardizedFileURL
            }
        }
        throw ClaudeIntegrationError.symlinkLoop(path: url.path)
    }

    static func writeAtomically(_ data: Data, to destinationURL: URL, permissions: Int) throws {
        let fileManager = FileManager.default
        let directoryURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let tempURL = directoryURL.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: tempURL.path)
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(
                    destinationURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly,
                )
            } else {
                try fileManager.moveItem(at: tempURL, to: destinationURL)
            }
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: destinationURL.path)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw ClaudeIntegrationError.fileOperationFailed(
                "Could not write \(destinationURL.path): \(error.localizedDescription)"
            )
        }
    }
}
