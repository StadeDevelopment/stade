import Foundation
import StadeCrypto

extension StadeSession {
    public func createGroup(named name: String, inviting contactIDs: [String] = []) async throws -> String {
        let storage = try stored()
        let name = try roomName(name)
        let id = try newID()
        try storage.records.transaction {
            try storage.save(GroupRecord(id: id, name: name, token: newID(), creatorID: storage.owner.id, createdAt: now()))
            try storage.setIdentity(storage.owner.rosterEntry, in: id)
            try sendInvitations(to: contactIDs, group: id, in: storage)
        }
        flushRecipients()
        changeFeed.yield()
        return id
    }

    public func groupInvitation(_ id: String) throws -> String {
        let storage = try stored()
        return try invitationCode(for: ownedGroup(id, in: storage))
    }

    public func invite(_ contactIDs: [String], toGroup id: String) async throws {
        let storage = try stored()
        try storage.records.transaction { try sendInvitations(to: contactIDs, group: id, in: storage) }
        flushRecipients()
    }

    public func joinGroup(_ code: String) async throws -> JoinOutcome {
        let storage = try stored()
        guard let join = RoomInvitation.group(code) else { throw RoomFailure.notAnInvitation }
        guard StadeID.isValid(join.creatorID), !join.id.isEmpty, !join.token.isEmpty else { throw RoomFailure.notAnInvitation }
        guard join.creatorID != storage.owner.id else { throw RoomFailure.ownInvitation }
        guard try storage.group(join.id) == nil else { throw RoomFailure.alreadyJoined(join.id) }
        let creator = try storage.contact(join.creatorID)
        try storage.records.transaction {
            try storage.startGroupJoin(join)
            if let creator {
                try queueOnce(join.groupRequest, room: nil, for: creator, in: storage)
            }
        }
        flushRecipients()
        changeFeed.yield()
        let name = DisplayName.sanitize(join.name)
        return creator == nil ? .needsContact(creatorID: join.creatorID, id: join.id, name: name) : .requested(id: join.id, name: name)
    }

    public func group(_ id: String) throws -> GroupDetail? {
        let storage = try stored()
        guard let group = try storage.group(id) else { return nil }
        let members = try storage.members(of: id).map { member in
            let contact = try storage.contact(member.id)
            return GroupMember(
                id: member.id, name: memberName(member, contact: contact, in: storage), isSelf: member.id == storage.owner.id,
                isCreator: member.id == group.creatorID, isContact: contact?.kind == .direct, isConnected: links[member.id] != nil,
                signingKey: contact?.identity.signing ?? member.signing ?? Data()
            )
        }
        return GroupDetail(
            id: id, name: DisplayName.sanitize(group.name), creatorID: group.creatorID, isCreator: group.creatorID == storage.owner.id,
            isMuted: group.isMuted, createdAt: group.createdAt, epoch: group.epoch, members: members
        )
    }

    public func groupMessages(_ id: String, newest limit: Int? = nil) throws -> [GroupMessage] {
        let storage = try stored()
        let names = try names(in: id, storage)
        let recipientCount = try storage.members(of: id).count { $0.id != storage.owner.id }
        let messages: [OpenMessage<GroupMessageRecord>] = try storage.openMessages(.groupMessage, in: id, newest: limit)
        return messages.filter { $0.content.kind != .control && !$0.record.body.hasPrefix("\u{2}") }.map { message in
            let record = message.record
            return GroupMessage(
                id: record.id, groupID: id, senderID: record.senderID,
                senderName: names[record.senderID] ?? Self.shortName(record.senderID), isOutgoing: record.isOutgoing,
                timestamp: record.timestamp, content: message.content, reactions: record.reactions,
                deliveredCount: record.deliveredTo.count, recipientCount: max(recipientCount, record.deliveredTo.count)
            )
        }.sorted { $0.timestamp < $1.timestamp }
    }

    public func send(_ text: String, toGroup id: String, replyingTo target: String? = nil) async throws {
        try send([.text(text)], toGroup: id, replyingTo: target)
    }

