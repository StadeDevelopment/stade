import StadeKit
import StadeUI
import SwiftUI

struct ErrorText: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .typography(.bodySmall)
            .foregroundStyle(palette.error.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("error")
    }
}

extension AppModel {
    var torStatus: String {
        if !snapshot.settings.platform.torEnabled { return strings(.localToggleOff) }
        return switch onionState {
        case .off, .suspended: strings(.torOff)
        case .starting(let percent): strings(.torStarting, percent.formatted(.percent.locale(language.locale)))
        case .publishing: strings(.torPublishing)
        case .online: strings(.torReady)
        case .failed: strings(.torFailed)
        }
    }

    var torHint: TextKey? {
        switch onionState {
        case .failed(.clock): .torFailedClock
        case .failed: .torFailedBody
        default: nil
        }
    }
}

extension StadeTexts {
    func remaining(_ seconds: Int) -> String { remaining(seconds: seconds) }

    func duration(_ milliseconds: Int64) -> String {
        switch milliseconds / 3_600_000 {
        case ..<1: self(.vanishDuration30Min)
        case ..<6: self(.vanishDuration1Hour)
        case ..<12: self(.vanishDuration6Hours)
        case ..<24: self(.vanishDuration12Hours)
        default: self(.vanishDuration1Day)
        }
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
        let text = switch preview.kind {
        case .text: preview.text
        case .image: preview.text.isEmpty ? self(.previewPhoto) : self(.messageFrom, self(.previewPhoto), preview.text)
        default: placeholder(preview.kind, caption: preview.text)
        }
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
