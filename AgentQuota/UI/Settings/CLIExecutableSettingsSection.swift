import AppKit
import Foundation
import SwiftUI

struct CLIExecutableSettingsSection: View {
    let viewModel: SettingsViewModel

    var body: some View {
        if !viewModel.cliAgents.isEmpty {
            Section("CLI Executables") {
                ForEach(viewModel.cliAgents) { agent in
                    CLIExecutablePathRow(agent: agent) { path in
                        viewModel.setExecutablePath(path, for: agent.id)
                    }
                }

                Text("Leave a path blank to locate the executable automatically via PATH and standard directories.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Coordinates draft editing, normalization, focus-loss commit, and browse panel directory resolution
/// for a single CLI executable path row.
nonisolated struct CLIExecutablePathDraft: Equatable, Sendable {
    var text: String
    var isFocused = false
    var isBrowsing = false

    init(storedPath: String?) {
        text = storedPath ?? ""
    }

    var hasCustomPath: Bool {
        AppSettings.normalizedExecutablePath(text) != nil
    }

    mutating func syncFromStored(_ storedPath: String?) {
        guard !isFocused, !isBrowsing else { return }
        let syncedValue = storedPath ?? ""
        if text != syncedValue {
            text = syncedValue
        }
    }

    /// Normalizes the draft text to match persisted form and returns the value to commit only when changed.
    mutating func commitIfChanged(storedPath: String?) -> String?? {
        let normalizedDraft = AppSettings.normalizedExecutablePath(text)
        text = normalizedDraft ?? ""
        guard normalizedDraft != storedPath else { return nil }
        return .some(normalizedDraft)
    }

    /// Suppresses focus-loss commits while the file open panel is active so cancelling Browse never saves partial edits.
    mutating func commitOnFocusLoss(storedPath: String?) -> String?? {
        guard !isBrowsing else { return nil }
        return commitIfChanged(storedPath: storedPath)
    }

    mutating func cancelBrowse(storedPath: String?) {
        text = storedPath ?? ""
    }

    mutating func reset(storedPath: String?) -> String?? {
        text = ""
        guard storedPath != nil else { return nil }
        return .some(nil)
    }

    mutating func applySelectedPath(_ selectedPath: String, storedPath: String?) -> String?? {
        text = selectedPath
        return commitIfChanged(storedPath: storedPath)
    }

    static func initialBrowseDirectoryURL(
        for draftText: String,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path,
        isDirectory: (String) -> Bool = Self.defaultIsDirectory,
    ) -> URL? {
        guard let currentPath = AppSettings.normalizedExecutablePath(draftText) else { return nil }
        if currentPath == "~" || currentPath == "~/" {
            return URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
        }
        let expanded: String
        if currentPath.hasPrefix("~/") {
            expanded = homeDirectoryPath + String(currentPath.dropFirst())
        } else if currentPath.hasPrefix("/") {
            expanded = currentPath
        } else {
            return nil
        }
        if expanded.hasSuffix("/") || isDirectory(expanded) {
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return URL(fileURLWithPath: expanded).deletingLastPathComponent()
    }

    private static func defaultIsDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}

private struct CLIExecutablePathRow: View {
    let agent: AgentSettingItem
    let onCommitPath: (String?) -> Void

    @State private var draft: CLIExecutablePathDraft
    @FocusState private var isFieldFocused: Bool

    init(
        agent: AgentSettingItem,
        onCommitPath: @escaping (String?) -> Void,
    ) {
        self.agent = agent
        self.onCommitPath = onCommitPath
        _draft = State(initialValue: CLIExecutablePathDraft(storedPath: agent.executablePath))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow
            inputRow
        }
        .onDisappear {
            commitDraft()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(agent.displayName)
                .font(.body.weight(.medium))

            Spacer()

            if draft.hasCustomPath {
                Button("Reset") {
                    if let committed = draft.reset(storedPath: agent.executablePath) {
                        onCommitPath(committed)
                    }
                }
                .buttonStyle(.link)
                .controlSize(.small)
                .accessibilityLabel("Reset \(agent.displayName) executable path")
            }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("", text: $draft.text, prompt: Text(placeholderText))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .font(.callout.monospaced())
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    commitDraft()
                }
                .onChange(of: isFieldFocused) { _, focused in
                    draft.isFocused = focused
                    if !focused, let committed = draft.commitOnFocusLoss(storedPath: agent.executablePath) {
                        onCommitPath(committed)
                    }
                }
                .onChange(of: agent.executablePath) { _, updatedPath in
                    draft.syncFromStored(updatedPath)
                }
                .accessibilityLabel("\(agent.displayName) executable path")

            Button("Browse…") {
                browseForExecutable()
            }
            .controlSize(.regular)
            .accessibilityLabel("Browse for \(agent.displayName) executable")
        }
    }

    private var placeholderText: String {
        if let defaultName = agent.defaultExecutableName {
            return "Automatic (\(defaultName))"
        }
        return "Automatic"
    }

    private func commitDraft() {
        if let committed = draft.commitIfChanged(storedPath: agent.executablePath) {
            onCommitPath(committed)
        }
    }

    private func browseForExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Select \(agent.displayName) Executable"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.resolvesAliases = false
        panel.directoryURL = CLIExecutablePathDraft.initialBrowseDirectoryURL(for: draft.text)

        draft.isBrowsing = true
        defer { draft.isBrowsing = false }

        if panel.runModal() == .OK, let selectedURL = panel.url {
            if let committed = draft.applySelectedPath(selectedURL.path, storedPath: agent.executablePath) {
                onCommitPath(committed)
            }
        } else {
            draft.cancelBrowse(storedPath: agent.executablePath)
        }
    }
}
