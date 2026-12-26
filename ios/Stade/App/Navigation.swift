import StadeKit

enum HomeDestination: Hashable {
    case chats
    case add

    static let visible: [HomeDestination] = [.chats, .add]

    var title: TextKey {
        switch self {
        case .chats: .tabChats
        case .add: .createAction
        }
    }

    var symbol: String {
        switch self {
        case .chats: "text.bubble.fill"
        case .add: "plus"
        }
    }

    var identifier: String {
        switch self {
        case .chats: "openChats"
        case .add: "create"
        }
    }
}

enum HomeCreation: Hashable {
    case contact

    static let available: [HomeCreation] = [.contact]

    var title: TextKey {
        switch self {
        case .contact: .addContact
        }
    }

    var symbol: String {
        switch self {
        case .contact: "person.fill.badge.plus"
        }
    }

    var identifier: String {
        switch self {
        case .contact: "createContact"
        }
    }
}

enum Route: Hashable {
    case chat(String)
    case profile(String)
    case settings
    case theme
    case language
    case transports
    case security
    case changePin
    case duressPin
    case biometrics
    case about
    case licenses

    var conversation: String? {
        switch self {
        case .chat(let id), .profile(let id): id
        default: nil
        }
    }
}
