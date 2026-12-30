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
    var scope = StarScope.direct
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

    init(_ message: GroupMessage, key: Data, memberID: String, names: [String: String]) {
        let isDelivered = message.recipientCount > 0 && message.deliveredCount >= message.recipientCount
        self.init(
            id: message.id, content: message.content, timestamp: message.timestamp,
            delivery: !message.isOutgoing ? .incoming : isDelivered ? .delivered : .pending,
            sender: message.isOutgoing ? nil : Sender(name: message.senderName, key: key), scope: .group,
            reactions: message.reactions.filter { $0.memberID != memberID }.map { Reaction(emoji: $0.emoji, author: names[$0.memberID]) },
            ownReaction: message.reactions.first { $0.memberID == memberID }?.emoji
        )
    }

    init(_ message: StadiumMessage) {
        self.init(
            id: message.id, content: message.content, timestamp: message.timestamp,
            delivery: message.isOutgoing ? .delivered : .incoming, scope: .stadium
        )
    }
}

struct MessageBubble: View {
    static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    static let doubleTapReaction = "❤️"
    private static let replyDistance: CGFloat = 48
    private static let maximumDrag: CGFloat = 64

    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var model
    @Environment(\.chatStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Environment(\.layoutDirection) private var direction
    @State private var showsPhoto = false
    @State private var isReadable = false
    @State private var showsSticker = false
    @State private var preview: LinkPreview?
    @State private var drag: CGFloat = 0
    let message: BubbleMessage
    let author: String
    var quote: MessageQuote?
    var isTight = false
    var isSelected = false
    var isHighlighted = false
    var isStarred = false
    var selects = false
    let player: VoicePlayer
    var loadPreview: ((String) async -> LinkPreview?)?
    let onSelect: () -> Void
    var onReply: (() -> Void)?
    var onReact: ((String) -> Void)?
    var onQuote: (String) -> Void = { _ in }
    var onKeepSticker: ((MessageBody) -> Void)?

    private var kind: MessageKind { message.content.kind }
    private var isOutgoing: Bool { message.isOutgoing }
    private var isBroadcast: Bool { message.scope == .stadium }
    private var side: Alignment { isBroadcast ? .center : isOutgoing ? .trailing : .leading }

    private var fill: Color {
        if isBroadcast { return isOutgoing ? palette.primaryContainer.color : palette.surfaceContainerHigh.color }
        return isOutgoing ? palette.primary.color : palette.surfaceContainerHighest.color
    }

    private var tone: Color {
        guard isOutgoing else { return palette.onBackground.color }
        return isBroadcast ? palette.onPrimaryContainer.color : palette.onPrimary.color
    }

    private var quiet: Color {
        if isBroadcast { return isOutgoing && !kindHasPicture ? tone.opacity(0.6) : palette.onSurfaceVariant.color }
        return tone.opacity(isOutgoing ? 0.75 : 0.55)
    }

    private var kindHasPicture: Bool { kind == .image }
    private var link: Color { isOutgoing ? tone : palette.primary.color }

    private var accessLinks: [LinkSpan] { Self.links(in: message.content) }

    static func links(in content: MessageBody) -> [LinkSpan] {
        guard content.kind == .text else { return [] }
        var known = Set<String>()
        return LinkFinder.links(in: content.content).filter { URL(string: $0.url) != nil && known.insert($0.url).inserted }
    }

    private var payment: MoneroPayment? {
        message.scope == .direct && kind == .text ? MoneroPayment(in: message.content.content) : nil
    }

    var body: some View {
        if kind == .unsupported { UnsupportedBubble(isOutgoing: isOutgoing) } else { row }
    }

    private var row: some View {
        VStack(alignment: side.horizontal, spacing: 2) {
            content.allowsHitTesting(!selects)
            if !reactions.isEmpty { reactionPill }
        }
        .frame(maxWidth: .infinity, alignment: side)
        .offset(x: direction == .leftToRight ? drag : -drag)
        .padding(.top, isBroadcast || !isTight ? 6 : 1)
        .background(alignment: .leading) { replyHint }
        .background(tint)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.35, perform: onSelect)
        .onTapGesture(count: 2) { if selects { onSelect() } else { onReact?(Self.doubleTapReaction) } }
        .onTapGesture { if selects { onSelect() } else { open() } }
        .simultaneousGesture(swipe)
        .sensoryFeedback(.impact, trigger: isSelected) { _, selected in selected }
        .sensoryFeedback(.impact(weight: .light), trigger: drag >= Self.replyDistance) { _, reached in reached }
        .fullScreenCover(isPresented: $showsPhoto) { PhotoScreen(content: message.content) }
        .dialog(isPresented: $showsSticker) { stickerDetails }
        .task(id: message.id) {
            guard kind == .text, let loadPreview, let url = LinkFinder.links(in: message.content.content).first?.url else { return }
            preview = await loadPreview(url)
        }
        .accessibilityElement(children: kind == .voice || kind == .video || payment != nil ? .contain : .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("message")
        .accessibilityActions { actions }
    }

    private func open() {
        if kind == .image, isReadable { showsPhoto = true }
        if kind == .sticker { showsSticker = true }
    }

    private var stickerDetails: some View {
        StickerDetails(
            contents: message.content.attachment, timestamp: message.timestamp, canSave: onKeepSticker != nil,
            onSave: {
                showsSticker = false
                onKeepSticker?(message.content)
            },
            onClose: { showsSticker = false }
        )
    }

    @ViewBuilder private var actions: some View {
        if let onReply { Button(model.strings(.reply), action: onReply) }
        ForEach(accessLinks, id: \.url) { link in if let address = URL(string: link.url) { Button(link.url) { openURL(address) } } }
        if let quote, let target = quote.id { Button(model.strings(.answered, quote.author, quote.text)) { onQuote(target) } }
        Button(strings(.selectMessage), action: onSelect)
        if kind == .image, isReadable { Button(model.strings(.messagePhotoOpen)) { showsPhoto = true } }
        if kind == .sticker, onKeepSticker != nil { Button(strings(.saveStickerToPackAction)) { onKeepSticker?(message.content) } }
        if let copied = model.copyableText(message.content) { Button(model.strings(.copyMessage)) { model.copy(copied) } }
        if let onReact {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button(model.strings(message.ownReaction == emoji ? .removeReaction : .reactWith, emoji)) { onReact(emoji) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .image: picture.background(fill, in: shape).frame(maxWidth: 240, alignment: side)
        case .sticker: sticker
        case .voice: media { VoiceMessageContent(id: message.id, content: message.content, player: player) }
        case .video: media { VideoMessageContent(id: message.id, content: message.content) }
        case .text, .control, .unsupported: text.background(fill, in: shape).frame(maxWidth: isBroadcast ? 340 : 320, alignment: side)
        }
    }

    private var text: some View {
        VStack(alignment: message.scope == .group ? .trailing : .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                senderName
                if let quote { quoted(quote).padding(.bottom, 5) }
                LinkedText(text: message.content.content, tone: link)
                    .typography(.bodyMedium)
                    .foregroundStyle(tone)
                    .fixedSize(horizontal: false, vertical: true)
                if let preview { LinkPreviewCard(preview: preview, isOutgoing: isOutgoing).padding(.top, 6) }
                if let payment { MoneroPaymentCard(payment: payment, isOutgoing: isOutgoing).padding(.top, 6) }
            }
            if !isBroadcast { footer.padding(.top, 2) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isBroadcast ? 10 : 9)
    }

    private func media(@ViewBuilder _ part: () -> some View) -> some View {
        VStack(alignment: message.scope == .direct ? .leading : .trailing, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                senderName
                if let quote { quoted(quote).padding(.bottom, 4) }
                part()
            }
            footer.padding(.top, 2)
        }
        .foregroundStyle(tone)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(fill, in: shape)
        .frame(maxWidth: 260, alignment: side)
    }

    private var sticker: some View {
        VStack(alignment: side.horizontal, spacing: 0) {
            senderName.padding(.horizontal, 8)
            if let quote { quoted(quote).padding(.horizontal, 8).padding(.bottom, 2).frame(maxWidth: 240, alignment: side) }
            StickerMessageContent(id: message.id, content: message.content, vanishes: message.vanishes)
            if isBroadcast { footer }
        }
    }

    @ViewBuilder private var senderName: some View {
        if let sender = message.sender, !isOutgoing, !isTight {
            Text(sender.name).typography(.labelLarge, weight: .semibold).foregroundStyle(palette.primary.color).padding(.bottom, 2)
        }
    }

    private var picture: some View {
        VStack(alignment: .leading, spacing: 0) {
            senderName.padding(.horizontal, 6).padding(.vertical, 2)
            if let quote { quoted(quote).padding(.bottom, 4) }
            PhotoView(content: message.content, maximumEdge: PhotoView.bubbleEdge) { isReadable = $0 }
                .frame(maxWidth: 232, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Group {
                if !message.content.caption.isEmpty {
                    Text(message.content.caption).typography(.bodyMedium).foregroundStyle(tone).padding(.top, 2)
                }
                footer.padding(.top, 5).padding(.bottom, 2)
            }
            .padding(.horizontal, 6)
        }
        .padding(4)
    }

    private var footer: some View {
        HStack(spacing: 3) {
            if message.vanishes { Icon(.schedule, size: 11) }
            if isStarred { Icon(.star, size: 11) }
            Text(model.time(of: message.timestamp)).typography(.labelSmall)
            if isOutgoing, !isBroadcast { DeliveryDots(isDelivered: message.delivery == .delivered, tint: quiet).padding(.leading, 3) }
        }
        .foregroundStyle(quiet)
    }

    private var shape: UnevenRoundedRectangle {
        guard !isBroadcast else {
            return UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 14)
        }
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
                let across = value.translation.width * (direction == .leftToRight ? 1 : -1)
                guard onReply != nil, !selects, across > abs(value.translation.height) * 1.5 else { return }
                drag = min(across, Self.maximumDrag)
            }
            .onEnded { _ in
                if drag >= Self.replyDistance { onReply?() }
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

    private var label: String {
        var parts = [model.strings(.saidBy, isOutgoing ? model.strings(.you) : author, model.strings.body(of: message.content))]
        if let quote { parts.append(quote.id == nil ? quote.text : model.strings(.answered, quote.author, quote.text)) }
        if let reaction = message.ownReaction { parts.append(model.strings(.youReacted, Self.shown(reaction))) }
        for reaction in message.reactions { parts.append(model.strings(.theyReacted, reaction.author ?? author, Self.shown(reaction.emoji))) }
        if isStarred { parts.append(strings(.starredMessagesTitle)) }
        if message.vanishes { parts.append(model.strings(.vanishes)) }
        parts.append(model.time(of: message.timestamp))
        if isOutgoing { parts.append(model.strings(message.delivery == .delivered ? .messageDelivered : .messageNotSent)) }
        return parts.joined(separator: ", ")
    }
}

private struct UnsupportedBubble: View {
    @Environment(\.chatStrings) private var strings
    @Environment(\.stadePalette) private var palette
    let isOutgoing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Icon(.block, size: 16)
            Text(strings(.unsupportedMessage)).typography(.bodySmall).italic()
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: 280, alignment: isOutgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message")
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
        let text = content.kind == .text ? content.content : content.caption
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
