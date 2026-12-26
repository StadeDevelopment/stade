import Foundation

enum ProfileBody {
    private static let avatarPrefix = "STADE_AVT_V1:"
    private static let profilePrefix = "STADE_PRF_V1:"
    private static let typingPrefix = "STADE_TYP_V1:"

    static func avatar(_ data: Data?) -> String { avatarPrefix + (data?.base64EncodedString() ?? "") }
    static func typing(_ isTyping: Bool) -> String { typingPrefix + (isTyping ? "1" : "0") }

    static func profile(bio: String, status: String) -> String {
        let bio = String(decoding: bio.utf16.filter { $0 != 0x0a && $0 != 0x0d }.prefix(ContactProfile.bioLimit), as: UTF16.self)
        return profilePrefix + sanitizeStatus(status) + "\n" + bio
    }

    static func sanitizeStatus(_ status: String) -> String {
        let kept = status.unicodeScalars.filter { $0.value <= 0xffff && ($0.properties.isAlphabetic || $0.properties.numericType == .decimal) }
        return String(decoding: String(String.UnicodeScalarView(kept)).utf16.prefix(ContactProfile.statusLimit), as: UTF16.self)
    }

    enum Update: Equatable {
        case avatar(Data?)
        case profile(bio: String, status: String)
        case typing(Bool)
        case malformed
    }

    static func update(_ body: String) -> Update? {
        if KotlinText.hasPrefix(body, avatarPrefix) {
            return .avatar(StrictBase64.decode(KotlinText.dropping(avatarPrefix, from: body)).flatMap { $0.isEmpty ? nil : $0 })
        }
        if KotlinText.hasPrefix(body, profilePrefix) {
            guard let (status, bio) = KotlinText.cut(KotlinText.dropping(profilePrefix, from: body), at: 0x0a) else { return .malformed }
            return .profile(bio: DisplayName.sanitize(bio, limit: ContactProfile.bioLimit), status: sanitizeStatus(status))
        }
        guard KotlinText.hasPrefix(body, typingPrefix) else { return nil }
        return [typing(true): .typing(true), typing(false): .typing(false)][body] ?? .malformed
    }
}

extension SessionStorage {
    var ownProfile: ContactProfile { get throws { try decodedNote(NoteKey.profile) ?? ContactProfile() } }
}

extension StadeSession {
    public func setAvatar(_ avatar: Data?) throws {
        let storage = try stored()
        var profile = try storage.ownProfile
        profile.avatar = avatar.flatMap { $0.isEmpty ? nil : $0 }
        try storage.records.transaction {
            try storage.setNote(NoteKey.profile, encoding: profile)
            try sendToDirectContacts(ProfileBody.avatar(profile.avatar), in: storage)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func setProfile(bio: String, status: String) throws {
        let storage = try stored()
        var profile = try storage.ownProfile
        profile.bio = DisplayName.sanitize(bio, limit: ContactProfile.bioLimit)
        profile.status = ProfileBody.sanitizeStatus(status)
        try storage.records.transaction {
            try storage.setNote(NoteKey.profile, encoding: profile)
            try sendToDirectContacts(ProfileBody.profile(bio: profile.bio, status: profile.status), in: storage)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func setTyping(_ isTyping: Bool, to contactID: String) throws {
        let storage = try stored()
        let contact = try knownContact(contactID, in: storage)
        guard links[contactID] != nil else { return }
        try storage.records.transaction { try queue(ProfileBody.typing(isTyping), for: contact, in: storage) }
        flushRecipients()
    }

    private func sendToDirectContacts(_ body: String, in storage: SessionStorage) throws {
        for contact in try storage.contacts() where contact.kind == .direct { try queue(body, for: contact, in: storage) }
    }

    func greetDirectContact(_ contact: ContactRecord, in storage: SessionStorage) throws {
        let profile = try storage.ownProfile
        if profile.avatar != nil { try queueOnce(ProfileBody.avatar(profile.avatar), room: nil, for: contact, in: storage) }
        if !profile.bio.isEmpty || !profile.status.isEmpty {
            try queueOnce(ProfileBody.profile(bio: profile.bio, status: profile.status), room: nil, for: contact, in: storage)
        }
    }

    func applyProfile(_ body: String, from contact: ContactRecord, in storage: SessionStorage) throws -> Bool {
        guard let update = ProfileBody.update(body) else { return false }
        guard contact.kind == .direct else { return true }
        var changed = contact
        switch update {
        case .avatar(let avatar): changed.profile.avatar = avatar
        case .profile(let bio, let status):
            changed.profile.bio = bio
            changed.profile.status = status
        case .typing(let isTyping): announce(.typing(contactID: contact.id, isTyping: isTyping))
        case .malformed: return true
        }
        if changed != contact { try storage.save(changed) }
        return true
    }
}
