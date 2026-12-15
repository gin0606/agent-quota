import AppKit
import Foundation
import SwiftUI

struct PopoverView: View {
    let viewModel: PopoverViewModel
    let autoRefreshOnAppear: Bool
    let clockTickInterval: Duration
    let onOpenSettings: (@MainActor () -> Void)?

    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var controlActiveState

    init(
        viewModel: PopoverViewModel,
        autoRefreshOnAppear: Bool = true,
        clockTickInterval: Duration = .seconds(30),
        onOpenSettings: (@MainActor () -> Void)? = nil,
    ) {
        self.viewModel = viewModel
        self.autoRefreshOnAppear = autoRefreshOnAppear
        self.clockTickInterval = clockTickInterval
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            PopoverSlimTopBar(
                subtitle: headerSubtitle,
                isRefreshing: isShowingHeaderRefresh,
                isRefreshDisabled: isShowingHeaderRefresh || viewModel.agentStates.isEmpty,
                onRefresh: triggerRefreshAll,
                onOpenSettings: triggerOpenSettings,
                onQuit: viewModel.quit,
            )
            Divider()
            contentView
        }
        .frame(width: Self.popoverWidth)
        .background(menuKeyboardShortcuts)
        .onKeyPress(.upArrow) {
            viewModel.selectAdjacentAgent(offset: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            viewModel.selectAdjacentAgent(offset: 1)
            return .handled
        }
        .onAppear {
            guard autoRefreshOnAppear else { return }
            viewModel.updateNow()
        }
        .onChange(of: controlActiveState) { oldState, newState in
            guard autoRefreshOnAppear, oldState != .key, newState == .key else { return }
            viewModel.updateNow()
            Task {
                await viewModel.refreshPassiveProviders()
            }
        }
        .task {
            guard autoRefreshOnAppear else { return }
            await viewModel.refreshPassiveProviders()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: clockTickInterval)
                } catch {
                    break
                }
                viewModel.updateNow()
            }
        }
    }

    static let popoverWidth: CGFloat = 484
    static let minSplitContentHeight: CGFloat = 252
    static let maxPopoverHeight: CGFloat = 520

    private var menuKeyboardShortcuts: some View {
        HStack(spacing: 0) {
            Button("Settings…", action: triggerOpenSettings)
                .keyboardShortcut(",", modifiers: .command)
            Button("Quit", action: viewModel.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var isShowingHeaderRefresh: Bool {
        let states = viewModel.agentStates
        guard !states.isEmpty else { return false }
        let hasPolledRefresh = states.contains { state in
            state.isRefreshing && viewModel.descriptor(for: state.agentID)?.sourceKind != .passive
        }
        return hasPolledRefresh || states.allSatisfy(\.isRefreshing)
    }

    private var headerSubtitle: String? {
        if isShowingHeaderRefresh {
            return "Refreshing…"
        }
        guard let lastRefreshedAt = viewModel.lastRefreshedAt else { return nil }
        return QuotaFormatting.timestampDescription(
            for: lastRefreshedAt,
            relativeTo: viewModel.now,
            sourceKind: .polled,
        )
    }

    @ViewBuilder private var contentView: some View {
        if viewModel.agentStates.isEmpty {
            PopoverEmptyStateView(onOpenSettings: triggerOpenSettings)
        } else {
            HStack(alignment: .top, spacing: 0) {
                AgentSidebarView(
                    states: viewModel.agentStates,
                    selectedAgentID: viewModel.selectedAgentID,
                    descriptorForAgent: viewModel.descriptor(for:),
                    now: viewModel.now,
                    onSelect: viewModel.selectAgent(_:),
                )

                Divider()

                if let selectedState = viewModel.selectedAgentState {
                    AgentDetailView(
                        state: selectedState,
                        descriptor: viewModel.descriptor(for: selectedState.agentID),
                        now: viewModel.now,
                        onOpenSettings: triggerOpenSettings,
                    )
                }
            }
            .frame(minHeight: Self.minSplitContentHeight, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func triggerRefreshAll() {
        Task {
            await viewModel.refreshAll()
        }
    }

    private func triggerOpenSettings() {
        if let onOpenSettings {
            onOpenSettings()
        } else {
            NSApplication.shared.activate()
            openSettings()
            NSApplication.shared.activate()
        }
    }
}

#Preview("Populated") {
    PopoverView(
        viewModel: PreviewFixtures.populatedPopoverViewModel(),
        autoRefreshOnAppear: false,
    )
}

#Preview("Loading") {
    PopoverView(
        viewModel: PreviewFixtures.loadingPopoverViewModel(),
        autoRefreshOnAppear: false,
    )
}

#Preview("Mixed Issues") {
    PopoverView(
        viewModel: PreviewFixtures.mixedIssuesPopoverViewModel(),
        autoRefreshOnAppear: false,
    )
}

#Preview("Setup Issues") {
    PopoverView(
        viewModel: PreviewFixtures.setupIssuesPopoverViewModel(),
        autoRefreshOnAppear: false,
    )
}

#Preview("All Disabled") {
    PopoverView(
        viewModel: PreviewFixtures.allDisabledPopoverViewModel(),
        autoRefreshOnAppear: false,
    )
}
