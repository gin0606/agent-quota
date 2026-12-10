import Foundation
import Testing

@testable import AgentQuota

@MainActor
struct AppCompositionTests {
    @Test func detectsThatTheseTestsRunInsideATestHost() {
        #expect(AppComposition.isTestHost(environment: ProcessInfo.processInfo.environment))
    }

    @Test func doesNotTreatAnOrdinaryLaunchAsATestHost() {
        #expect(!AppComposition.isTestHost(environment: ["PATH": "/usr/bin:/bin", "HOME": "/Users/someone"]))
    }

    /// Providers that count their fetches instead of running a CLI.
    private func countingProviders(
        _ fetches: LockedValue<Int>
    ) -> @MainActor @Sendable (ExecutableLocator) -> [any QuotaProvider] {
        { _ in
            [
                FakeProvider("agy") {
                    fetches.update { $0 += 1 }
                    return .failure(.notInstalled)
                }
            ]
        }
    }

    @Test func doesNotStartRefreshingInsideATestHost() async throws {
        let fetches = LockedValue(0)
        // Built with the default environment, as the app builds it.
        let composition = AppComposition(makeProviders: countingProviders(fetches))

        composition.start()

        #expect(composition.isTestHost)
        #expect(composition.coordinator.autoRefreshInterval == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetches.value == 0)
    }

    @Test func startsRefreshingOutsideATestHost() async throws {
        let fetches = LockedValue(0)
        let composition = AppComposition(
            environment: ["PATH": "/usr/bin:/bin"],
            makeProviders: countingProviders(fetches),
        )

        composition.start()

        #expect(composition.coordinator.autoRefreshInterval == AppComposition.defaultRefreshInterval)
        try await waitUntil("the first refresh runs") { fetches.value == 1 }
        composition.coordinator.stopAutoRefresh()
    }

    @Test func registersTheAgyProviderByDefault() {
        let composition = AppComposition(environment: ProcessInfo.processInfo.environment)

        #expect(composition.coordinator.descriptors.map(\.id) == [.agy])
    }
}
