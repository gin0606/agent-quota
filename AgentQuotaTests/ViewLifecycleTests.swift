import AppKit
import Foundation
import Observation
import SwiftUI
import Testing

@testable import AgentQuota

@MainActor
struct ViewLifecycleTests {
    @Test func popoverViewUpdatesNowRefreshesOnlyPassiveProvidersOnAppearAndTicksClock() async throws {
        let initialDate = PreviewFixtures.referenceDate
        let clock = MutableLifecycleClock(now: initialDate)

        let polledCalls = LockedValue(0)
        let passiveCalls = LockedValue(0)
        let polledProvider = FakeProvider("polled-cli", sourceKind: .polled) {
            polledCalls.update { $0 += 1 }
            return .failure(.notInstalled)
        }
        let passiveProvider = FakeProvider("passive-agent", sourceKind: .passive) {
            passiveCalls.update { $0 += 1 }
            return .failure(.waitingForData)
        }

        let registry = ProviderRegistry(providers: [polledProvider, passiveProvider])
        let store = SettingsStore(registeredAgentIDs: registry.descriptors.map(\.id))
        let coordinator = QuotaCoordinator(registry: registry, settingsStore: store, clock: clock)
        let viewModel = PopoverViewModel(coordinator: coordinator, clock: clock)

        let appearDate = initialDate.addingTimeInterval(120)
        clock.setNow(appearDate)

        let window = makeOffscreenHostWindow(
            for: PopoverView(viewModel: viewModel, clockTickInterval: .milliseconds(30))
        )
        defer {
            window.orderOut(nil)
            window.close()
        }

        try await waitUntil("popover appear completes passive refresh") {
            let passiveState = viewModel.agentStates.first { $0.agentID == AgentID(rawValue: "passive-agent") }
            return passiveCalls.value == 1
                && passiveState?.isRefreshing == false
                && passiveState?.issue == .waitingForData
                && viewModel.now >= appearDate
        }
        #expect(polledCalls.value == 0)

        let firstTickDate = appearDate.addingTimeInterval(60)
        clock.setNow(firstTickDate)
        try await waitUntil("popover first periodic clock tick updates now") {
            viewModel.now == firstTickDate
        }

        let secondTickDate = firstTickDate.addingTimeInterval(60)
        clock.setNow(secondTickDate)
        try await waitUntil("popover second periodic clock tick updates now") {
            viewModel.now == secondTickDate
        }
        #expect(passiveCalls.value == 1)
        #expect(polledCalls.value == 0)
    }

    @Test func popoverViewRefreshesPassiveProvidersOnlyOnReopenToKeyState() async throws {
        let initialDate = PreviewFixtures.referenceDate
        let reopenStartDate = initialDate.addingTimeInterval(300)
        let reopenFinishDate = initialDate.addingTimeInterval(305)
        let fixture = makePopoverLifecycleFixture(initialDate: initialDate) { callIndex, clock in
            if callIndex == 2 {
                clock.setNow(reopenFinishDate)
            }
        }
        let activeStateBox = ControlActiveStateBox(state: .inactive)

        let window = makeOffscreenHostWindow(
            for: ControlActiveStateHost(box: activeStateBox) {
                PopoverView(viewModel: fixture.viewModel, clockTickInterval: .seconds(600))
            }
        )
        defer {
            window.orderOut(nil)
            window.close()
        }

        try await waitUntil("initial passive refresh finishes") {
            let passiveState = fixture.viewModel.agentStates.first { $0.agentID == AgentID(rawValue: "passive-agent") }
            return fixture.passiveCalls.value == 1 && passiveState?.isRefreshing == false
        }

        fixture.clock.setNow(reopenStartDate)
        activeStateBox.state = .key

        try await waitUntil("reopening popover to key state finishes passive refresh and trailing now update") {
            let passiveState = fixture.viewModel.agentStates.first { $0.agentID == AgentID(rawValue: "passive-agent") }
            return fixture.passiveCalls.value == 2
                && passiveState?.isRefreshing == false
                && fixture.viewModel.now == reopenFinishDate
        }
        #expect(fixture.polledCalls.value == 0)

        let closeDate = reopenFinishDate.addingTimeInterval(300)
        fixture.clock.setNow(closeDate)
        activeStateBox.state = .inactive
        try await Task.sleep(for: .milliseconds(50))

        #expect(fixture.passiveCalls.value == 2)
        #expect(fixture.viewModel.now == reopenFinishDate)
        #expect(fixture.polledCalls.value == 0)
    }

