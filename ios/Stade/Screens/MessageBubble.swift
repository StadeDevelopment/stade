import StadeKit
import StadeUI
import SwiftUI

struct MessageQuote: Equatable {
    let id: String?
    let author: String
    let text: String
}

struct MessageBubble: View {
    static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    static let doubleTapReaction = "❤️"

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var showsPhoto = false
    let message: ChatMessage
    let nickname: String
    let quote: MessageQuote?
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onQuote: (String) -> Void

    var body: some View {
        let text = model.strings.body(of: message.content)
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                if let quote { quoted(quote) }
                if message.content.isPicture {
                    PhotoView(message: message, maximumEdge: PhotoView.bubbleEdge)
                        .frame(maxWidth: 260, maxHeight: 320)
                        .clipShape(RoundedRectangle(cornerRadius: StadeRadius.medium))
                        .onTapGesture { showsPhoto = true }
                    if !message.content.caption.isEmpty { Text(message.content.caption) }
                } else {
                    Text(text)
                }
            }
            .foregroundStyle(message.isOutgoing ? palette.onPrimary.color : palette.onBackground.color)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                message.isOutgoing ? palette.primary.color : palette.surfaceContainerHigh.color,
                in: RoundedRectangle(cornerRadius: StadeRadius.field)
            )
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: StadeRadius.field))
            .contextMenu { menu }
            .onTapGesture(count: 2) { onReact(Self.doubleTapReaction) }
            if !reactions.isEmpty { reactionRow }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { footer }
                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 2) { footer }
            }
            .font(.caption2)
            .foregroundStyle(palette.onSurfaceVariant.color)
        }
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        .padding(message.isOutgoing ? .leading : .trailing, 48)
        .fullScreenCover(isPresented: $showsPhoto) { PhotoScreen(message: message) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(text))
        .accessibilityIdentifier("message")
        .accessibilityActions {
            Button(model.strings(.reply), action: onReply)
            if message.content.isPicture { Button(model.strings(.messagePhotoOpen)) { showsPhoto = true } }
            if let copied { Button(model.strings(.copyMessage)) { model.copy(copied) } }
            ForEach(Self.quickReactions, id: \.self) { emoji in Button(reactionTitle(emoji)) { onReact(emoji) } }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 4) {
            if message.vanishes { Image(systemName: "timer") }
            Text(time)
        }
        if let status { Label(model.strings(status.text), systemImage: status.symbol) }
    }

    @ViewBuilder private var menu: some View {
        ControlGroup {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button { onReact(emoji) } label: { Text(emoji) }.accessibilityLabel(reactionTitle(emoji))
            }
        }
        .controlGroupStyle(.palette)
        Button(action: onReply) { Label(model.strings(.reply), systemImage: "arrowshape.turn.up.left") }
        if let copied { Button { model.copy(copied) } label: { Label(model.strings(.copyMessage), systemImage: "doc.on.doc") } }
    }

    private var copied: String? {
        guard message.content.isPicture else { return model.strings.body(of: message.content) }
        return message.content.caption.isEmpty ? nil : message.content.caption
    }

    private func quoted(_ quote: MessageQuote) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(.foreground.opacity(0.5)).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                if !quote.author.isEmpty { Text(quote.author).font(StadeFont.label) }
                Text(quote.text).font(StadeFont.bodySmall).lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .opacity(0.85)
        .onTapGesture { if let id = quote.id { onQuote(id) } }
    }

    private var reactions: [String] { [message.peerReaction, message.ownReaction].compactMap { $0.map(Self.shown) } }

    private var reactionRow: some View {
        HStack(spacing: 4) {
            ForEach(Array(reactions.enumerated()), id: \.offset) { _, emoji in
                Text(emoji)
                    .font(StadeFont.bodySmall)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.surfaceContainerHighest.color, in: Capsule())
            }
        }
    }

    private static func shown(_ emoji: String) -> String { String(emoji.prefix(3)) }

    private func reactionTitle(_ emoji: String) -> String {
        model.strings(message.ownReaction == emoji ? .removeReaction : .reactWith, emoji)
    }

    private func label(_ text: String) -> String {
        var parts = [model.strings(.saidBy, message.isOutgoing ? model.strings(.you) : nickname, text)]
        if let quote { parts.append(quote.id == nil ? quote.text : model.strings(.answered, quote.author, quote.text)) }
        if let reaction = message.ownReaction { parts.append(model.strings(.youReacted, Self.shown(reaction))) }
        if let reaction = message.peerReaction { parts.append(model.strings(.theyReacted, nickname, Self.shown(reaction))) }
        if message.vanishes { parts.append(model.strings(.vanishes)) }
        parts.append(time)
        if let status { parts.append(model.strings(status.text)) }
        return parts.joined(separator: ", ")
    }

    private var time: String {
        Date(timeIntervalSince1970: Double(message.timestamp) / 1000)
            .formatted(.dateTime.day().month().hour().minute().locale(model.language.locale))
    }

    private var status: (text: TextKey, symbol: String)? {
        switch message.state {
        case .waitingForSession, .sealed: (.messageNotSent, "clock")
        case .delivered: (.messageDelivered, "checkmark")
        case .received: nil
        }
    }
}
