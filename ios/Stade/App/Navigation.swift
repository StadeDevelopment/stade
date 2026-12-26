import StadeKit

enum HomeDestination: Hashable {
    case chats
    case add
    case radar

    static let visible: [HomeDestination] = [.chats, .add, .radar]

    var title: TextKey {
        switch self {
        case .chats: .tabChats
        case .add: .createAction
        case .radar: .tabRadar
        }
    }

    var icon: StadeIcon {
        switch self {
        case .chats: .chat
        case .add: .add
        case .radar: .bluetoothSearching
        }
    }

    var identifier: String {
        switch self {
        case .chats: "openChats"
        case .add: "create"
        case .radar: "openRadar"
        }
    }
}

enum HomeCreation: Hashable {
    case contact
    case group
    case stadium
    case joinStadium

    static let available: [HomeCreation] = [.contact]

    var title: TextKey {
        switch self {
        case .contact: .addContact
        case .group: .createGroup
        case .stadium: .createStadium
        case .joinStadium: .joinStadium
        }
    }

    var icon: StadeIcon {
        switch self {
        case .contact: .personAdd
        case .group: .groupAdd
        case .stadium: .addCircleOutline
        case .joinStadium: .link
        }
    }

    var identifier: String {
        switch self {
        case .contact: "createContact"
        case .group: "createGroup"
        case .stadium: "createStadium"
        case .joinStadium: "joinStadium"
        }
    }

    var route: Route? {
        switch self {
        case .contact: nil
        case .group: .createGroup
        case .stadium: .createStadium
        case .joinStadium: .joinStadium
        }
    }
}

enum Route: Hashable {
    case chat(String, message: String? = nil)
    case group(String, message: String? = nil)
    case stadium(String, message: String? = nil)
    case profile(String)
    case groupMembers(String)
    case stadiumInfo(String)
    case manageStadium(String)
    case createGroup
    case createStadium
    case joinStadium
    case radar
    case stadey
    case starred
    case archiveSettings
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
        case .chat(let id, _), .group(let id, _), .stadium(let id, _), .profile(let id), .groupMembers(let id), .stadiumInfo(let id),
             .manageStadium(let id): id
        default: nil
        }
    }

    var hasScreen: Bool {
        switch self {
        case .group, .stadium, .groupMembers, .stadiumInfo, .manageStadium, .createGroup, .createStadium, .joinStadium: false
        default: true
        }
    }
}
