import Foundation

enum StadiumBody: Equatable {
    static let joinPrefix = "STDJ:"
    static let aboutLimit = 300
    private static let welcomePrefix = "STDW:"
    private static let messagePrefix = "STDM:"
    private static let leavePrefix = "STDL:"
    private static let deletionPrefix = "STDX:"
    private static let messageDeletionPrefix = "STDMX:"
    private static let invitePrefix = "STDI:"
    private static let countPrefix = "STDC:"
    private static let countRequestPrefix = "STDQ:"
    private static let aboutPrefix = "STDA:"

    case join(JoinRequest)
    case welcome(id: String, count: Int64, name: String)
    case message(id: String, count: Int64, body: String)
    case leave(id: String)
    case deletion(id: String)
    case messageDeletion(id: String, messageID: String)
    case invite(code: String)
    case count(id: String, count: Int64)
    case countRequest(id: String)
    case about(id: String, text: String)

    static func sanitizeAbout(_ text: String) -> String { DisplayName.sanitize(text, limit: aboutLimit, keepsLines: true) }

    static func isStadium(_ body: String) -> Bool {
        [joinPrefix, welcomePrefix, messagePrefix, leavePrefix, deletionPrefix, messageDeletionPrefix,
         invitePrefix, countPrefix, countRequestPrefix, aboutPrefix].contains { KotlinText.hasPrefix(body, $0) }
    }

    init?(_ body: String) {
        func rest(_ prefix: String) -> String? {
            KotlinText.hasPrefix(body, prefix) ? KotlinText.dropping(prefix, from: body) : nil
        }
        if let request = JoinRequest(body, prefix: Self.joinPrefix) {
            self = .join(request)
        } else if let text = rest(Self.welcomePrefix) {
            let parts = KotlinText.split(text, at: 0x3a, limit: 3)
            guard parts.count == 3, let count = Int64(parts[1]) else { return nil }
            self = .welcome(id: parts[0], count: count, name: parts[2])
        } else if let text = rest(Self.leavePrefix) {
            self = .leave(id: text)
        } else if let text = rest(Self.deletionPrefix) {
            self = .deletion(id: text)
        } else if let text = rest(Self.invitePrefix) {
            self = .invite(code: text)
        } else if let text = rest(Self.countRequestPrefix) {
            self = .countRequest(id: text)
        } else if let text = rest(Self.countPrefix) {
            guard let colon = text.utf8.lastIndex(of: 0x3a), colon != text.utf8.startIndex,
                  let count = Int64(String(decoding: text.utf8[text.utf8.index(after: colon)...], as: UTF8.self)), count >= 0
            else { return nil }
            self = .count(id: String(decoding: text.utf8[..<colon], as: UTF8.self), count: count)
        } else if let text = rest(Self.aboutPrefix) {
            guard let (id, about) = KotlinText.cut(text, at: 0x3a), !id.isEmpty else { return nil }
            self = .about(id: id, text: Self.sanitizeAbout(about))
        } else if let text = rest(Self.messageDeletionPrefix) {
            guard let (id, messageID) = KotlinText.cut(text, at: 0x3a) else { return nil }
            self = .messageDeletion(id: id, messageID: messageID)
        } else if let text = rest(Self.messagePrefix) {
            guard let (id, tail) = KotlinText.cut(text, at: 0x3a), let (count, content) = KotlinText.cut(tail, at: 0x0a),
                  let count = Int64(count)
            else { return nil }
            self = .message(id: id, count: count, body: content)
        } else {
            return nil
        }
    }

    var encoded: String {
        switch self {
        case .join(let request): request.encoded(Self.joinPrefix)
        case .welcome(let id, let count, let name): Self.welcomePrefix + id + ":" + String(count) + ":" + name
        case .message(let id, let count, let body): Self.messagePrefix + id + ":" + String(count) + "\n" + body
        case .leave(let id): Self.leavePrefix + id
        case .deletion(let id): Self.deletionPrefix + id
        case .messageDeletion(let id, let messageID): Self.messageDeletionPrefix + id + ":" + messageID
        case .invite(let code): Self.invitePrefix + code
        case .count(let id, let count): Self.countPrefix + id + ":" + String(count)
        case .countRequest(let id): Self.countRequestPrefix + id
        case .about(let id, let text): Self.aboutPrefix + id + ":" + text
        }
    }
}
