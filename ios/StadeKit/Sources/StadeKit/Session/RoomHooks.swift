import Foundation

extension StadeSession {
    func greetDirectContact(_ contact: ContactRecord, in storage: SessionStorage) throws {
        try queueOwnProfile(for: contact, in: storage)
    }
}

extension SessionStorage {
    func clearChatData(of chatID: String) throws {
        for star in try stars() where star.chatID == chatID { try removeStar(star.messageID) }
        for message in try scheduled(for: chatID) { try removeScheduled(message.id) }
        for kind in [RecordKind.chat, .avatar, .wallpaper] { try records.delete(kind, id: chatID) }
    }

    func clearChatData(ofMessage messageID: String, in chatID: String) throws { try removeMarks(of: messageID, in: chatID) }
}
