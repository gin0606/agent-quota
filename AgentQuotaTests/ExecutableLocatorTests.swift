import Foundation
import Testing

@testable import AgentQuota

@Suite(.timeLimit(.minutes(1)))
struct ExecutableLocatorTests {
    private let directory: TemporaryDirectory
    private let tools: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
        tools = try TemporaryDirectory()
    }

    private var toolDirectory: URL {
        tools.url
    }

    private func makeTool(_ name: String = "agy") throws -> URL {
        try tools.makeScript(name, body: "")
    }

    private func locator(
        path: String = "/usr/bin:/bin",
        shell: String = "/usr/bin/false",
        standardDirectories: [String] = [],
    ) -> ExecutableLocator {
        ExecutableLocator(
            configuration: .init(
                environment: ["PATH": path, "SHELL": shell, "HOME": directory.path],
                standardDirectories: standardDirectories,
            )
        )
    }

    @Test func findsToolInInheritedPath() throws {
        let tool = try makeTool()

        let found = locator(path: "/usr/bin:\(toolDirectory.path)").locate("agy")

        #expect(found == .found(tool))
    }

    @Test func findsToolInStandardDirectoriesUnderMinimalPath() throws {
        let tool = try makeTool()

        let found = locator(standardDirectories: ["/nonexistent", toolDirectory.path]).locate("agy")

        #expect(found == .found(tool))
    }

    @Test func prefersInheritedPathOverStandardDirectories() throws {
        let standardDir = try TemporaryDirectory()
        let pathTool = try makeTool("agy")
        _ = try standardDir.makeScript("agy", body: "")

        let found = locator(
            path: toolDirectory.path,
            standardDirectories: [standardDir.path],
        )
        .locate("agy")

        #expect(found == .found(pathTool))
    }

    @Test func liveConfigurationIncludesStandardInstallDirectoriesInOrder() {
        let config = ExecutableLocator.Configuration.live(environment: [
            "HOME": "/tmp/agent-quota-home",
            "PATH": "/usr/bin:/bin",
        ])

        #expect(
            config.standardDirectories == [
                "/tmp/agent-quota-home/.local/bin",
                "/opt/homebrew/bin",
                "/usr/local/bin",
                "/usr/bin",
                "/bin",
            ]
        )
    }

    @Test func findsToolThroughSymlink() throws {
        let tool = try makeTool("agy-real")
        let link = toolDirectory.appendingPathComponent("agy")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)

        let found = locator(standardDirectories: [toolDirectory.path]).locate("agy")

        #expect(found == .found(link))
    }

    @Test func ignoresDirectoriesAndNonExecutableFiles() throws {
        try FileManager.default.createDirectory(
            at: toolDirectory.appendingPathComponent("agy"),
            withIntermediateDirectories: true,
        )
        let plain = toolDirectory.appendingPathComponent("codex")
        try "data".write(to: plain, atomically: true, encoding: .utf8)
        let locator = locator(standardDirectories: [toolDirectory.path])

        #expect(locator.locate("agy") == .notFound)
        #expect(locator.locate("codex") == .notFound)
    }

    @Test func doesNotLaunchLoginShellWhenToolIsMissing() throws {
        let marker = directory.file("shell-launched")
        let fakeShell = try directory.makeScript(
            "zsh",
            body: """
                echo launched > "\(marker.path)"
                printf '%s' "\(toolDirectory.path)"
                """,
        )
        _ = try makeTool()

        let found = locator(shell: fakeShell.path).locate("agy")

        #expect(found == .notFound)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func usesConfiguredCustomPathInsteadOfAutomaticSearch() throws {
        _ = try makeTool("agy")
        let customDir = try TemporaryDirectory()
        let customTool = try customDir.makeScript("my-agy", body: "")

        let found = locator(
            path: toolDirectory.path,
            standardDirectories: [toolDirectory.path],
        )
        .locate("agy", customPath: "  \(customTool.path)  ")

        #expect(found == .found(customTool))
    }

    @Test func expandsTildeInConfiguredCustomPathUsingEnvironmentHome() throws {
        let binDir = directory.url.appendingPathComponent("custom-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let customTool = binDir.appendingPathComponent("agy")
        try "#!/bin/sh\n".write(to: customTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: customTool.path)

        let found = locator().locate("agy", customPath: "~/custom-bin/agy")

        #expect(found == .found(customTool))
    }

    @Test func reportsConfiguredPathNotFoundForMissingDirectoryNonExecutableOrRelativePath() throws {
        _ = try makeTool("agy")
        let plain = directory.file("not-executable")
        try "data".write(to: plain, atomically: true, encoding: .utf8)
        let locator = locator(path: toolDirectory.path, standardDirectories: [toolDirectory.path])

        let missingPath = directory.file("missing-agy").path
        #expect(locator.locate("agy", customPath: missingPath) == .configuredPathNotFound(missingPath))
        #expect(locator.locate("agy", customPath: directory.path) == .configuredPathNotFound(directory.path))
        #expect(locator.locate("agy", customPath: plain.path) == .configuredPathNotFound(plain.path))
        #expect(locator.locate("agy", customPath: "agy") == .configuredPathNotFound("agy"))
    }

    @Test func treatsBlankCustomPathAsAutomaticSearch() throws {
        let tool = try makeTool("agy")

        let found = locator(standardDirectories: [toolDirectory.path]).locate("agy", customPath: "   \n ")

        #expect(found == .found(tool))
    }
}
