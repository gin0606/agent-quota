import SwiftUI

@main
struct AgentQuotaApp: App {
    private let composition: AppComposition

    init() {
        composition = AppComposition()
        composition.start()
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(viewModel: composition.popoverViewModel)
                .frame(maxHeight: PopoverView.maxPopoverHeight)
        } label: {
            switch AppVariant.current {
            case .release:
                Label("AgentQuota", image: .menuBarIcon)
            case .development:
                Label("Dev", image: .menuBarIcon)
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(viewModel: composition.settingsViewModel)
                .frame(
                    minHeight: SettingsView.minWindowHeight,
                    idealHeight: SettingsView.idealWindowHeight,
                    maxHeight: SettingsView.maxWindowHeight,
                )
        }
        .windowResizability(.contentSize)
    }
}
