import SwiftUI

enum SettingsCalloutTone {
    case info
    case warning
    case error

    var iconName: String {
        switch self {
        case .info:
            "info.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .error:
            "exclamationmark.circle.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .info:
            .accentColor
        case .warning:
            .orange
        case .error:
            .red
        }
    }
}

struct SettingsCalloutView<ActionContent: View>: View {
    let tone: SettingsCalloutTone
    let message: String
    let title: String?
    let codeSnippet: String?
    private let actionContent: ActionContent

    @Environment(\.colorScheme) private var colorScheme

    init(
        tone: SettingsCalloutTone,
        message: String,
        title: String? = nil,
        codeSnippet: String? = nil,
        @ViewBuilder action: () -> ActionContent,
    ) {
        self.tone = tone
        self.message = message
        self.title = title
        self.codeSnippet = codeSnippet
        actionContent = action()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerContent
            actionContent
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tone.tintColor.opacity(colorScheme == .dark ? 0.16 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tone.tintColor.opacity(0.30), lineWidth: 0.5)
        )
    }

    private var headerContent: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone.iconName)
                .font(.subheadline)
                .foregroundStyle(tone.tintColor)
                .padding(.top, 1)
                .accessibilityHidden(true)

            textContent
        }
    }

    private var textContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Text(message)
                .font(.callout)
                .foregroundStyle(title == nil ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let codeSnippet {
                Text(codeSnippet)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }
        }
    }
}

extension SettingsCalloutView where ActionContent == EmptyView {
    init(
        tone: SettingsCalloutTone,
        message: String,
        title: String? = nil,
        codeSnippet: String? = nil,
    ) {
        self.init(tone: tone, message: message, title: title, codeSnippet: codeSnippet) {
            EmptyView()
        }
    }
}
