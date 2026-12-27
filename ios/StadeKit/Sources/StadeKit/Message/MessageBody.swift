import Foundation

public enum MessageKind: String, Codable, Sendable {
    case text
    case image
    case voice
    case video
    case sticker
    case unsupported
    case control
}

public struct MessageBody: Equatable, Sendable {
    public let kind: MessageKind
    public let replyTo: String?
    public let content: String
    public let caption: String

    private static let media: [(prefix: String, kind: MessageKind)] = [
        (MessageImage.prefix, .image), ("STADE_VOI_V1:", .voice), ("STADE_VID_V1:", .video), ("STADE_STK_V1:", .sticker)
    ]
    private static let unsupported = ["STADE_MEM_V1:", "STADE_PAD_V1:", "STADE_VTG_V1:"]
    private static let control = [
        "STADE_RXN_V1:", "STADE_AVT_V1:", "STADE_TYP_V1:", "STADE_PRF_V1:", "STADE_VST_V1:", "STADE_VCL_V1:", "CTUP:",
        "STDJ:", "STDW:", "STDM:", "STDL:", "STDX:", "STDMX:", "STDI:", "STDC:", "STDQ:", "STDA:",
        "\u{2}GRP", "GRPR:"
    ]
    private static let typedTextMark = "\u{200B}"
    private static let replyPrefix = "STADE_RPL_V1:"

    public init(_ body: String) {
        let reply = Self.parseReply(body)
        replyTo = reply?.target
        content = Self.withoutMark(reply?.inner ?? body)
        func matches(_ prefix: String) -> Bool { KotlinText.hasPrefix(reply?.inner ?? body, prefix) }
        if let match = Self.media.first(where: { matches($0.prefix) }) {
            kind = match.kind
            caption = match.kind == .image || match.kind == .video ? Self.afterFirstLine(content) : ""
        } else {
            kind = Self.unsupported.contains(where: matches) ? .unsupported : Self.control.contains(where: matches) ? .control : .text
            caption = ""
        }
    }

    public static func isPlainText(_ text: String) -> Bool {
        let body = MessageBody(text)
        return body.kind == .text && body.replyTo == nil && !KotlinText.hasPrefix(text, replyPrefix)
    }

    static func typed(_ text: String) -> String { looksReserved(text) ? typedTextMark + text : text }

    private static func withoutMark(_ text: String) -> String {
        guard KotlinText.hasPrefix(text, typedTextMark) else { return text }
        let typed = KotlinText.dropping(typedTextMark, from: text)
        return looksReserved(typed) ? typed : text
    }

    private static func looksReserved(_ text: String) -> Bool {
        (media.map(\.prefix) + unsupported + control + [replyPrefix, "\u{2}"]).contains { KotlinText.hasPrefix(text, $0) }
    }

    static func reply(to messageID: String, _ inner: String) -> String { LengthPrefixed.join(replyPrefix, messageID, inner) }

    private static func parseReply(_ body: String) -> (target: String, inner: String)? {
        LengthPrefixed.split(body, after: replyPrefix)
            .map { (String(decoding: $0.field, as: UTF16.self), String(decoding: $0.rest, as: UTF16.self)) }
    }

    private static func afterFirstLine(_ text: String) -> String {
        guard let newline = text.utf8.firstIndex(of: 0x0a) else { return "" }
        return String(decoding: text.utf8[text.utf8.index(after: newline)...], as: UTF8.self)
    }
}
