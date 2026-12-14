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
        shellTimeout: Duration = .seconds(2),
    ) -> ExecutableLocator {
        ExecutableLocator(
            configuration: .init(
                environment: ["PATH": path, "SHELL": shell, "HOME": directory.path],
                standardDirectories: standardDirectories,
                shellTimeout: shellTimeout,
            )
        )
    }

    /// A fake login shell that counts its launches and prints `path` the way the locator asks for it.
    private func makeShell(named name: String, printing path: String, extraOutput: String = "") throws -> URL {
        let counter = directory.file("\(name)-launches").path
        return try directory.makeScript(
            name,
            body: """
                echo launched >> "\(counter)"
                printf '%s' "\(extraOutput)"
                printf '__AGENT_QUOTA_PATH_BEGIN__%s__AGENT_QUOTA_PATH_END__' "\(path)"
                printf '%s\\n' "$@" > "\(directory.file("\(name)-arguments").path)"
                """,
        )
    }

    private func launches(of shellName: String) -> Int {
        let text = (try? String(contentsOf: directory.file("\(shellName)-launches"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    private func arguments(of shellName: String) throws -> String {
        try String(contentsOf: directory.file("\(shellName)-arguments"), encoding: .utf8)
    }

    @Test func findsToolInInheritedPath() async throws {
        let tool = try makeTool()

        let found = await locator(path: "/usr/bin:\(toolDirectory.path)").locate("agy")

        #expect(found == .found(tool))
    }

    @Test func findsToolInStandardDirectoriesUnderMinimalPath() async throws {
        let tool = try makeTool()

        let found = await locator(standardDirectories: ["/nonexistent", toolDirectory.path]).locate("agy")

        #expect(found == .found(tool))
    }

    @Test func prefersInheritedPathOverStandardDirectories() async throws {
        let standardDir = try TemporaryDirectory()
        let pathTool = try makeTool("agy")
        _ = try standardDir.makeScript("agy", body: "")

        let found = await locator(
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

    @Test func findsToolThroughSymlink() async throws {
        let tool = try makeTool("agy-real")
        let link = toolDirectory.appendingPathComponent("agy")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)

        let found = await locator(standardDirectories: [toolDirectory.path]).locate("agy")

        #expect(found == .found(link))
    }

    @Test func ignoresDirectoriesAndNonExecutableFiles() async throws {
        try FileManager.default.createDirectory(
            at: toolDirectory.appendingPathComponent("agy"),
            withIntermediateDirectories: true,
        )
        let plain = toolDirectory.appendingPathComponent("codex")
        try "data".write(to: plain, atomically: true, encoding: .utf8)
        let shell = try makeShell(named: "zsh", printing: "/nonexistent")
        let locator = locator(shell: shell.path, standardDirectories: [toolDirectory.path])

        #expect(await locator.locate("agy") == .notFound)
        #expect(await locator.locate("codex") == .notFound)
    }

    @Test func fallsBackToLoginShellPathUnderMinimalPath() async throws {
        let tool = try makeTool()
        let shell = try makeShell(named: "zsh", printing: "/usr/bin:\(toolDirectory.path)", extraOutput: "banner")

        let found = await locator(shell: shell.path).locate("agy")

        #expect(found == .found(tool))
        #expect(
            try arguments(of: "zsh").hasPrefix("-l\n-c\nprintf '%s%s%s' __AGENT_QUOTA_PATH_BEGIN__ \"$PATH\"")
        )
    }

    @Test func usesFishSyntaxForFish() async throws {
        let tool = try makeTool()
        let shell = try makeShell(named: "fish", printing: toolDirectory.path)

        let found = await locator(shell: shell.path).locate("agy")

        #expect(found == .found(tool))
        #expect(
            try arguments(of: "fish")
                .hasPrefix("-l\n-c\nprintf '%s%s%s' __AGENT_QUOTA_PATH_BEGIN__ (string join : $PATH)")
        )
    }

    @Test func asksTheLoginShellOnlyOnceButKeepsLookingInItsPath() async throws {
        let shell = try makeShell(named: "zsh", printing: toolDirectory.path)
        let locator = locator(shell: shell.path)

        async let first = locator.locate("agy")
        async let second = locator.locate("codex")
        #expect(await first == .notFound)
        #expect(await second == .notFound)
        // A tool installed after the first lookup is still found in the remembered PATH.
        let tool = try makeTool()
        #expect(await locator.locate("agy") == .found(tool))

        #expect(launches(of: "zsh") == 1)
    }

    @Test func givesUpOnASlowLoginShell() async throws {
        let shell = try directory.makeScript("zsh", body: "sleep 30")
        let start = ContinuousClock.now

        let found = await locator(shell: shell.path, shellTimeout: .milliseconds(300)).locate("agy")

        #expect(found == .searchIncomplete)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func asksTheLoginShellAgainAfterAFailure() async throws {
        let tool = try makeTool()
        let launches = directory.file("launches").path
        // Fails on the first launch only, like a shell whose startup was interrupted.
        let shell = try directory.makeScript(
            "zsh",
            body: """
                echo launched >> "\(launches)"
                [ "$(wc -l < "\(launches)")" -gt 1 ] || exit 1
                printf '__AGENT_QUOTA_PATH_BEGIN__%s__AGENT_QUOTA_PATH_END__' "\(toolDirectory.path)"
                """,
        )
        let locator = locator(shell: shell.path)

        #expect(await locator.locate("agy") == .searchIncomplete)
        #expect(await locator.locate("agy") == .found(tool))
    }

    @Test func ignoresShellOutputWithoutMarkers() async throws {
        _ = try makeTool()
        let shell = try directory.makeScript("zsh", body: "printf '%s' \"\(toolDirectory.path)\"")

        #expect(await locator(shell: shell.path).locate("agy") == .searchIncomplete)
    }
}
