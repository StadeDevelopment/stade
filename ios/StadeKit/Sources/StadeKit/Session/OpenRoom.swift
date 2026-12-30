import Foundation

protocol RoomMessageRecord: Decodable {
    var body: String { get }
}

struct OpenMessage<Record: RoomMessageRecord> {
    let record: Record
    let content: MessageBody
}

final class OpenRoom {
    private var room: String?
    private var messages = [RecordStore.Version: Any]()

    func close(_ id: String) { if room == id { close() } }

    func close() {
        room = nil
        messages = [:]
    }

    fileprivate func messages(of room: String) -> [RecordStore.Version: Any] { self.room == room ? messages : [:] }

    fileprivate func keep(_ messages: [RecordStore.Version: Any], of room: String) { (self.room, self.messages) = (room, messages) }
}

extension SessionStorage {
    func openMessages<Record: RoomMessageRecord>(
        _ kind: RecordKind, in room: String, newest limit: Int? = nil
    ) throws -> [OpenMessage<Record>] {
        let known = openRoom.messages(of: room), decoder = JSONDecoder()
        var kept = [RecordStore.Version: Any]()
        let messages = try records.versions(kind, parent: room, newest: limit).map { version in
            if let message = known[version] as? OpenMessage<Record> {
                kept[version] = message
                return message
            }
            guard let contents = try records.get(kind, tag: version.tag) else { throw StoreFailure.damaged }
            let record = try decoder.decode(Record.self, from: contents)
            let message = OpenMessage(record: record, content: MessageBody(record.body))
            kept[version] = message
            return message
        }
        openRoom.keep(limit == nil ? kept : known.merging(kept) { $1 }, of: room)
        return messages
    }
}

extension StadeSession {
    public func closeRoom(_ id: String) throws { try stored().openRoom.close(id) }
    public func isLinked(to contactID: String) -> Bool { hasConfirmedLink(to: contactID) }
}
