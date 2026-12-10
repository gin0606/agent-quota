import AppKit
import SwiftUI

@MainActor
func makeSnapshotHostView<V: View>(
    _ view: V,
    colorScheme: ColorScheme = .light,
    size: CGSize? = nil,
) -> NSView {
    let appearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
    let appearance = NSAppearance(named: appearanceName)

    let rootView =
        view
        .environment(\.colorScheme, colorScheme)
        .background(Color(nsColor: .windowBackgroundColor))

    let hostingView = NSHostingView(rootView: rootView)
    hostingView.appearance = appearance
    let resolvedSize = size ?? hostingView.fittingSize
    hostingView.frame = CGRect(origin: .zero, size: resolvedSize)
    hostingView.layoutSubtreeIfNeeded()
    return hostingView
}
