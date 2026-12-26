import Foundation

public enum ProfileStatus: String, CaseIterable, Codable, Sendable {
    case none = ""
    case online
    case idle
    case dnd
    case offline

    public static func presence(status: String, isConnected: Bool, everConnected: Bool) -> ProfileStatus {
        guard isConnected else { return everConnected ? .offline : .none }
        let chosen = ProfileStatus(rawValue: status) ?? .none
        return chosen == .none ? .online : chosen
    }
}

public struct ChatProfile: Codable, Equatable, Sendable {
    public static let maximumBioLength = 200
    static let maximumStatusLength = 16

    public let status: String
    public let bio: String

    init(status: String, bio: String) {
        self.status = status
        self.bio = bio
    }
}

enum PresenceBody: Equatable {
    case avatar(Data?)
    case typing(Bool)
    case profile(ChatProfile)

    static let avatarPrefix = "STADE_AVT_V1:"
    static let typingPrefix = "STADE_TYP_V1:"
    static let profilePrefix = "STADE_PRF_V1:"

    init?(_ body: String) {
        if KotlinText.hasPrefix(body, Self.avatarPrefix) {
            let contents = Attachment.decode(body.utf8.dropFirst(Self.avatarPrefix.utf8.count))
            self = .avatar(contents.flatMap { $0.isEmpty ? nil : $0 })
        } else if KotlinText.hasPrefix(body, Self.typingPrefix) {
            switch Array(body.utf8.dropFirst(Self.typingPrefix.utf8.count)) {
            case [0x31]: self = .typing(true)
            case [0x30]: self = .typing(false)
            default: return nil
            }
        } else if KotlinText.hasPrefix(body, Self.profilePrefix) {
            let units = Array(body.utf16.dropFirst(Self.profilePrefix.utf16.count))
            guard let newline = units.firstIndex(of: 0x0a) else { return nil }
            self = .profile(ChatProfile(status: Self.status(units[..<newline]), bio: Self.text(units[(newline + 1)...])))
        } else {
            return nil
        }
    }

    var encoded: String {
        switch self {
        case .avatar(let contents): Self.avatarPrefix + (contents?.base64EncodedString() ?? "")
        case .typing(let isTyping): Self.typingPrefix + (isTyping ? "1" : "0")
        case .profile(let profile):
            Self.profilePrefix + Self.status(Array(profile.status.utf16)[...]) + "\n"
                + Self.text(profile.bio.utf16.filter { $0 != 0x0a && $0 != 0x0d }[...])
        }
    }

    private static func status(_ units: ArraySlice<UInt16>) -> String {
        String(decoding: units.filter(isLetterOrDigit).prefix(ChatProfile.maximumStatusLength), as: UTF16.self)
    }

    private static func text(_ units: ArraySlice<UInt16>) -> String {
        KotlinText.taking(ChatProfile.maximumBioLength, of: units)
    }

    private static func isLetterOrDigit(_ unit: UInt16) -> Bool {
        switch Unicode.Scalar(unit)?.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
        default: false
        }
    }
}

extension KotlinText {
    static func taking(_ limit: Int, of units: some Collection<UInt16>) -> String {
        var kept = Array(units.prefix(limit))
        if let last = kept.last, UTF16.isLeadSurrogate(last) { kept.removeLast() }
        return String(decoding: kept, as: UTF16.self)
    }
}