    @Test func popoverViewDoesNotCollapseUnderMenuBarExtraSizingProbes() {
        let rootView = PopoverView(
            viewModel: PreviewFixtures.populatedPopoverViewModel(),
            autoRefreshOnAppear: false,
        )
        .frame(maxHeight: PopoverView.maxPopoverHeight)

        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]

        let minSize = controller.sizeThatFits(in: CGSize(width: PopoverView.popoverWidth, height: 0))
        let idealSize = controller.sizeThatFits(
            in: CGSize(width: PopoverView.popoverWidth, height: PopoverView.maxPopoverHeight)
        )
        let fittingSize = controller.view.fittingSize

        #expect(minSize.height > 250, "Expected non-collapsed min height, got \(minSize.height)")
        #expect(minSize.height <= PopoverView.maxPopoverHeight)
        #expect(idealSize.height > 250, "Expected non-collapsed ideal height, got \(idealSize.height)")
        #expect(idealSize.height <= PopoverView.maxPopoverHeight)
        #expect(fittingSize.height > 250, "Expected non-collapsed fittingSize height, got \(fittingSize.height)")
        #expect(fittingSize.height <= PopoverView.maxPopoverHeight)

        let tallRootView = PopoverView(
            viewModel: PreviewFixtures.setupIssuesPopoverViewModel(),
            autoRefreshOnAppear: false,
        )
        .frame(maxHeight: PopoverView.maxPopoverHeight)
        let tallController = NSHostingController(rootView: tallRootView)
        tallController.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]

        let tallMinSize = tallController.sizeThatFits(in: CGSize(width: PopoverView.popoverWidth, height: 0))
        #expect(tallMinSize.height > 250)
        #expect(tallMinSize.height <= PopoverView.maxPopoverHeight)
    }

    private func makePopoverLifecycleFixture(
        initialDate: Date,
        onPassiveFetch: (@Sendable (Int, MutableLifecycleClock) -> Void)? = nil,
    ) -> PopoverLifecycleFixture {
        let clock = MutableLifecycleClock(now: initialDate)
        let polledCalls = LockedValue(0)
        let passiveCalls = LockedValue(0)
        let polledProvider = FakeProvider("polled-cli", sourceKind: .polled) {
            polledCalls.update { $0 += 1 }
            return .failure(.notInstalled)
        }
        let passiveProvider = FakeProvider("passive-agent", sourceKind: .passive) {
            var count = 0
            passiveCalls.update { value in
                value += 1
                count = value
            }
            onPassiveFetch?(count, clock)
            return .failure(.waitingForData)
        }
        let registry = ProviderRegistry(providers: [polledProvider, passiveProvider])
        let store = SettingsStore(registeredAgentIDs: registry.descriptors.map(\.id))
        let coordinator = QuotaCoordinator(registry: registry, settingsStore: store, clock: clock)
        let viewModel = PopoverViewModel(coordinator: coordinator, clock: clock)
        return PopoverLifecycleFixture(
            viewModel: viewModel,
            clock: clock,
            polledCalls: polledCalls,
            passiveCalls: passiveCalls,
        )
    }

    @Test func settingsViewReloadsExternalStateOnAppearAndApplicationActivation() async throws {
        let loginItem = LifecycleLoginItemController(status: .notRegistered)
        let claude = LifecycleClaudeIntegration(statusValue: .notInstalled)
        let store = SettingsStore(registeredAgentIDs: PreviewFixtures.sampleDescriptors.map(\.id))
        let viewModel = SettingsViewModel(
            settingsStore: store,
            descriptors: PreviewFixtures.sampleDescriptors,
            loginItemController: loginItem,
            claudeIntegration: claude,
            initialClaudeIntegrationStatus: .notInstalled,
        )

        loginItem.setStatus(.requiresApproval)
        claude.setStatus(.installed(wrapsExistingCommand: true))

        let window = makeOffscreenHostWindow(for: SettingsView(viewModel: viewModel))
        defer {
            window.orderOut(nil)
            window.close()
        }

        try await waitUntil("settings appear reloads external state") {
            claude.statusCalls.value >= 1
                && viewModel.loginItemStatus == .requiresApproval
                && viewModel.claudeIntegrationStatus == .installed(wrapsExistingCommand: true)
        }

        let callsAfterAppear = claude.statusCalls.value
        loginItem.setStatus(.enabled)
        claude.setStatus(.externallyModified(currentCommand: "npx custom-line"))

        NotificationCenter.default.post(
            name: NSApplication.didBecomeActiveNotification,
            object: NSApplication.shared,
        )

        try await waitUntil("settings reloads external state when app becomes active") {
            claude.statusCalls.value > callsAfterAppear
                && viewModel.loginItemStatus == .enabled
                && viewModel.claudeIntegrationStatus == .externallyModified(currentCommand: "npx custom-line")
        }
    }

    private func makeOffscreenHostWindow<V: View>(for view: V) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.isReleasedWhenClosed = false
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = window.contentRect(forFrameRect: window.frame)
        window.contentView = hostingView
        window.orderBack(nil)
        hostingView.layoutSubtreeIfNeeded()
        return window
    }
}

