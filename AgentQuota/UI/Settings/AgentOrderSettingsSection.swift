import Foundation
import SwiftUI

struct AgentOrderSettingsSection: View {
    let viewModel: SettingsViewModel

    var body: some View {
        Section("Agents") {
            let items = viewModel.agents
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                agentRow(item: item, index: index, totalCount: items.count)
            }

            Text("Enabled agents appear in the menu bar popover in the order shown above.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func agentRow(item: AgentSettingItem, index: Int, totalCount: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(item.isEnabled ? .primary : .secondary)

                Text(sourceKindLabel(for: item.descriptor.sourceKind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            reorderButtons(for: item, index: index, totalCount: totalCount)

            Toggle(isOn: enabledBinding(for: item)) {
                Text("Show \(item.displayName)")
            }
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityLabel("Show \(item.displayName)")
        }
    }

    private func reorderButtons(for item: AgentSettingItem, index: Int, totalCount: Int) -> some View {
        HStack(spacing: 2) {
            Button {
                viewModel.moveAgents(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .help("Move \(item.displayName) up")
            .accessibilityLabel("Move \(item.displayName) up")

            Button {
                viewModel.moveAgents(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(index >= totalCount - 1)
            .help("Move \(item.displayName) down")
            .accessibilityLabel("Move \(item.displayName) down")
        }
    }

    private func enabledBinding(for item: AgentSettingItem) -> Binding<Bool> {
        Binding(
            get: { item.isEnabled },
            set: { viewModel.setAgentEnabled($0, for: item.id) },
        )
    }

    private func sourceKindLabel(for sourceKind: QuotaSourceKind) -> String {
        switch sourceKind {
        case .polled:
            "CLI polling"
        case .passive:
            "Passive integration"
        }
    }
}
