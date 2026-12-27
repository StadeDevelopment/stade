import Foundation

struct MessageBrief: Codable, Equatable {
    static let previewLength = 200

    let id: String
    let kind: MessageKind
    let body: String
    let caption: String
    let timestamp: Int64
    let isOutgoing: Bool
    var isHidden = false
    var senderID: String?
    var vanishID: String?

    init(id: String, body: String, timestamp: Int64, isOutgoing: Bool) {
        let content = MessageBody(body)
        self.id = id
        kind = content.kind
        self.body = content.kind == .text ? body : ""
        caption = String(content.caption.prefix(Self.previewLength))
        self.timestamp = timestamp
        self.isOutgoing = isOutgoing
    }

    var preview: MessagePreview {
        let text = kind == .text ? String(MessageBody(body).content.prefix(Self.previewLength)) : caption
        return MessagePreview(kind: kind, text: text, isOutgoing: isOutgoing)
    }

    func matches(_ query: String, _ filter: SearchFilter) -> Bool {
        guard !isHidden, filter.includes(kind) else { return false }
        return filter != .all || KotlinText.contains(MessageBody(body).content, query)
    }
}

protocol BriefedMessage: RoomMessageRecord, Encodable {
    static var recordKind: RecordKind { get }
    var brief: MessageBrief { get }
}

extension ChatMessage: BriefedMessage {
    static var recordKind: RecordKind { .message }

    var brief: MessageBrief {
        var brief = MessageBrief(id: id, body: body, timestamp: timestamp, isOutgoing: isOutgoing)
        brief.isHidden = isOutgoing && brief.kind == .control
        brief.vanishID = vanishing?.sessionID
        return brief
    }
}

extension GroupMessageRecord: BriefedMessage {
    static var recordKind: RecordKind { .groupMessage }

    var brief: MessageBrief {
        var brief = MessageBrief(id: id, body: body, timestamp: timestamp, isOutgoing: isOutgoing)
        brief.isHidden = brief.kind == .control || body.hasPrefix("\u{2}")
        brief.senderID = senderID
        return brief
    }
}

extension StadiumMessageRecord: BriefedMessage {
    static var recordKind: RecordKind { .stadiumMessage }
    var brief: MessageBrief { MessageBrief(id: id, body: body, timestamp: timestamp, isOutgoing: isOutgoing) }
}

extension SessionStorage {
    private static let page = 20

    func save<Record: BriefedMessage>(_ message: Record, id: String, parent: String) throws {
        try put(Record.recordKind, id: id, parent: parent, message)
        try records.putBrief(Record.recordKind, tag: records.tag(Record.recordKind, id), JSONEncoder().encode(message.brief))
    }

    func brief<Record: BriefedMessage>(_ entry: RecordStore.BriefEntry, of type: Record.Type) throws -> MessageBrief? {
        if let contents = entry.brief, let brief = try? JSONDecoder().decode(MessageBrief.self, from: contents) { return brief }
        return try autoreleasepool {
            guard let contents = try records.get(Record.recordKind, tag: entry.tag) else { return nil }
            let brief = try JSONDecoder().decode(Record.self, from: contents).brief
            try? records.putBrief(Record.recordKind, tag: entry.tag, JSONEncoder().encode(brief))
            return brief
        }
    }

    func briefs<Record: BriefedMessage>(of type: Record.Type, in chat: String, newest limit: Int? = nil) throws -> [MessageBrief] {
        try records.briefs(Record.recordKind, parent: chat, newest: limit).compactMap { try brief($0, of: type) }
    }

    func newestBrief<Record: BriefedMessage>(of type: Record.Type, in chat: String) throws -> MessageBrief? {
        var sequence: Int64?, count = 1
        while true {
            let entries = try records.briefs(Record.recordKind, parent: chat, newest: count, before: sequence)
            for entry in entries {
                if let brief = try brief(entry, of: type), !brief.isHidden { return brief }
            }
            guard entries.count == count, let last = entries.last else { return nil }
            (sequence, count) = (last.sequence, Self.page)
        }
    }

    func latestBrief<Record: BriefedMessage>(of type: Record.Type, in room: String) throws -> MessageBrief? {
        try briefs(of: type, in: room, newest: Self.page).reversed().filter { !$0.isHidden }.max { $0.timestamp < $1.timestamp }
    }

    func receivedCount<Record: BriefedMessage>(of type: Record.Type, in chat: String) throws -> Int {
        try briefs(of: type, in: chat).count { !$0.isOutgoing }
    }
}

extension StadeSession {
    private static let scanned = 100

    func scan<Record: BriefedMessage>(
        _ type: Record.Type, in chat: String, for query: String, _ filter: SearchFilter
    ) async throws -> [MessageBrief] {
        var found = [MessageBrief](), sequence: Int64?
        while true {
            try Task.checkCancellation()
            let entries = try stored().records.briefs(Record.recordKind, parent: chat, newest: Self.scanned, before: sequence)
            for entry in entries {
                if entry.brief == nil {
                    await Task.yield()
                    try Task.checkCancellation()
                }
                if let brief = try stored().brief(entry, of: type), brief.matches(query, filter) { found.append(brief) }
            }
            guard entries.count == Self.scanned, let last = entries.last else { return found }
            sequence = last.sequence
            await Task.yield()
        }
    }
}
