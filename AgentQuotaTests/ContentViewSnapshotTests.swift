import SnapshotTesting
import SwiftUI
import Testing

@testable import AgentQuota

@Suite(.snapshots)
@MainActor
struct ContentViewSnapshotTests {
    @Test func contentViewLight() {
        let view = makeSnapshotHostView(ContentView(), colorScheme: .light)
        assertSnapshot(of: view, as: .image)
    }

    @Test func contentViewDark() {
        let view = makeSnapshotHostView(ContentView(), colorScheme: .dark)
        assertSnapshot(of: view, as: .image)
    }
}