@MainActor
private struct PopoverLifecycleFixture {
    let viewModel: PopoverViewModel
    let clock: MutableLifecycleClock
    let polledCalls: LockedValue<Int>
    let passiveCalls: LockedValue<Int>
}

@Observable
private final class ControlActiveStateBox {
    var state: ControlActiveState

    init(state: ControlActiveState) {
        self.state = state
    }
}

private struct ControlActiveStateHost<Content: View>: View {
    let box: ControlActiveStateBox
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .environment(\.controlActiveState, box.state)
    }
}

private final class MutableLifecycleClock: WallClock, @unchecked Sendable {
    private let current: LockedValue<Date>

    init(now: Date) {
        current = LockedValue(now)
    }

    nonisolated var now: Date {
        current.value
    }

    nonisolated func setNow(_ date: Date) {
        current.set(date)
    }

    nonisolated func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

private final class LifecycleLoginItemController: LoginItemControlling, @unchecked Sendable {
    private let currentStatus: LockedValue<LoginItemStatus>

    init(status: LoginItemStatus) {
        currentStatus = LockedValue(status)
    }

    nonisolated var status: LoginItemStatus {
        currentStatus.value
    }

    nonisolated func setStatus(_ newStatus: LoginItemStatus) {
        currentStatus.set(newStatus)
    }

    nonisolated func register() {
        // No-op in lifecycle test.
    }

    nonisolated func unregister() {
        // No-op in lifecycle test.
    }

    nonisolated func openSystemSettings() {
        // No-op in lifecycle test.
    }
}

private final class LifecycleClaudeIntegration: ClaudeIntegrationControlling, @unchecked Sendable {
    let statusCalls = LockedValue(0)
    private let currentStatus: LockedValue<ClaudeIntegrationStatus>

    init(statusValue: ClaudeIntegrationStatus) {
        currentStatus = LockedValue(statusValue)
    }

    nonisolated func setStatus(_ newStatus: ClaudeIntegrationStatus) {
        currentStatus.set(newStatus)
    }

    @concurrent
    func status() async -> ClaudeIntegrationStatus {
        statusCalls.update { $0 += 1 }
        return currentStatus.value
    }

    @concurrent
    func install() async -> ClaudeIntegrationStatus {
        currentStatus.value
    }

    @concurrent
    func uninstall() async -> ClaudeIntegrationUninstallResult {
        .restoredSettings
    }
}
