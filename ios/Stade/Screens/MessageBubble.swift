import StadeKit
import StadeUI
import SwiftUI

struct MessageQuote: Equatable {
    let id: String?
    let author: String
    let text: String
}

struct BubbleMessage: Equatable, Identifiable {
    enum Delivery: Equatable {
        case incoming
        case pending
        case delivered
    }

    struct Sender: Equatable {
        let name: String
        let key: Data
        var picture: Data?
    }

    struct Reaction: Equatable {
        let emoji: String
        let author: String?
    }

    let id: String
    let content: MessageBody
    let timestamp: Int64
    let delivery: Delivery
    var sender: Sender?
    var reactions = [Reaction]()
    var ownReaction: String?
    var vanishes = false

    var isOutgoing: Bool { delivery != .incoming }
}

extension BubbleMessage {
    init(_ message: ChatMessage, from nickname: String) {
        self.init(
            id: message.id, content: message.content, timestamp: message.timestamp,
            delivery: !message.isOutgoing ? .incoming : message.state == .delivered ? .delivered : .pending,
            reactions: message.peerReaction.map { [Reaction(emoji: $0, author: nickname)] } ?? [],
            ownReaction: message.ownReaction, vanishes: message.vanishes
        )
    }
}

struct MessageBubble: View {
    static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    static let doubleTapReaction = "❤️"
    private static let replyDistance: CGFloat = 48
    private static let maximumDrag: CGFloat = 64

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.layoutDirection) private var direction
    @State private var showsPhoto = false
    @State private var drag: CGFloat = 0
    let message: BubbleMessage
    let author: String
    let quote: MessageQuote?
    let isTight: Bool
    let isSelected: Bool
    let isHighlighted: Bool
    let selects: Bool
    let onSelect: () -> Void
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onQuote: (String) -> Void

    private var isOutgoing: Bool { message.isOutgoing }
    private var tone: Color { isOutgoing ? palette.onPrimary.color : palette.onBackground.color }
    private var quiet: Color { tone.opacity(isOutgoing ? 0.75 : 0.55) }

    var body: some View {
        VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 2) {
            content
                .background(isOutgoing ? palette.primary.color : palette.surfaceContainerHighest.color, in: shape)
                .frame(maxWidth: message.content.isPicture ? 240 : 320, alignment: isOutgoing ? .trailing : .leading)
            if !reactions.isEmpty { reactionPill }
        }
        .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
        .offset(x: drag)
        .padding(.top, isTight ? 1 : 6)
        .background(alignment: direction == .leftToRight ? .leading : .trailing) { replyHint }
        .background(tint)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if selects { onSelect() } else { onReact(Self.doubleTapReaction) } }
        .onTapGesture { if selects { onSelect() } else if message.content.isPicture { showsPhoto = true } }
        .onLongPressGesture(minimumDuration: 0.35, perform: onSelect)
        .simultaneousGesture(swipe)
        .sensoryFeedback(.impact, trigger: isSelected) { _, selected in selected }
        .sensoryFeedback(.impact(weight: .light), trigger: drag >= Self.replyDistance) { _, reached in reached }
        .fullScreenCover(isPresented: $showsPhoto) { PhotoScreen(content: message.content) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("message")
        .accessibilityActions { actions }
    }

    @ViewBuilder private var actions: some View {
        Button(model.strings(.reply), action: onReply)
        if message.content.isPicture { Button(model.strings(.messagePhotoOpen)) { showsPhoto = true } }
        if let copied = model.copyableText(message.content) { Button(model.strings(.copyMessage)) { model.copy(copied) } }
        ForEach(Self.quickReactions, id: \.self) { emoji in
            Button(model.strings(message.ownReaction == emoji ? .removeReaction : .reactWith, emoji)) { onReact(emoji) }
        }
    }

    @ViewBuilder private var content: some View {
        switch message.content.kind {
        case .image: picture
        case .text, .video, .voice, .sticker, .unsupported, .control: text
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            senderName
            if let quote { quoted(quote).padding(.bottom, 5) }
            Text(linked(model.strings.body(of: message.content)))
                .typography(.bodyMedium)
                .foregroundStyle(tone)
                .tint(isOutgoing ? tone : palette.primary.color)
                .fixedSize(horizontal: false, vertical: true)
            footer.padding(.top, 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder private var senderName: some View {
        if let sender = message.sender, !isOutgoing, !isTight {
            Text(sender.name).typography(.labelMedium, weight: .semibold).foregroundStyle(palette.primary.color).padding(.bottom, 2)
        }
    }

    private var picture: some View {
        VStack(alignment: .leading, spacing: 0) {
            senderName.padding(.horizontal, 6)
            if let quote { quoted(quote).padding(.bottom, 4) }
            PhotoView(content: message.content, maximumEdge: PhotoView.bubbleEdge)
                .frame(maxWidth: 232, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Group {
                if !message.content.caption.isEmpty {
                    Text(linked(message.content.caption))
                        .typography(.bodyMedium)
                        .foregroundStyle(tone)
                        .tint(isOutgoing ? tone : palette.primary.color)
                        .padding(.top, 4)
                }
                footer.padding(.top, 4).padding(.bottom, 2)
            }
            .padding(.horizontal, 6)
        }
        .padding(4)
    }

    private var footer: some View {
        HStack(spacing: 3) {
            if message.vanishes { Icon(.schedule, size: 11) }
            Text(model.time(of: message.timestamp)).typography(.labelSmall)
            if isOutgoing { DeliveryDots(isDelivered: message.delivery == .delivered, tint: quiet).padding(.leading, 3) }
        }
        .foregroundStyle(quiet)
    }

    private var shape: UnevenRoundedRectangle {
        let top: CGFloat = isTight ? 6 : 18, tail: CGFloat = isTight ? 18 : 4
        return UnevenRoundedRectangle(
            topLeadingRadius: isOutgoing ? 18 : top, bottomLeadingRadius: isOutgoing ? 18 : tail,
            bottomTrailingRadius: isOutgoing ? tail : 18, topTrailingRadius: isOutgoing ? top : 18
        )
    }

    private var tint: Color {
        if isHighlighted { return palette.tertiary.color.opacity(0.28) }
        return isSelected ? palette.primary.color.opacity(0.18) : .clear
    }

    @ViewBuilder private var replyHint: some View {
        if drag > 0 {
            Icon(.reply, size: 20)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .opacity(Double(min(drag / Self.replyDistance, 1)))
                .padding(.horizontal, 12)
        }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard !selects, value.translation.width > abs(value.translation.height) * 1.5 else { return }
                drag = min(value.translation.width, Self.maximumDrag)
            }
            .onEnded { _ in
                if drag >= Self.replyDistance { onReply() }
                withAnimation(.easeOut(duration: 0.18)) { drag = 0 }
            }
    }

    private func quoted(_ quote: MessageQuote) -> some View {
        let accent = isOutgoing ? palette.onPrimary.color : palette.primary.color
        return HStack(spacing: 6) {
            Capsule().fill(accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 0) {
                if !quote.author.isEmpty { Text(quote.author).typography(.labelSmall, weight: .bold).foregroundStyle(accent) }
                Text(quote.text).typography(.bodySmall).foregroundStyle(tone.opacity(0.8))
            }
            .lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isOutgoing ? palette.onPrimary.color.opacity(0.16) : palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 8))
        .onTapGesture { if let id = quote.id { onQuote(id) } }
    }

    private var reactions: [String] { (message.reactions.map(\.emoji) + [message.ownReaction].compactMap { $0 }).map(Self.shown) }

    private var reactionPill: some View {
        Text(reactions.count > 1 ? "\(reactions[0]) \(reactions.count)" : reactions[0])
            .typography(.labelSmall)
            .foregroundStyle(palette.onBackground.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.surfaceContainerHighest.color, in: RoundedRectangle(cornerRadius: 10))
    }

    private static func shown(_ emoji: String) -> String { String(emoji.prefix(3)) }

    private func linked(_ body: String) -> AttributedString {
        var result = AttributedString(body)
        for match in body.matches(of: /https?:\/\/[^\s<>"]+/.ignoresCase()) {
            let address = String(match.output)
            guard let url = URL(string: address), url.host() != nil,
                  let lower = AttributedString.Index(match.range.lowerBound, within: result),
                  let upper = AttributedString.Index(match.range.upperBound, within: result)
            else { continue }
            result[lower..<upper].link = url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }

    private var label: String {
        var parts = [model.strings(.saidBy, isOutgoing ? model.strings(.you) : author, model.strings.body(of: message.content))]
        if let quote { parts.append(quote.id == nil ? quote.text : model.strings(.answered, quote.author, quote.text)) }
        if let reaction = message.ownReaction { parts.append(model.strings(.youReacted, Self.shown(reaction))) }
        for reaction in message.reactions { parts.append(model.strings(.theyReacted, reaction.author ?? author, Self.shown(reaction.emoji))) }
        if message.vanishes { parts.append(model.strings(.vanishes)) }
        parts.append(model.time(of: message.timestamp))
        if isOutgoing { parts.append(model.strings(message.delivery == .delivered ? .messageDelivered : .messageNotSent)) }
        return parts.joined(separator: ", ")
    }
}

private struct DeliveryDots: View {
    let isDelivered: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<2, id: \.self) { _ in
                if isDelivered { Circle().fill(tint) } else { Circle().strokeBorder(tint, lineWidth: 1.2) }
            }
            .frame(width: 6, height: 6)
        }
    }
}

extension AppModel {
    func copyableText(_ content: MessageBody) -> String? {
        let text = content.isPicture ? content.caption : strings.body(of: content)
        return text.isEmpty ? nil : text
    }

    func time(of timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(timestamp) / 1000), calendar = Calendar.current
        let clock = Self.formatted(date, "HH:mm")
        if calendar.isDateInToday(date) { return clock }
        if calendar.isDateInYesterday(date) { return strings(.yesterday, clock) }
        return Self.formatted(date, calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "dd.MM HH:mm" : "dd.MM.yy HH:mm")
    }

    private static func formatted(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
