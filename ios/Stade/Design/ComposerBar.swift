import StadeUI
import SwiftUI

struct ComposerBar<Emoji: View, Attachment: View, Action: View, Tools: View>: View {
    @Environment(\.stadePalette) private var palette
    @Binding var text: String
    @FocusState.Binding var isWriting: Bool
    let prompt: String
    let identifier: String
    @ViewBuilder var emoji: Emoji
    @ViewBuilder var attachment: Attachment
    @ViewBuilder var action: Action
    @ViewBuilder var tools: Tools

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                field
                action
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            tools
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 0) {
            emoji
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(palette.onSurfaceVariant.color), axis: .vertical)
                .typography(.bodyLarge)
                .lineLimit(1...5)
                .focused($isWriting)
                .padding(.vertical, 16)
                .padding(.leading, Emoji.self == EmptyView.self ? 18 : 0)
                .accessibilityLabel(prompt)
                .accessibilityIdentifier(identifier)
            attachment
        }
        .frame(minHeight: 54)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 27))
        .overlay { RoundedRectangle(cornerRadius: 27).strokeBorder(isWriting ? palette.primary.color : .clear, lineWidth: 1.5) }
        .animation(.easeOut(duration: 0.22), value: isWriting)
    }
}

struct ComposerAction: View {
    @Environment(\.stadePalette) private var palette
    let icon: StadeIcon
    let label: String
    let identifier: String
    let isActive: Bool
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Icon(icon, size: 24)
                .foregroundStyle(isActive ? palette.onPrimary.color : palette.onSurfaceVariant.color)
                .frame(width: 54, height: 54)
                .background(isActive ? palette.primary.color : palette.surfaceContainerHigh.color, in: Circle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
