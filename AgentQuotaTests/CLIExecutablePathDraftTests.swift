import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct CLIExecutablePathDraftTests {
    @Test func commitsNormalizedPathOnlyWhenChangedAndConvergesDraftText() {
        var draft = CLIExecutablePathDraft(storedPath: nil)
        #expect(!draft.hasCustomPath)

        draft.text = "   "
        #expect(!draft.hasCustomPath)
        #expect(draft.commitIfChanged(storedPath: nil) == nil)
        #expect(draft.text.isEmpty)

        draft.text = "  /opt/homebrew/bin/codex  "
        #expect(draft.hasCustomPath)
        let firstCommit = draft.commitIfChanged(storedPath: nil)
        #expect(firstCommit == .some("/opt/homebrew/bin/codex"))
        #expect(draft.text == "/opt/homebrew/bin/codex")

        // Re-entering surrounding spaces without changing the normalized path must converge text without committing.
        draft.text = " /opt/homebrew/bin/codex "
        #expect(draft.commitIfChanged(storedPath: "/opt/homebrew/bin/codex") == nil)
        #expect(draft.text == "/opt/homebrew/bin/codex")

        draft.text = "   "
        let clearedCommit = draft.commitIfChanged(storedPath: "/opt/homebrew/bin/codex")
        #expect(clearedCommit == .some(nil))
        #expect(draft.text.isEmpty)
    }

    @Test func suppressesFocusLossCommitWhileBrowsingSoCancelDoesNotSavePartialEdits() {
        var draft = CLIExecutablePathDraft(storedPath: "/usr/local/bin/agy")
        draft.isFocused = true
        draft.text = "/opt/partial"

        draft.isBrowsing = true
        draft.isFocused = false
        #expect(draft.commitOnFocusLoss(storedPath: "/usr/local/bin/agy") == nil)
        #expect(draft.text == "/opt/partial")

        draft.cancelBrowse(storedPath: "/usr/local/bin/agy")
        draft.isBrowsing = false
        #expect(draft.text == "/usr/local/bin/agy")
        #expect(draft.commitOnFocusLoss(storedPath: "/usr/local/bin/agy") == nil)
        #expect(draft.commitIfChanged(storedPath: "/usr/local/bin/agy") == nil)

        let committed = draft.applySelectedPath("/opt/homebrew/bin/agy", storedPath: "/usr/local/bin/agy")
        #expect(committed == .some("/opt/homebrew/bin/agy"))
        #expect(draft.text == "/opt/homebrew/bin/agy")
    }

    @Test func commitsNormalizedChangeOnFocusLossWhenNotBrowsing() {
        var draft = CLIExecutablePathDraft(storedPath: "/usr/local/bin/agy")
        draft.isBrowsing = false
        draft.text = "  /opt/homebrew/bin/agy  "
        #expect(draft.commitOnFocusLoss(storedPath: "/usr/local/bin/agy") == .some("/opt/homebrew/bin/agy"))
        #expect(draft.text == "/opt/homebrew/bin/agy")

        draft.text = "   "
        #expect(draft.commitOnFocusLoss(storedPath: "/opt/homebrew/bin/agy") == .some(nil))
        #expect(draft.text.isEmpty)
    }

    @Test func syncFromStoredRespectsFocusAndBrowsingGuards() {
        var draft = CLIExecutablePathDraft(storedPath: nil)
        draft.isFocused = true
        draft.text = "/in-progress"
        draft.syncFromStored("/external/path")
        #expect(draft.text == "/in-progress")

        draft.isFocused = false
        draft.isBrowsing = true
        draft.syncFromStored("/external/path")
        #expect(draft.text == "/in-progress")

        draft.isBrowsing = false
        draft.syncFromStored("/external/path")
        #expect(draft.text == "/external/path")
    }

    @Test func resetClearsDraftAndCommitsOnlyWhenStoredPathExisted() {
        var draft = CLIExecutablePathDraft(storedPath: nil)
        draft.text = "/unsaved/path"
        #expect(draft.reset(storedPath: nil) == nil)
        #expect(draft.text.isEmpty)

        draft.text = "/saved/path"
        #expect(draft.reset(storedPath: "/saved/path") == .some(nil))
        #expect(draft.text.isEmpty)
    }

    @Test func rejectsEmptyAndRelativePathsForInitialBrowseDirectory() {
        let home = "/Users/example"
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: "", homeDirectoryPath: home) == nil)
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: "   ", homeDirectoryPath: home) == nil)
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: "codex", homeDirectoryPath: home) == nil)
    }

    @Test func resolvesInitialBrowseDirectoryForTildeDirectoriesAndFiles() {
        let home = "/Users/example"
        let fakeDirs: Set<String> = ["/opt/homebrew/bin"]
        let resolve: (String) -> String? = { input in
            CLIExecutablePathDraft.initialBrowseDirectoryURL(
                for: input,
                homeDirectoryPath: home,
                isDirectory: fakeDirs.contains,
            )?
            .path
        }

        #expect(resolve("~") == "/Users/example")
        #expect(resolve("~/") == "/Users/example")
        #expect(resolve("~/.local/bin/agy") == "/Users/example/.local/bin")
        #expect(resolve("/opt/homebrew/bin") == "/opt/homebrew/bin")
        #expect(resolve("/opt/homebrew/bin/") == "/opt/homebrew/bin")
        #expect(resolve("/opt/homebrew/bin/codex") == "/opt/homebrew/bin")
    }

    @Test func detectsRealFilesystemDirectoriesSymlinksAndFilesForInitialBrowseDirectory() throws {
        let tempDir = try TemporaryDirectory()
        let realSubdir = tempDir.url.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: realSubdir, withIntermediateDirectories: true)

        let symlinkDir = tempDir.url.appendingPathComponent("bin-link")
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realSubdir)

        let fileURL = realSubdir.appendingPathComponent("codex")
        try Data().write(to: fileURL)

        let missingFileURL = realSubdir.appendingPathComponent("missing")

        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: realSubdir.path)?.path == realSubdir.path)
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: symlinkDir.path)?.path == symlinkDir.path)
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: "/tmp")?.path == "/tmp")
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: "/private/tmp")?.path == "/private/tmp")
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: fileURL.path)?.path == realSubdir.path)
        #expect(CLIExecutablePathDraft.initialBrowseDirectoryURL(for: missingFileURL.path)?.path == realSubdir.path)
    }
}
