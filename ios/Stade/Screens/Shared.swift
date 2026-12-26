import StadeKit
import StadeUI
import SwiftUI

struct Screen<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) { content }
                .frame(maxWidth: 640)
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color)
    }
}

struct Chevron: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.onSurfaceVariant.color)
            .accessibilityHidden(true)
    }
}

struct RowButton<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var systemImage: String?
    var tint: Color?
    var position = GroupPosition.single
    var destructive = false
    var identifier: String?
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Button(action: action) {
            StadeRow(
                title: title, subtitle: subtitle, systemImage: systemImage, imageTint: tint,
                position: position, destructive: destructive, trailing: trailing
            )
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(identifier ?? title)
    }
}

struct FieldText: View {
    let title: String
    @Binding var text: String
    var identifier: String
    var keyboard = UIKeyboardType.default
    var capitalization = TextInputAutocapitalization.never
    var multiline = false
    var isInvalid = false
    var isSecret = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isSecret || !text.isEmpty {
                Text(title).font(StadeFont.label).quiet().accessibilityHidden(true)
            }
            field
                .lineLimit(multiline ? 3...12 : 1...1)
                .keyboardType(keyboard)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .padding(.vertical, 8)
        .modifier(StadeFieldBackground(isInvalid: isInvalid))
    }

    @ViewBuilder private var field: some View {
        if isSecret {
            SecureField("", text: $text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
                .contentShape(.accessibility, Rectangle())
        } else { TextField(title, text: $text, axis: multiline ? .vertical : .horizontal) }
    }
}

struct ErrorText: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .font(StadeFont.bodySmall)
            .foregroundStyle(palette.error.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("error")
    }
}

struct ToggleRow: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var subtitle: String?
    var systemImage: String?
    @Binding var isOn: Bool
    var position = GroupPosition.single
    var identifier: String?

    var body: some View {
        StadeRow(title: title, subtitle: subtitle, systemImage: systemImage, position: position) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(StadeSignal.excellent)
                .accessibilityIdentifier(identifier ?? title)
        }
    }
}

struct ConnectionNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        if model.onionState != .online { notice }
    }

    private var notice: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.torStatus).font(StadeFont.titleSmall)
                Text(model.strings(model.torHint)).font(StadeFont.bodySmall)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "network.slash")
        }
        .foregroundStyle(palette.onSecondaryContainer.color)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.secondaryContainer.color, in: RoundedRectangle(cornerRadius: StadeRadius.large))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("torNotice")
    }
}

extension AppModel {
    var torStatus: String {
        switch onionState {
        case .off, .suspended: strings(.torOff)
        case .starting(let percent): strings(.torStarting, percent.formatted(.percent.locale(language.locale)))
        case .publishing: strings(.torPublishing)
        case .online: strings(.torReady)
        case .failed: strings(.torFailed)
        }
    }

    var torHint: TextKey {
        switch onionState {
        case .failed(.clock): .torFailedClock
        case .failed: .torFailedBody
        default: .torStartingBody
        }
    }
}

extension Localizer {
    func remaining(_ seconds: Int) -> String {
        switch seconds {
        case ..<60: self(.remainingSeconds, seconds)
        case ..<3600: self(.remainingMinutes, (seconds + 59) / 60)
        default: self(.remainingHours, (seconds + 3599) / 3600)
        }
    }

    func duration(_ milliseconds: Int64) -> String {
        let minutes = Int(milliseconds / 60_000)
        return minutes < 60 ? plural(.vanishMinutes, minutes) : plural(.vanishHours, minutes / 60)
    }

    func body(of content: MessageBody) -> String {
        content.kind == .text ? content.content : placeholder(content.kind, caption: content.caption)
    }

    func placeholder(_ kind: MessageKind, caption: String) -> String {
        let name = switch kind {
        case .image: self(.messagePhoto)
        case .video: self(.messageVideo)
        case .voice: self(.messageVoice)
        case .sticker: self(.messageSticker)
        case .text, .unsupported, .control: self(.messageUnsupported)
        }
        return caption.isEmpty ? name : self(.messageFrom, name, caption)
    }

    func preview(_ preview: MessagePreview) -> String {
        let text = preview.kind == .text ? preview.text : placeholder(preview.kind, caption: preview.text)
        return preview.isOutgoing ? self(.preview, text) : text
    }
}

private struct QuietTone: ViewModifier {
    @Environment(\.stadePalette) private var palette

    func body(content: Content) -> some View { content.foregroundStyle(palette.onSurfaceVariant.color) }
}

extension View {
    func quiet() -> some View { modifier(QuietTone()) }

    func tapArea() -> some View { frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
}
