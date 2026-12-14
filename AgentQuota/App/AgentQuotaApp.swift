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
            Label("AgentQuota", image: .menuBarIcon)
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
