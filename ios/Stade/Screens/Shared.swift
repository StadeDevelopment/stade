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
        switch onionState {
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
