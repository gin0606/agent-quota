//
//  ContentView.swift
//  AgentQuota
//
//  Created by gin0606 on 2026/12/06.
//

import AppKit
import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AgentQuota")
                .font(.headline)

            Divider()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 260)
    }
}

#Preview {
    ContentView()
}
