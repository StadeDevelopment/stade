import StadeKit

extension AppModel {
    func tools(for room: ChatRoom) -> ConversationTools {
        ConversationTools(room: room, access: self, strings: ChatStrings(language), player: VoicePlayer()) { [weak self] in
            self?.reason(for: $0) ?? ""
        }
    }

    func reason(for failure: any Error) -> String {
        switch failure as? MessageFailure {
        case .tooLong: strings(.messageTooLong)
        case .reserved: strings(.messageReserved)
        default: strings(.operationFailed)
        }
    }
}
