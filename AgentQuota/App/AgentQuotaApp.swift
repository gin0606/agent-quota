//
//  AgentQuotaApp.swift
//  AgentQuota
//
//  Created by gin0606 on 2026/12/06.
//

import SwiftUI

@main
struct AgentQuotaApp: App {
    private let composition: AppComposition

    init() {
        composition = AppComposition()
        composition.start()
    }

    var body: some Scene {
        MenuBarExtra("AgentQuota", systemImage: "gauge.with.dots.needle.67percent") {
            ContentView()
        }
        .menuBarExtraStyle(.window)
    }
}
