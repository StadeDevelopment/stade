import Foundation

extension StadeSession {
    func greetDirectContact(_ contact: ContactRecord, in storage: SessionStorage) throws {}
}

extension SessionStorage {
    func clearChatData(of chatID: String) throws {}
    func clearChatData(ofMessage messageID: String, in chatID: String) throws {}
}
