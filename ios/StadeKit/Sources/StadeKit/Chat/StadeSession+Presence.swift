import Foundation

extension StadeSession {
    public func preferences() throws -> ChatPreferences {
        let storage = try stored()
        let profile = try storage.ownSettings
        var preferences = ChatPreferences()
        preferences.status = profile.status ?? ""
        preferences.bio = profile.bio ?? ""
        preferences.avatar = try storage.blob(.avatar, SessionStorage.ownKey)
        preferences.sendsTyping = profile.hidesTyping != true
        preferences.showsLinkPreviews = profile.showsLinkPreviews == true
        preferences.unarchivesOnMessage = profile.unarchivesOnMessage == true
        return preferences
    }

    public func setSendsTyping(_ isOn: Bool) throws { try edit { $0.hidesTyping = isOn ? nil : true } }
    public func setShowsLinkPreviews(_ isOn: Bool) throws { try edit { $0.showsLinkPreviews = isOn ? true : nil } }
    public func setUnarchivesOnMessage(_ isOn: Bool) throws { try edit { $0.unarchivesOnMessage = isOn ? true : nil } }

    public func setProfile(status: ProfileStatus, bio: String) async throws {
        let text = KotlinText.taking(
            ChatProfile.maximumBioLength, of: KotlinText.trimmed(bio).utf16.filter { $0 != 0x0a && $0 != 0x0d }
        )
        try edit {
            $0.status = status == .none ? nil : status.rawValue
            $0.bio = text.isEmpty ? nil : text
            if status != .none || !text.isEmpty { $0.hasSharedProfile = true }
        }
        try await push(.profile(ChatProfile(status: status.rawValue, bio: text)))
    }

    public func setAvatar(picture contents: Data?) async throws {
        let prepared = try contents.map(PictureEditing.avatar)
        let storage = try stored()
        try storage.records.transaction {
            try storage.save(prepared, as: .avatar, SessionStorage.ownKey)
            if prepared != nil { try edit { $0.hasSharedAvatar = true } }
        }
        changeFeed.yield()
        try await push(.avatar(prepared))
    }

    public func reportTyping(_ isTyping: Bool, to contactID: String) async throws {
        let storage = try stored()
        guard try storage.ownSettings.hidesTyping != true, hasConfirmedLink(to: contactID),
              let contact = try storage.contact(contactID), contact.isDirect, contact.hasSession
        else { return }
        try storage.records.transaction { try queue(.typing(isTyping), for: contact, in: storage) }
        await offerOutgoing(to: contactID)
    }

    func queueOwnProfile(for contact: ContactRecord, in storage: SessionStorage) throws {
        guard contact.isDirect else { return }
        let profile = try storage.ownSettings, avatar = try storage.blob(.avatar, SessionStorage.ownKey)
        if avatar != nil || profile.hasSharedAvatar == true { try queue(.avatar(avatar), for: contact, in: storage) }
        guard profile.status != nil || profile.bio != nil || profile.hasSharedProfile == true else { return }
        try queue(.profile(ChatProfile(status: profile.status ?? "", bio: profile.bio ?? "")), for: contact, in: storage)
    }

    func apply(_ presence: PresenceBody, from contact: ContactRecord, in storage: SessionStorage) throws {
        guard contact.isDirect else { return }
        let contactID = contact.id
        switch presence {
        case .avatar(let contents): try storage.save(contents, as: .avatar, contactID)
        case .profile(let profile):
            let bio = DisplayName.sanitize(profile.bio, limit: ChatProfile.maximumBioLength)
            try storage.change(chat: contactID) {
                $0.status = profile.status.isEmpty ? nil : profile.status
                $0.bio = bio.isEmpty ? nil : bio
            }
        case .typing(let isTyping):
            noteTyping(isTyping, from: contactID)
        }
    }

    func noteTyping(_ isTyping: Bool, from contactID: String) {
        typing.set(contactID, isTyping)
        guard isTyping else { return }
        Task { [changeFeed] in
            try? await Task.sleep(for: TypingState.expiry)
            changeFeed.yield()
        }
    }

    func noteSeen(_ contactID: String) {
        guard let storage = try? stored(), (try? storage.contact(contactID))?.isDirect == true else { return }
        let time = now()
        try? storage.change(chat: contactID) { $0.lastSeen = time }
    }

    func noteReceived(from contactID: String, in storage: SessionStorage) throws {
        typing.set(contactID, false)
        try unarchiveIfWanted(contactID, in: storage)
    }

    func unarchiveIfWanted(_ chatID: String, in storage: SessionStorage) throws {
        guard try storage.ownSettings.unarchivesOnMessage == true else { return }
        try storage.change(chat: chatID) { $0.archivedAt = nil }
    }

    private func edit(_ body: (inout OwnProfileRecord) -> Void) throws {
        let storage = try stored()
        var profile = try storage.ownSettings
        body(&profile)
        try storage.save(profile)
        changeFeed.yield()
    }

    private func push(_ presence: PresenceBody) async throws {
        let storage = try stored()
        let contacts = try storage.directContacts().filter(\.hasSession)
        try storage.records.transaction { for contact in contacts { try queue(presence, for: contact, in: storage) } }
        for contact in contacts { await offerOutgoing(to: contact.id) }
    }

    private func queue(_ presence: PresenceBody, for contact: ContactRecord, in storage: SessionStorage) throws {
        try queue(newMessage(presence.encoded, to: contact.id), for: contact, in: storage)
    }
}
