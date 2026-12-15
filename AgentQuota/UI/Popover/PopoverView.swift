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
        PopoverChromeLayout(maxMinimumHeight: Self.maxPopoverHeight) {
            headerBar
            Divider()
            contentMeasurementView
            contentDisplayView
            Divider()
            footerBar
        }
        .frame(width: Self.popoverWidth)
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

    static let popoverWidth: CGFloat = 352
    static let maxPopoverHeight: CGFloat = 720

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("AgentQuota")
                    .font(.headline)
                    .foregroundStyle(.primary)

                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            refreshButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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

    private var refreshButton: some View {
        Button {
            Task {
                await viewModel.refreshAll()
            }
        } label: {
            Group {
                if isShowingHeaderRefresh {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .disabled(isShowingHeaderRefresh || viewModel.agentStates.isEmpty)
        .keyboardShortcut("r", modifiers: .command)
        .help("Refresh All (⌘R)")
        .accessibilityLabel("Refresh All")
    }

    @ViewBuilder private var contentMeasurementView: some View {
        Group {
            if viewModel.agentStates.isEmpty {
                emptyStateView
            } else {
                agentCardsList
            }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var contentDisplayView: some View {
        if viewModel.agentStates.isEmpty {
            emptyStateView
        } else {
            ScrollView(.vertical) {
                agentCardsList
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var agentCardsList: some View {
        VStack(spacing: 10) {
            ForEach(viewModel.agentStates) { state in
                AgentQuotaCardView(
                    state: state,
                    descriptor: viewModel.descriptor(for: state.agentID),
                    now: viewModel.now,
                    onOpenSettings: triggerOpenSettings,
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(spacing: 3) {
                Text("No Agents Enabled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("Enable one or more agents in Settings to monitor their quota.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button("Open Settings…", action: triggerOpenSettings)
                .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button(action: triggerOpenSettings) {
                Label("Settings…", systemImage: "gearshape")
                    .font(.callout)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)

            Spacer()

            Button("Quit") {
                viewModel.quit()
            }
            .font(.callout)
            .buttonStyle(.borderless)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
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

/// Reports the content's natural height (up to `maxMinimumHeight`) on zero or infinite height
/// probes so `MenuBarExtra(.window)` does not collapse the scroll view to zero height.
private struct PopoverChromeLayout: Layout {
    let maxMinimumHeight: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) -> CGSize {
        guard subviews.count == 6 else { return .zero }
        let width = proposal.width
        let widthProposal = ProposedViewSize(width: width, height: nil)
        let headerSize = subviews[0].sizeThatFits(widthProposal)
        let topDividerSize = subviews[1].sizeThatFits(widthProposal)
        let naturalContentSize = subviews[2].sizeThatFits(widthProposal)
        let bottomDividerSize = subviews[4].sizeThatFits(widthProposal)
        let footerSize = subviews[5].sizeThatFits(widthProposal)

        let totalNaturalHeight =
            headerSize.height + topDividerSize.height + naturalContentSize.height
            + bottomDividerSize.height + footerSize.height
        let resolvedWidth = width ?? max(headerSize.width, naturalContentSize.width, footerSize.width)

        let resolvedHeight: CGFloat =
            if let proposedHeight = proposal.height {
                if proposedHeight <= 0 || !proposedHeight.isFinite {
                    min(totalNaturalHeight, maxMinimumHeight)
                } else {
                    min(totalNaturalHeight, proposedHeight)
                }
            } else {
                totalNaturalHeight
            }
        return CGSize(width: resolvedWidth, height: resolvedHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout (),
    ) {
        guard subviews.count == 6 else { return }
        let widthProposal = ProposedViewSize(width: bounds.width, height: nil)
        let headerHeight = subviews[0].sizeThatFits(widthProposal).height
        let topDividerHeight = subviews[1].sizeThatFits(widthProposal).height
        let bottomDividerHeight = subviews[4].sizeThatFits(widthProposal).height
        let footerHeight = subviews[5].sizeThatFits(widthProposal).height

        let chromeHeight = headerHeight + topDividerHeight + bottomDividerHeight + footerHeight
        let contentHeight = max(0, bounds.height - chromeHeight)

        var y = bounds.minY
        subviews[0]
            .place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: ProposedViewSize(width: bounds.width, height: headerHeight),
            )
        y += headerHeight

        subviews[1]
            .place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: ProposedViewSize(width: bounds.width, height: topDividerHeight),
            )
        y += topDividerHeight

        let contentProposal = ProposedViewSize(width: bounds.width, height: contentHeight)
        subviews[2].place(at: CGPoint(x: bounds.minX, y: y), proposal: contentProposal)
        subviews[3].place(at: CGPoint(x: bounds.minX, y: y), proposal: contentProposal)
        y += contentHeight

        subviews[4]
            .place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: ProposedViewSize(width: bounds.width, height: bottomDividerHeight),
            )
        y += bottomDividerHeight

        subviews[5]
            .place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: ProposedViewSize(width: bounds.width, height: footerHeight),
            )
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