    public func send(_ content: OutgoingContent, toGroup id: String, replyingTo target: String? = nil) async throws {
        try send([content], toGroup: id, replyingTo: target)
    }

    public func react(with emoji: String, toGroupMessage messageID: String) async throws {
        guard !emoji.isEmpty else { throw MessageFailure.empty }
        let storage = try stored()
        guard var message = try storage.groupMessage(messageID), let group = try storage.group(message.groupID)
        else { throw RoomFailure.unknownMessage }
        let own = storage.owner.id
        let adds = message.reactions.first { $0.memberID == own }?.emoji != emoji
        message.setReaction(adds ? emoji : nil, by: own)
        try storage.records.transaction {
            try storage.save(message)
            try fanOut(.reaction(.reaction(target: messageID, adds: adds, emoji: emoji)), to: group, in: storage)
        }
        flushRecipients()
    }

    public func removeMember(_ memberID: String, fromGroup id: String) async throws {
        let storage = try stored()
        let group = try ownedGroup(id, in: storage)
        guard memberID != storage.owner.id, try storage.isMember(memberID, of: id) else { throw RoomFailure.unknownMember }
        try keepingPendingWork {
            try storage.records.transaction {
                try fanOut(.kick(memberID), to: group, in: storage)
                var changed = group
                changed.epoch = GroupRoster.epoch(changed.epoch, raisedBy: try storage.members(of: id).count)
                changed.token = try newID()
                try storage.removeMember(memberID, of: id)
                try storage.save(GroupRemovalRecord(groupID: id, memberID: memberID, epoch: changed.epoch))
                try storage.save(changed)
                try announceRosterToMembers(of: changed, in: storage)
            }
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func leaveGroup(_ id: String) async throws {
        let storage = try stored()
        guard let group = try storage.group(id) else { throw RoomFailure.unknownRoom }
        try storage.records.transaction {
            try fanOut(.leave, to: group, in: storage)
            try storage.removeGroup(id)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func deleteGroupMessages(_ ids: [String], inGroup id: String) throws {
        let storage = try stored()
        try storage.records.transaction { for message in ids { try storage.removeGroupMessage(message, in: id) } }
        changeFeed.yield()
    }

    public func setMuted(group id: String, _ isMuted: Bool) throws { try changeGroup(id) { $0.isMuted = isMuted } }
    public func markRead(group id: String) throws { try changeGroup(id) { $0.unread = 0 } }

    func groupSummaries(in storage: SessionStorage) throws -> [GroupSummary] {
        try storage.groups().map { group in
            let last = try storage.latestBrief(of: GroupMessageRecord.self, in: group.id)
            let sender = try last?.senderID.flatMap {
                last?.isOutgoing == true ? nil : try names(in: group.id, storage)[$0] ?? Self.shortName($0)
            }
            return GroupSummary(
                id: group.id, name: DisplayName.sanitize(group.name), isCreator: group.creatorID == storage.owner.id,
                isMuted: group.isMuted, memberCount: try storage.members(of: group.id).count, unread: group.unread,
                preview: last?.preview, previewSender: sender,
                lastActivity: last?.timestamp ?? group.createdAt
            )
        }.sorted { $0.lastActivity > $1.lastActivity }
    }

    private static func shortName(_ id: String) -> String { String(id.suffix(6)) }

    private func memberName(_ member: GroupMemberRecord, contact: ContactRecord?, in storage: SessionStorage) -> String {
        if member.id == storage.owner.id { return storage.owner.nickname }
        if let contact, contact.kind == .direct, !contact.nickname.isEmpty { return contact.nickname }
        let announced = DisplayName.sanitize(member.nickname)
        return announced.isEmpty ? Self.shortName(member.id) : announced
    }

    private func names(in groupID: String, _ storage: SessionStorage) throws -> [String: String] {
        var names = [String: String]()
        for member in try storage.members(of: groupID) {
            names[member.id] = memberName(member, contact: try storage.contact(member.id), in: storage)
        }
        return names
    }

    private func changeGroup(_ id: String, _ body: (inout GroupRecord) -> Void) throws {
        let storage = try stored()
        guard let known = try storage.group(id) else { throw RoomFailure.unknownRoom }
        var changed = known
        body(&changed)
        guard changed != known else { return }
        try storage.save(changed)
        changeFeed.yield()
    }

    private func ownedGroup(_ id: String, in storage: SessionStorage) throws -> GroupRecord {
        guard let group = try storage.group(id) else { throw RoomFailure.unknownRoom }
        guard group.creatorID == storage.owner.id else { throw RoomFailure.notCreator }
        return group
    }

    private func invitationCode(for group: GroupRecord) -> String {
        RoomInvitation(id: group.id, name: group.name, token: group.token, creatorID: group.creatorID).groupCode
    }

    private func sendInvitations(to contactIDs: [String], group id: String, in storage: SessionStorage) throws {
        let code = invitationCode(for: try ownedGroup(id, in: storage))
        for contactID in contactIDs {
            try queue(GroupWire.invite + code, for: knownContact(contactID, in: storage), in: storage)
        }
    }

    public func send(
        _ contents: [OutgoingContent], toGroup id: String, replyingTo target: String? = nil, clearingDraft: Bool = false
    ) throws {
        guard !contents.isEmpty else { throw MessageFailure.empty }
        let storage = try stored(), time = now()
        guard let group = try storage.group(id) else { throw RoomFailure.unknownRoom }
        if let target, try storage.groupMessage(target)?.groupID != id { throw RoomFailure.unknownMessage }
        try storage.records.transaction {
            for (index, content) in contents.enumerated() {
                let body = target.map { MessageBody.reply(to: $0, content.body) } ?? content.body
                let messageID = try newID(), sentAt = time + Int64(index)
                try storage.save(GroupMessageRecord(
                    id: messageID, groupID: id, senderID: storage.owner.id, body: body, timestamp: sentAt, isOutgoing: true
                ))
                try fanOut(.message(body), id: messageID, at: sentAt, to: group, in: storage)
            }
            if clearingDraft { try storage.change(chat: id) { $0.draft = nil } }
        }
        flushRecipients()
        changeFeed.yield()
    }

    private func fanOut(
        _ payload: GroupPayload, id: String? = nil, at time: Int64? = nil, to group: GroupRecord, in storage: SessionStorage
    ) throws {
        let messageID = try id ?? newID(), time = time ?? now()
        try adoptIdentities(in: group.id, storage)
        let others = try storage.members(of: group.id).map(\.id).filter { $0 != storage.owner.id }
        let contacts = try others.compactMap { try storage.contact($0) }
        let reachable = Set(contacts.map(\.id))
        let frame = try GroupFrame.signed(
            by: storage.owner, groupID: group.id, messageID: messageID, timestamp: time,
            needsRelay: others.filter { !reachable.contains($0) }, payload: payload.encoded
        ).encoded
        try checkLength(of: frame)
        for contact in contacts {
            let speaksFrames = contact.groupProtocol >= GroupWire.protocolVersion
            guard let body = speaksFrames ? frame : payload.legacyBody(groupID: group.id, senderID: storage.owner.id) else { continue }
            try queue(body, id: messageID, at: time, room: group.id, for: contact, in: storage)
        }
    }

    private func adoptIdentities(in groupID: String, _ storage: SessionStorage) throws {
        for member in try storage.members(of: groupID) where member.entry == nil {
            if member.id == storage.owner.id {
                try storage.setIdentity(storage.owner.rosterEntry, in: groupID)
            } else if let entry = try storage.contact(member.id)?.rosterEntry {
                try storage.setIdentity(entry, in: groupID)
            }
        }
    }

    func recordDelivery(of messageID: String, to memberID: String, in groupID: String, _ storage: SessionStorage) throws {
        guard var message = try storage.groupMessage(messageID), message.groupID == groupID, message.isOutgoing,
              !message.deliveredTo.contains(memberID), try storage.isMember(memberID, of: groupID)
        else { return }
        message.deliveredTo.append(memberID)
        try storage.save(message)
    }

    private func roster(of group: GroupRecord, in storage: SessionStorage) throws -> GroupRoster? {
        guard group.creatorID == storage.owner.id else { return nil }
        try adoptIdentities(in: group.id, storage)
        let entries = try storage.members(of: group.id).compactMap(\.entry)
        return try GroupRoster.signed(by: storage.owner, groupID: group.id, epoch: group.epoch, name: group.name, entries: entries)
    }

    func announceRoster(of group: GroupRecord, to contact: ContactRecord, in storage: SessionStorage) throws {
        guard contact.groupProtocol >= GroupWire.protocolVersion, group.creatorID == storage.owner.id else { return }
        try adoptIdentities(in: group.id, storage)
        let entries = try storage.members(of: group.id).compactMap(\.entry)
        var content = Data("\(group.epoch)".utf8)
        for entry in entries { content.append(Data("|\(entry.memberID)|\(entry.nickname)".utf8)) }
        let key = contact.id + "|" + group.id
        guard announcedRosters[key] != content, let roster = try roster(of: group, in: storage) else { return }
        announcedRosters[key] = content
        try queueAutomatically(roster.encoded, room: group.id, for: contact, in: storage)
    }

    private func announceRosterToMembers(of group: GroupRecord, in storage: SessionStorage) throws {
        for member in try storage.members(of: group.id) where member.id != storage.owner.id {
            if let contact = try storage.contact(member.id) { try announceRoster(of: group, to: contact, in: storage) }
        }
    }

    func applyGroup(
        _ body: String, _ envelope: MessageEnvelope, from contact: ContactRecord, in storage: SessionStorage
    ) throws -> Bool {
        func has(_ prefix: String) -> Bool { KotlinText.hasPrefix(body, prefix) }
        func rest(_ prefix: String) -> String { KotlinText.dropping(prefix, from: body) }
        if has(GroupWire.frame) {
            if let frame = GroupFrame(body) { try apply(frame, body, envelope, from: contact, in: storage) }
        } else if has(GroupWire.roster) {
            if let roster = GroupRoster(body) { try apply(roster, from: contact, in: storage) }
        } else if has(GroupWire.join) {
            if let request = JoinRequest(body, prefix: GroupWire.join) { try admit(contact, request, in: storage) }
        } else if has(GroupWire.welcome) {
            if let welcome = GroupWelcome(body) { try apply(welcome, from: contact, in: storage) }
        } else if has(GroupWire.invite) {
            if contact.kind == .direct { try acceptInvitation(rest(GroupWire.invite), from: contact, in: storage) }
        } else if has(GroupWire.legacyMessage) {
            guard let (id, tail) = KotlinText.cut(rest(GroupWire.legacyMessage), at: 0x3a) else { return true }
            let (sender, text) = KotlinText.cut(tail, at: 0x0a) ?? (tail, "")
            guard sender == contact.id, let group = try storage.group(id), try storage.isMember(contact.id, of: id) else { return true }
            _ = try saveIncoming(text, id: envelope.messageID, at: envelope.timestamp, from: contact.id, group: group, in: storage)
        } else if has(GroupWire.legacyReaction) {
            guard let (id, inner) = KotlinText.cut(rest(GroupWire.legacyReaction), at: 0x3a),
                  try storage.isMember(contact.id, of: id), let reaction = ControlBody(inner)
            else { return true }
            _ = try apply(reaction, by: contact.id, in: id, storage)
        } else if has(GroupWire.legacyKick) {
            guard let (id, kicked) = KotlinText.cut(rest(GroupWire.legacyKick), at: 0x3a) else { return true }
            _ = try applyKick(of: kicked, by: contact.id, in: id, storage)
        } else if has(GroupWire.legacyLeave) {
            _ = try applyLeave(of: contact.id, in: rest(GroupWire.legacyLeave), storage)
        } else {
            return false
        }
        return true
    }

    private func apply(
        _ frame: GroupFrame, _ raw: String, _ envelope: MessageEnvelope, from contact: ContactRecord, in storage: SessionStorage
    ) throws {
        guard KotlinText.sameBytes(frame.messageID, envelope.messageID), frame.timestamp == envelope.timestamp,
              frame.senderID != storage.owner.id, let group = try storage.group(frame.groupID),
              try storage.isMember(contact.id, of: group.id), try storage.isMember(frame.senderID, of: group.id)
        else { return }
        if try storage.member(frame.senderID, of: group.id)?.entry == nil {
            guard let entry = try storage.contact(frame.senderID)?.rosterEntry, try storage.setIdentity(entry, in: group.id)
            else { throw DeferredEnvelope() }
        }
        let isRelayed = contact.id != frame.senderID
        guard let sender = try storage.member(frame.senderID, of: group.id)?.entry,
              frame.isVerified(signingKey: sender.signing, dsaKey: sender.dsa, requiresPostQuantum: isRelayed),
              try !storage.isApplied(frame)
        else { return }
        let isAccepted: Bool
        var isComplete = true
        switch GroupPayload(frame.payload) {
        case .reaction(let reaction): isAccepted = try apply(reaction, by: frame.senderID, in: group.id, storage)
        case .receipt(let target):
            try recordDelivery(of: target, to: frame.senderID, in: group.id, storage)
            isAccepted = true
        case .kick(let kicked):
            isComplete = try kicked == storage.owner.id || storage.isMember(kicked, of: group.id)
            isAccepted = try applyKick(of: kicked, by: frame.senderID, in: group.id, storage)
        case .leave: isAccepted = try applyLeave(of: frame.senderID, in: group.id, storage)
        case .message(let text):
            isAccepted = try saveIncoming(text, id: frame.messageID, at: frame.timestamp, from: frame.senderID, group: group, in: storage)
            if isAccepted, isRelayed { try sendReceipt(for: frame, through: contact, in: storage) }
        case .malformed: isAccepted = false
        }
        guard isAccepted, try storage.group(group.id) != nil else { return }
        if isComplete { try storage.markApplied(frame, at: now()) }
        try relay(frame, raw, from: contact, in: storage)
    }

    private func sendReceipt(for frame: GroupFrame, through contact: ContactRecord, in storage: SessionStorage) throws {
        guard contact.groupProtocol >= GroupWire.protocolVersion else { return }
        let id = try newID(), time = now()
        let receipt = try GroupFrame.signed(
            by: storage.owner, groupID: frame.groupID, messageID: id, timestamp: time, needsRelay: [frame.senderID],
            payload: GroupPayload.receipt(frame.messageID).encoded
        )
        try queueAutomatically(receipt.encoded, id: id, at: time, room: frame.groupID, for: contact, in: storage)
    }

    private func relay(_ frame: GroupFrame, _ raw: String, from contact: ContactRecord, in storage: SessionStorage) throws {
        guard !frame.needsRelay.isEmpty, let group = try storage.group(frame.groupID) else { return }
        let skipped = [storage.owner.id, contact.id, frame.senderID]
        let members = try storage.members(of: group.id).map(\.id).filter { !skipped.contains($0) }
        let pending = members.filter(frame.needsRelay.contains)
        guard !pending.isEmpty else { return }
        func target(_ id: String) throws -> ContactRecord? {
            try storage.contact(id).flatMap { $0.groupProtocol >= GroupWire.protocolVersion ? $0 : nil }
        }
        let reachable = try pending.compactMap(target)
        for member in reachable.count == pending.count ? reachable : try members.compactMap(target) {
            if rostersAhead.insert(member.id + "|" + group.id).inserted { try announceRoster(of: group, to: member, in: storage) }
            try queueAutomatically(raw, id: frame.messageID, at: frame.timestamp, room: group.id, for: member, in: storage)
        }
    }

    private func saveIncoming(
        _ body: String, id: String, at time: Int64, from senderID: String, group: GroupRecord, in storage: SessionStorage
    ) throws -> Bool {
        guard try storage.groupMessage(id) == nil else { return false }
        try storage.save(GroupMessageRecord(
            id: id, groupID: group.id, senderID: senderID, body: body, timestamp: arrival(of: time), isOutgoing: false
        ))
        var changed = group
        changed.unread += 1
        try storage.save(changed)
        try unarchiveIfWanted(group.id, in: storage)
        announce(.groupMessage(id: group.id))
        return true
    }

    private func apply(_ control: ControlBody, by memberID: String, in groupID: String, _ storage: SessionStorage) throws -> Bool {
        guard case .reaction(let target, let adds, let emoji) = control, emoji.utf8.count <= Self.reactionLimit else { return false }
        guard var message = try storage.groupMessage(target), message.groupID == groupID else { return true }
        message.setReaction(adds ? emoji : nil, by: memberID)
        try storage.save(message)
        return true
    }

    private func applyKick(of memberID: String, by kickerID: String, in groupID: String, _ storage: SessionStorage) throws -> Bool {
        guard var group = try storage.group(groupID), !group.creatorID.isEmpty, group.creatorID == kickerID else { return false }
        if memberID == storage.owner.id {
            try storage.removeGroup(groupID)
            announce(.removedFromGroup(id: groupID, name: DisplayName.sanitize(group.name)))
            return true
        }
        guard memberID != group.creatorID, try storage.isMember(memberID, of: groupID) else { return true }
        group.epoch = GroupRoster.epoch(group.epoch, raisedBy: 1)
        try storage.removeMember(memberID, of: groupID)
        try storage.save(GroupRemovalRecord(groupID: groupID, memberID: memberID, epoch: group.epoch))
        try storage.save(group)
        announce(.groupMemberRemoved(id: groupID))
        return true
    }

    private func applyLeave(of memberID: String, in groupID: String, _ storage: SessionStorage) throws -> Bool {
        guard var group = try storage.group(groupID), try storage.isMember(memberID, of: groupID) else { return false }
        let count = try storage.members(of: groupID).count
        try storage.removeMember(memberID, of: groupID)
        if group.creatorID == storage.owner.id {
            group.epoch = GroupRoster.epoch(group.epoch, raisedBy: count)
            try storage.save(group)
            try announceRosterToMembers(of: group, in: storage)
        }
        announce(.groupMemberRemoved(id: groupID))
        return true
    }

    private func acceptInvitation(_ code: String, from contact: ContactRecord, in storage: SessionStorage) throws {
        guard let join = RoomInvitation.group(code), join.creatorID == contact.id else { return }
        try storage.startGroupJoin(join)
        try queueAutomatically(join.groupRequest, room: nil, for: contact, in: storage)
        announce(.groupInvited(id: join.id, name: DisplayName.sanitize(join.name)))
    }

    private func admit(_ contact: ContactRecord, _ request: JoinRequest, in storage: SessionStorage) throws {
        guard var group = try storage.group(request.id), group.creatorID == storage.owner.id, !group.token.isEmpty,
              KotlinText.sameBytes(group.token, request.token)
        else { return }
        let isNew = try !storage.isMember(contact.id, of: group.id)
        if isNew {
            try storage.addMember(contact.id, to: group.id)
            try storage.clearRemoval(of: contact.id, in: group.id)
            group.epoch = GroupRoster.epoch(group.epoch, raisedBy: try storage.members(of: group.id).count)
            try storage.save(group)
        }
        guard let roster = try roster(of: group, in: storage)?.encoded else { return }
        let memberIDs = try storage.members(of: group.id).map(\.id)
        let welcome = GroupWelcome(groupID: group.id, name: group.name, memberIDs: memberIDs).encoded
        for id in isNew ? memberIDs : [contact.id] where id != storage.owner.id {
            guard let member = try storage.contact(id) else { continue }
            let body = member.groupProtocol >= GroupWire.protocolVersion ? roster : welcome
            try queueAutomatically(body, room: group.id, for: member, in: storage)
        }
    }

    private func enter(_ groupID: String, named name: String, creatorID: String, in storage: SessionStorage) throws {
        try storage.save(GroupRecord(id: groupID, name: name, token: newID(), creatorID: creatorID, createdAt: now()))
        announce(.groupJoined(id: groupID, name: DisplayName.sanitize(name)))
    }

    private func resign(from groupID: String, listing members: [String], by creator: ContactRecord, in storage: SessionStorage) throws {
        let own = storage.owner.id
        guard try storage.note(NoteKey.cancelledJoin(creator.id, groupID)) != nil, members.contains(own) else { return }
        let id = try newID(), time = now()
        let frame = try GroupFrame.signed(
            by: storage.owner, groupID: groupID, messageID: id, timestamp: time,
            needsRelay: members.filter { $0 != own && $0 != creator.id }, payload: GroupPayload.leave.encoded
        )
        let speaksFrames = creator.groupProtocol >= GroupWire.protocolVersion
        guard let body = speaksFrames ? frame.encoded : GroupPayload.leave.legacyBody(groupID: groupID, senderID: own) else { return }
        try queueAutomatically(body, id: id, at: time, room: nil, for: creator, in: storage)
    }

    private func apply(_ welcome: GroupWelcome, from contact: ContactRecord, in storage: SessionStorage) throws {
        let isPending = try storage.note(NoteKey.groupJoin(contact.id, welcome.groupID)) != nil
        if let group = try storage.group(welcome.groupID) {
            guard group.creatorID == contact.id else { return }
        } else {
            guard isPending else { return try resign(from: welcome.groupID, listing: welcome.memberIDs, by: contact, in: storage) }
            try enter(welcome.groupID, named: welcome.name, creatorID: contact.id, in: storage)
        }
        if isPending { try storage.setNote(NoteKey.groupJoin(contact.id, welcome.groupID), nil) }
        for memberID in welcome.memberIDs where StadeID.isValid(memberID) { try storage.addMember(memberID, to: welcome.groupID) }
        try storage.setIdentity(storage.owner.rosterEntry, in: welcome.groupID)
        try adoptIdentities(in: welcome.groupID, storage)
    }

    private func apply(_ roster: GroupRoster, from contact: ContactRecord, in storage: SessionStorage) throws {
        let existing = try storage.group(roster.groupID)
        let isPending = try storage.note(NoteKey.groupJoin(contact.id, roster.groupID)) != nil
        if let existing {
            guard existing.creatorID == contact.id, try storage.isMember(contact.id, of: existing.id), roster.epoch >= existing.epoch
            else { return }
        }
        guard roster.isVerified(creatorID: contact.id) else { return }
        guard existing != nil || isPending else {
            return try resign(from: roster.groupID, listing: roster.entries.map(\.memberID), by: contact, in: storage)
        }
        if existing == nil { try enter(roster.groupID, named: roster.name, creatorID: contact.id, in: storage) }
        if isPending { try storage.setNote(NoteKey.groupJoin(contact.id, roster.groupID), nil) }
        for entry in roster.entries {
            if let removal = try storage.removal(of: entry.memberID, in: roster.groupID) {
                guard roster.epoch > removal.epoch else { continue }
                try storage.clearRemoval(of: entry.memberID, in: roster.groupID)
            }
            try storage.setIdentity(entry, in: roster.groupID)
        }
        if let existing, roster.epoch > existing.epoch {
            let kept = Set(roster.entries.map(\.memberID)).union([contact.id, storage.owner.id])
            for member in try storage.members(of: roster.groupID) where !kept.contains(member.id) {
                try storage.removeMember(member.id, of: roster.groupID)
                try storage.save(GroupRemovalRecord(groupID: roster.groupID, memberID: member.id, epoch: roster.epoch))
            }
        }
        guard var group = try storage.group(roster.groupID) else { return }
        group.epoch = roster.epoch
        try storage.save(group)
        try storage.setIdentity(storage.owner.rosterEntry, in: roster.groupID)
        try adoptIdentities(in: roster.groupID, storage)
    }
}

private extension GroupMessageRecord {
    mutating func setReaction(_ emoji: String?, by memberID: String) {
        reactions.removeAll { $0.memberID == memberID }
        if let emoji { reactions.append(Reaction(memberID: memberID, emoji: emoji)) }
    }
}

extension LocalIdentity {
    var rosterEntry: GroupRoster.Entry {
        GroupRoster.Entry(memberID: id, nickname: nickname, signing: signing.publicKey, dsa: dsa.publicKey)
    }
}

extension ContactRecord {
    var rosterEntry: GroupRoster.Entry {
        GroupRoster.Entry(memberID: id, nickname: "", signing: identity.signing, dsa: identity.dsa)
    }
}
