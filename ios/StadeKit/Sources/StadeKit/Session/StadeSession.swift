import Foundation
import StadeCrypto
import StadeStorage

public actor StadeSession {
    public static let invitationWindow: Int64 = 24 * 60 * 60 * 1000
    static let clockTolerance: Int64 = 5 * 60 * 1000
    static let reactionLimit = 256

    private static let pingInterval = Duration.seconds(20)
    private static let staleAfter = Duration.seconds(40)
    private static let silenceLimit = Duration.seconds(60)

    struct Link {
        let id = UUID()
        let connection: any PeerConnection
        let outbound: Bool
        let wireProtocol: Int
        var awaitsProof = false
        var offered: Int64 = 0
        var isOffering = false
        var lastHeard = ContinuousClock.now
    }

    private struct Reservation {
        let attempt: UUID
        var isVerified = false
    }

    private static let unverifiedLimit = Duration.seconds(3)

    private let directory: ProtectedDirectory
    private let vault: PinVault
    private let backupParameters: Argon2Parameters
    let now: @Sendable () -> Int64
    private var opened: SessionStorage?
    var links = [String: Link]()
    private var keyChanges = 0
    private var changedKeys = [String: Int]()
    private var reserved = [String: Reservation]()
    private var confirming = [UUID: any PeerConnection]()
    var radarExchange = RadarExchangeWindow()
    let changeFeed: AsyncStream<Void>.Continuation
    let eventFeed: AsyncStream<SessionEvent>.Continuation
    let officialCode: String?
    var recipients = Set<String>()
    var announcements = [SessionEvent]()
    var announcedRosters = [String: Data]()
    var rostersAhead = Set<String>()
    var typing = TypingState()
    var versionMismatch: VersionMismatch?

    public nonisolated let changes: AsyncStream<Void>
    public nonisolated let events: AsyncStream<SessionEvent>

    public init(
        directory: URL,
        deviceSecret: any DeviceSecretStore,
        parameters: Argon2Parameters? = nil,
        officialStadium: String? = OfficialStadium.invitation,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) throws {
        self.directory = try ProtectedDirectory(url: directory)
        backupParameters = parameters ?? BackupFile.production
        self.now = now
        officialCode = officialStadium
        (changes, changeFeed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (events, eventFeed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(128))
        vault = PinVault(
            directory: self.directory, deviceSecret: deviceSecret, parameters: parameters ?? PinVault.production, now: now
        )
    }

    public var presence: VaultPresence {
        guard vault.isInitialized else { return .absent }
        return vault.isReadable && FileManager.default.fileExists(atPath: storeFile.path) ? .present : .unreadable
    }

    public var isUnlocked: Bool { opened != nil }
    public var lockedUntil: Int64 { vault.lockedUntil }
    public var attemptsBeforeLockout: Int { vault.attemptsBeforeLockout }

    public func create(pin: String, nickname: String) throws {
        guard PinPolicy.accepts(pin) else { throw VaultFailure.invalidPin }
        let name = DisplayName.sanitize(nickname)
        guard !name.isEmpty else { throw CryptoFailure.invalidInput }
        let dataKey = try vault.prepare()
        defer { dataKey.erase() }
        _ = removeStoreFiles()
        let records = try RecordStore(file: storeFile, dataKey: dataKey, creating: true)
        let owner = try LocalIdentity.generate(nickname: name, createdAt: now())
        try SessionStorage.save(owner, in: records)
        owner.erase()
        let storage = try SessionStorage(records: records)
        try vault.commit(dataKey, pin: pin)
        opened = storage
    }

    public func backupContents() throws -> BackupContents {
        let size = try FileManager.default.attributesOfItem(atPath: storeFile.path)[.size] as? NSNumber
        var seed = try stored().records.get(.onion, id: SessionStorage.onionID)
        defer { seed?.erase() }
        return BackupContents(bytes: size?.int64Value ?? 0, hasOnionAddress: seed != nil)
    }

    public func exportBackup(to file: URL, passphrase: String, pin: String) throws -> UnlockOutcome {
        guard BackupFile.accepts(passphrase: passphrase) else { throw BackupFailure.weakPassphrase }
        let confirmed = try confirm(pin: pin)
        guard let dataKey = confirmed.dataKey else { return confirmed.outcome }
        dataKey.erase()
        try writeBackup(to: file, passphrase: passphrase)
        return .success
    }

    public func exportBackup(to file: URL, passphrase: String, dataKey: SecretBytes) throws -> Bool {
        guard BackupFile.accepts(passphrase: passphrase) else { throw BackupFailure.weakPassphrase }
        guard try confirm(dataKey: dataKey) else { return false }
        try writeBackup(to: file, passphrase: passphrase)
        return true
    }

    private func writeBackup(to file: URL, passphrase: String) throws {
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        do {
            let writer = try BackupWriter(file, passphrase: passphrase, parameters: backupParameters)
            defer { writer.close() }
            try storage.export(to: writer)
            try writer.finish()
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    public func restoreBackup(from file: URL, passphrase: String, pin: String) throws {
        guard PinPolicy.accepts(pin) else { throw VaultFailure.invalidPin }
        guard !vault.isInitialized else { throw VaultFailure.alreadyInitialized }
        let reader = try BackupReader(file, passphrase: passphrase)
        defer { reader.close() }
        let dataKey = try vault.prepare()
        defer { dataKey.erase() }
        _ = removeStoreFiles()
        let records = try RecordStore(file: storeFile, dataKey: dataKey, creating: true)
        do {
            let storage = try records.transaction { try SessionStorage.restore(from: reader, into: records) }
            try vault.commit(dataKey, pin: pin)
            opened = storage
        } catch {
            records.erase()
            _ = removeStoreFiles()
            throw error
        }
    }

    public func unlock(pin: String) throws -> UnlockOutcome {
        switch try vault.attempt(pin, detectsDuress: true) {
        case .duress: return .duress
        case .wrong: return .wrong
        case .lockedOut(let until): return .lockedOut(untilMillis: until)
        case .success(let dataKey):
            defer { dataKey.erase() }
            try open(with: dataKey)
            return .success
        }
    }

    public func unlock(dataKey: SecretBytes) throws -> UnlockOutcome {
        let until = vault.lockedUntil
        guard until <= now() else { return .lockedOut(untilMillis: until) }
        do {
            try open(with: dataKey)
            vault.forgetFailures()
            return .success
        } catch StoreFailure.wrongKey {
            return .wrong
        }
    }

    public func confirm(pin: String) throws -> (outcome: UnlockOutcome, dataKey: SecretBytes?) {
        guard opened != nil else { throw VaultFailure.locked }
        switch try vault.attempt(pin) {
        case .success(let dataKey): return (.success, dataKey)
        case .wrong, .duress: return (.wrong, nil)
        case .lockedOut(let until): return (.lockedOut(untilMillis: until), nil)
        }
    }

    public func confirm(dataKey: SecretBytes) throws -> Bool {
        guard opened != nil else { throw VaultFailure.locked }
        do {
            try RecordStore(file: storeFile, dataKey: dataKey, creating: false).erase()
            return true
        } catch StoreFailure.wrongKey { return false }
    }

    public func changePin(current: String, new: String) throws -> UnlockOutcome {
        guard PinPolicy.accepts(new) else { throw VaultFailure.invalidPin }
        let confirmed = try confirm(pin: current)
        if let dataKey = confirmed.dataKey {
            defer { dataKey.erase() }
            try vault.commit(dataKey, pin: new)
        }
        return confirmed.outcome
    }

    public func setDuressPin(_ pin: String, current: String) throws -> UnlockOutcome {
        guard PinPolicy.accepts(pin) else { throw VaultFailure.invalidPin }
        let confirmed = try confirm(pin: current)
        guard let dataKey = confirmed.dataKey else { return confirmed.outcome }
        dataKey.erase()
        try vault.setDuressPin(pin)
        return .success
    }

    public func clearDuressPin() throws {
        guard opened != nil else { throw VaultFailure.locked }
        try vault.clearDuressPin()
    }

    public func lock() async {
        radarExchange.close()
        opened?.erase()
        opened = nil
        recipients = []
        announcements = []
        announcedRosters = [:]
        rostersAhead = []
        typing.clear()
        versionMismatch = nil
        let closing = links.values.map(\.connection) + confirming.values
        links = [:]
        for connection in closing { await connection.close() }
    }

    public func disconnect(localOnly: Bool = false) async {
        await closeLinks { !localOnly || AddressSharing.isLocal($0) }
    }

    public func disconnectOnion() async { await closeLinks { !AddressSharing.isLocal($0) } }

    private func closeLinks(where matches: (String) -> Bool) async {
        let closing = links.filter { matches($0.value.connection.remoteAddress) }
        for id in closing.keys { links[id] = nil }
        changeFeed.yield()
        for connection in closing.values.map(\.connection) + confirming.values.filter({ matches($0.remoteAddress) }) { await connection.close() }
    }

    public func isConnected(to contactID: String) -> Bool { links[contactID] != nil }

    public func wipe() async -> Bool {
        let destroyed = vault.destroy()
        opened?.erase()
        opened = nil
        let removed = removeStoreFiles()
        await lock()
        return removed && destroyed
    }

    public func snapshot() throws -> SessionSnapshot {
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        var snapshot = SessionSnapshot()
        snapshot.identity = IdentitySummary(
            stadeID: storage.owner.id, nickname: storage.owner.nickname,
            fingerprint: try Fingerprint.text(of: storage.owner.signing.publicKey),
            signingKey: storage.owner.signing.publicKey
        )
        snapshot.settings = try storage.settings
        snapshot.hasDuressPin = vault.hasDuressPin
        snapshot.chats = try storage.contacts().filter { $0.kind == .direct }.map { try summary(of: $0, in: storage) }
            .sorted { $0.lastActivity > $1.lastActivity }
        snapshot.groups = try groupSummaries(in: storage)
        snapshot.stadiums = try stadiumSummaries(in: storage)
        snapshot.pendingJoins = try pendingJoins(in: storage)
        snapshot.versionMismatch = versionMismatch
        return snapshot
    }

    public func update(_ change: @Sendable (inout SessionSettings) -> Void) throws {
        let storage = try stored()
        var settings = try storage.settings
        change(&settings)
        try storage.save(settings)
    }

    public func invitation(addresses: [String] = []) throws -> String {
        try Invitation.create(owner: try stored().owner, addresses: addresses)
    }

    public func openInvitationWindow() throws {
        let until = now() + Self.invitationWindow
        try update { $0.invitationsOpenUntil = until }
    }

    public func closeInvitationWindow() throws { try update { $0.invitationsOpenUntil = 0 } }

    public func accept(_ code: String, alias: String) throws -> Acceptance {
        let storage = try stored()
        let invitation: Invitation
        switch Invitation.parse(code) {
        case .failure(let failure): throw AcceptFailure.invalid(failure)
        case .success(let parsed): invitation = parsed
        }
        guard invitation.identity.signing != storage.owner.signing.publicKey else { throw AcceptFailure.ownInvitation }
        let name = DisplayName.sanitize(alias)
        if var known = try storage.contact(invitation.stadeID) {
            guard known.identity.isSamePerson(as: invitation.identity) else { throw ProtocolFailure.identityMismatch }
            if !name.isEmpty { known.nickname = name }
            known.addresses = AddressSharing.merged(known.addresses, fresh: invitation.addresses)
            if !known.hasSession { known.identity = invitation.identity }
            let promotes = known.kind != .direct
            known.kind = .direct
            known.isReAdding = !hasConfirmedLink(to: known.id)
            try storage.records.transaction {
                try storage.save(known)
                try storage.setForgotten(known.id, false)
                if promotes {
                    try queue(GroupWire.promotion, for: known, in: storage)
                    if known.hasSession { try greetDirectContact(known, in: storage) }
                }
            }
            flushRecipients()
            return Acceptance(contactID: known.id, isNew: false)
        }
        try storage.setForgotten(invitation.stadeID, false)
        try storage.save(ContactRecord(
            id: invitation.stadeID, nickname: name.isEmpty ? DisplayName.sanitize(invitation.nickname) : name,
            identity: invitation.identity, addresses: invitation.addresses, createdAt: now(), isReAdding: true
        ))
        return Acceptance(contactID: invitation.stadeID, isNew: true)
    }

    public func contact(_ id: String) throws -> ContactDetail? {
        let storage = try stored()
        guard let contact = try storage.contact(id), contact.kind == .direct else { return nil }
        return ContactDetail(
            id: contact.id, nickname: contact.nickname, isVerified: contact.isVerified, hasSession: contact.hasConfirmedSession,
            isConnected: hasConfirmedLink(to: id), addressCount: contact.addresses.count,
            localAddress: contact.addresses.last(where: AddressSharing.isLocal).flatMap(LocalAddress.init),
            safetyNumber: try Fingerprint.safetyNumber(storage.owner.signing.publicKey, contact.identity.signing),
            signingKey: contact.identity.signing,
            isMuted: contact.isMuted
        )
    }

    public func expectedPeer(_ id: String) throws -> ExpectedPeer? {
        try stored().contact(id).map { ExpectedPeer(stadeID: $0.id, identity: $0.identity) }
    }

    public func rename(_ id: String, to nickname: String) throws {
        let name = DisplayName.sanitize(nickname)
        guard !name.isEmpty else { return }
        try change(id) { $0.nickname = name }
    }

    public func setVerified(_ id: String, _ isVerified: Bool) throws { try change(id) { $0.isVerified = isVerified } }
    public func markRead(_ id: String) throws { try change(id) { $0.unread = 0 } }

    public func removeContact(_ id: String) async throws {
        let storage = try stored()
        guard let contact = try storage.contact(id) else { return }
        if try storage.isNeeded(id) { return try storage.hideContact(contact) }
        try storage.removeContact(id, forgetting: true)
        await links.removeValue(forKey: id)?.connection.close()
    }

    public func messages(with contactID: String) throws -> [ChatMessage] { try conversation(with: contactID).messages }

    public func conversation(with contactID: String) throws -> Conversation {
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        var conversation = Conversation()
        let messages: [OpenMessage<ChatMessage>] = try storage.openMessages(.message, in: contactID)
        conversation.messages = messages.filter { !$0.record.isOutgoing || $0.content.kind != .control }.map(\.record)
        conversation.vanishing = try currentVanishSession(with: contactID, in: storage)
        return conversation
    }

    public func send(_ text: String, to contactID: String, replyingTo target: String? = nil) async throws {
        try deliver([OutgoingContent.text(text).body], to: contactID, replyingTo: target)
    }

    public func send(
        _ contents: [OutgoingContent], to contactID: String, replyingTo target: String? = nil, clearingDraft: Bool = false
    ) throws {
        try deliver(contents.map(\.body), to: contactID, replyingTo: target, clearingDraft: clearingDraft)
    }

    public func send(_ image: MessageImage, caption: String = "", to contactID: String, replyingTo target: String? = nil) async throws {
        try await deliver(image.body(caption: KotlinText.trimmed(caption)), to: contactID, replyingTo: target)
    }

    func deliver(_ body: String, to contactID: String, replyingTo target: String?) async throws {
        try deliver([body], to: contactID, replyingTo: target)
    }

    private func deliver(_ bodies: [String], to contactID: String, replyingTo target: String?, clearingDraft: Bool = false) throws {
        guard !bodies.isEmpty else { throw MessageFailure.empty }
        let storage = try stored(), time = now()
        let contact = try knownContact(contactID, in: storage)
        if let target, try storage.message(target, with: contactID) == nil { throw MessageFailure.unknownMessage }
        try storage.records.transaction {
            for (index, body) in bodies.enumerated() {
                try enqueue(body, at: time + Int64(index), for: contact, replyingTo: target, in: storage)
            }
            if clearingDraft { try storage.change(chat: contactID) { $0.draft = nil } }
        }
        offerSoon(to: contactID)
    }

    func offerSoon(to contactID: String) {
        recipients.insert(contactID)
        flushRecipients()
    }

    func enqueue(
        _ body: String, id: String? = nil, at time: Int64? = nil, for contact: ContactRecord, replyingTo target: String?, in storage: SessionStorage
    ) throws {
        let session = try currentVanishSession(with: contact.id, in: storage)
        var message = try newMessage(target.map { MessageBody.reply(to: $0, body) } ?? body, id: id, at: time, to: contact.id)
        message.timestamp = try following(message.timestamp, in: contact.id, storage)
        message.vanishing = session.map { VanishMark(sessionID: $0.id, deadline: $0.deadline) }
        try queue(message, for: contact, in: storage)
    }

    public func react(with emoji: String, to messageID: String, in contactID: String) async throws {
        guard !emoji.isEmpty else { throw MessageFailure.empty }
        let storage = try stored()
        let contact = try knownContact(contactID, in: storage)
        guard var target = try storage.message(messageID, with: contactID) else { throw MessageFailure.unknownMessage }
        let adds = target.ownReaction != emoji
        target.ownReaction = adds ? emoji : nil
        try storage.records.transaction {
            try storage.save(target)
            try queue(.reaction(target: messageID, adds: adds, emoji: emoji), for: contact, in: storage)
        }
        offerSoon(to: contactID)
    }

    public func startVanishing(in contactID: String, for duration: Int64) async throws {
        guard VanishDuration.options.contains(duration) else { throw MessageFailure.invalidDuration }
        let storage = try stored()
        let contact = try knownContact(contactID, in: storage)
        let session = VanishSession(id: try newID(), contactID: contactID, startedAt: now(), duration: duration)
        try storage.records.transaction {
            try storage.save(session)
            try queue(.vanishStart(id: session.id, startedAt: session.startedAt, duration: duration), for: contact, in: storage)
        }
        offerSoon(to: contactID)
    }

    public func stopVanishing(in contactID: String) async throws {
        let storage = try stored()
        let contact = try knownContact(contactID, in: storage)
        guard let session = try currentVanishSession(with: contactID, in: storage) else { return }
        try storage.records.transaction {
            try storage.endVanishSession(session)
            try queue(.vanishCancel(id: session.id), for: contact, in: storage)
        }
        offerSoon(to: contactID)
    }

    public func serve(
        _ connection: any PeerConnection,
        outbound: Bool,
        expecting expected: ExpectedPeer? = nil,
        addresses: [String] = [],
        stepLimit: Duration = HandshakeNegotiator.stepLimit,
        onConnected: @Sendable () -> Void = {}
    ) async throws {
        do {
            let storage = try stored(), opening = ObjectIdentifier(storage), started = keyChanges, attempt = UUID()
            defer { for (contactID, holder) in reserved where holder.attempt == attempt { reserved[contactID] = nil } }
            let negotiator = HandshakeNegotiator(owner: storage.owner, directory: self, addresses: addresses, stepLimit: stepLimit)
            let negotiated = try await negotiator.negotiate(over: connection, outbound: outbound, expecting: expected) { milestone, contactID in
                switch milestone {
                case .asksForNewKeys: try await self.reserve(contactID, for: attempt, since: started)
                case .peerVerified: await self.noteVerified(contactID, by: attempt)
                case .keysReady(let negotiated):
                    try await self.commit(negotiated, for: attempt, since: started, isExpected: expected != nil, opening: opening)
                }
            }
            let contactID = negotiated.peer.stadeID
            guard opened === storage else { throw VaultFailure.locked }
            let isKnown = try storage.contact(contactID) != nil
            guard isKnown || (expected == nil && negotiated.awaitsConfirmation) else { throw ProtocolFailure.notAdmitted }
            var early: WireRecord?
            if negotiated.awaitsConfirmation {
                confirming[attempt] = connection
                defer { confirming[attempt] = nil }
                let confirmed = try await confirm(negotiated, over: connection, within: stepLimit)
                guard opened === storage else { throw VaultFailure.locked }
                if isKnown, try storage.contact(contactID) == nil { throw ProtocolFailure.notAdmitted }
                try register(negotiated, with: confirmed.ratchet)
                early = confirmed.record
            } else if !negotiated.isNew {
                try refuseDuplicate(outbound: outbound, of: contactID, prefersOutbound: storage.owner.id < contactID)
                try resume(negotiated.peer)
            }
            let link = Link(
                connection: connection, outbound: outbound, wireProtocol: negotiated.peer.wireProtocol,
                awaitsProof: try storage.contact(contactID)?.isUnproven ?? false
            )
            let replaced = claim(link, for: contactID)
            if reserved[contactID]?.attempt == attempt { reserved[contactID] = nil }
            defer { release(link, of: contactID) }
            try greet(contactID)
            await replaced?.close()
            onConnected()
            eventFeed.yield(.contactConnected(id: contactID, isNew: negotiated.isNew))
            let pinger = Task { await self.keepAlive(link, of: contactID) }
            defer { pinger.cancel() }
            if negotiated.isNew { try await connection.send(WireRecord(type: .ping, payload: Data()).encoded()) }
            if let early { try await receive(early, over: link, from: contactID) }
            await offerOutgoing(to: contactID)
            while let frame = try await connection.receive() {
                guard links[contactID]?.id == link.id else { break }
                guard let record = WireRecord(frame: frame) else { continue }
                links[contactID]?.lastHeard = .now
                if record.type == .bye { break }
                try await receive(record, over: link, from: contactID)
            }
            await connection.close()
        } catch {
            await connection.close()
            throw error
        }
    }

    private func receive(_ record: WireRecord, over link: Link, from contactID: String) async throws {
        let answer = try handle(record, from: contactID)
        flushRecipients()
        if record.type == .ping || record.type == .acknowledgement { try prove(contactID) }
        if let answer { try await link.connection.send(answer.encoded()) }
    }

    private func isLive(_ contactID: String) -> Bool {
        links[contactID].map { $0.lastHeard.duration(to: .now) <= Self.staleAfter } ?? false
    }

    private func refuseDuplicate(outbound: Bool, of contactID: String, prefersOutbound: Bool) throws {
        if outbound != prefersOutbound, isLive(contactID) { throw ProtocolFailure.sessionUnavailable }
    }

    private func reserve(_ contactID: String, for attempt: UUID, since started: Int) async throws {
        let end = ContinuousClock.now + Self.unverifiedLimit
        while let holder = reserved[contactID], !holder.isVerified, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard reserved[contactID]?.isVerified != true, changedKeys[contactID, default: 0] <= started
        else { throw ProtocolFailure.sessionUnavailable }
        reserved[contactID] = Reservation(attempt: attempt)
    }

    private func noteVerified(_ contactID: String, by attempt: UUID) {
        if reserved[contactID]?.attempt == attempt { reserved[contactID]?.isVerified = true }
    }

    private func commit(
        _ negotiated: Negotiated, for attempt: UUID, since started: Int, isExpected: Bool, opening: ObjectIdentifier
    ) throws {
        let storage = try stored(), contactID = negotiated.peer.stadeID
        guard ObjectIdentifier(storage) == opening else { throw VaultFailure.locked }
        let known = try storage.contact(contactID)
        if isExpected, known == nil { throw ProtocolFailure.notAdmitted }
        let isFree = reserved[contactID].map { $0.attempt == attempt } ?? true
        guard isFree, changedKeys[contactID, default: 0] <= started,
              known?.isUnproven != true || !isLive(contactID)
        else { throw ProtocolFailure.sessionUnavailable }
        reserved[contactID] = Reservation(attempt: attempt, isVerified: true)
        if !negotiated.awaitsConfirmation { try register(negotiated, with: ratchet(for: negotiated, in: storage)) }
    }

    private func confirm(
        _ negotiated: Negotiated, over connection: any PeerConnection, within limit: Duration
    ) async throws -> (ratchet: DoubleRatchet, record: WireRecord?) {
        let storage = try stored(), peer = negotiated.peer, own = storage.owner.signing.publicKey, id = try newID()
        var ratchet = try ratchet(for: negotiated, in: storage)
        let draft = ContactRecord(id: peer.stadeID, nickname: "", identity: peer.identity, addresses: [], createdAt: 0)
        let probe = try sealed(PresenceBody.typing(false).encoded, id: id, timestamp: now(), for: draft, with: &ratchet, in: storage)
        let frame = try probe.envelope.record(wireProtocol: peer.wireProtocol).encoded(), end = ContinuousClock.now + limit
        try await withDeadline(limit) { try await connection.send(frame) }
        while let frame = try await withDeadline(ContinuousClock.now.duration(to: end), { try await connection.receive() }) {
            guard let record = WireRecord(frame: frame) else { continue }
            switch record.type {
            case .acknowledgement:
                if Acknowledgement(json: record.payload)?.messageID == id { return (ratchet, nil) }
            case .message, .binaryMessage:
                guard let envelope = MessageEnvelope(record: record) else { continue }
                let associated = try MessageEnvelope.associatedData(
                    own, peer.identity.signing, messageID: envelope.messageID, timestamp: envelope.timestamp
                )
                var opening = ratchet
                if opening.decrypt(envelope.ratchetFrame, associatedData: associated) != nil { return (ratchet, record) }
            case .ping:
                continue
            default:
                throw ProtocolFailure.closed
            }
        }
        throw ProtocolFailure.closed
    }

    private func claim(_ link: Link, for contactID: String) -> (any PeerConnection)? {
        let current = links[contactID]
        links[contactID] = link
        if versionMismatch?.contactID == contactID { versionMismatch = nil }
        noteSeen(contactID)
        changeFeed.yield()
        return current?.connection
    }

    private func prove(_ contactID: String) throws {
        guard links[contactID]?.awaitsProof == true else { return }
        try change(contactID) { $0.isUnproven = false }
        links[contactID]?.awaitsProof = false
        noteKeyChange(contactID)
    }

    private func noteKeyChange(_ contactID: String) {
        keyChanges += 1
        changedKeys[contactID] = keyChanges
    }

    func hasConfirmedLink(to contactID: String) -> Bool { isConnected(to: contactID) }

    private func release(_ link: Link, of contactID: String) {
        guard links[contactID]?.id == link.id else { return }
        links[contactID] = nil
        typing.set(contactID, false)
        noteSeen(contactID)
        changeFeed.yield()
    }

    private func keepAlive(_ link: Link, of contactID: String) async {
        while (try? await Task.sleep(for: Self.pingInterval)) != nil {
            guard let current = links[contactID], current.id == link.id else { return }
            guard current.lastHeard.duration(to: .now) <= Self.silenceLimit,
                  let ping = try? WireRecord(type: .ping, payload: Data()).encoded(), (try? await link.connection.send(ping)) != nil
            else { return await link.connection.close() }
        }
    }

    private var storeFile: URL { directory.file(RecordStore.fileName) }

    func stored() throws -> SessionStorage {
        guard let opened else { throw VaultFailure.locked }
        return opened
    }

    private func open(with dataKey: SecretBytes) throws {
        let storage = try SessionStorage(records: RecordStore(file: storeFile, dataKey: dataKey, creating: false))
        try storage.pruneProcessed(now: now())
        try storage.endExpiredVanishSessions(now: now())
        opened?.erase()
        opened = storage
    }

    private func removeStoreFiles() -> Bool {
        let files = ["", "-journal", "-wal", "-shm"].map { directory.file(RecordStore.fileName + $0) }
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            _ = DurableFile.overwriteWithZeros(file)
            unlink(file.path)
        }
        DurableFile.synchronizeDirectory(directory.url)
        return !files.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    func change(_ id: String, _ body: (inout ContactRecord) -> Void) throws {
        let storage = try stored()
        guard let known = try storage.contact(id) else { return }
        var changed = known
        body(&changed)
        if changed != known { try storage.save(changed) }
    }

    private func summary(of contact: ContactRecord, in storage: SessionStorage) throws -> ChatSummary {
        let last = try storage.newestBrief(of: ChatMessage.self, in: contact.id)
        return ChatSummary(
            id: contact.id, nickname: contact.nickname, isVerified: contact.isVerified, hasSession: contact.hasConfirmedSession,
            isConnected: hasConfirmedLink(to: contact.id), unread: contact.unread,
            preview: last?.preview,
            lastActivity: last?.timestamp ?? contact.createdAt, signingKey: contact.identity.signing, isMuted: contact.isMuted
        )
    }

    func newID() throws -> String { try CoreCrypto.randomBytes(16).hexadecimal }

    func newMessage(_ body: String, id: String? = nil, at time: Int64? = nil, to contactID: String) throws -> ChatMessage {
        ChatMessage(id: try id ?? newID(), contactID: contactID, body: body, timestamp: time ?? now(), state: .waitingForSession)
    }

    func arrival(of time: Int64) -> Int64 {
        let present = now()
        return time > present + Self.clockTolerance ? present : max(time, 0)
    }

    private func following(_ time: Int64, in contactID: String, _ storage: SessionStorage) throws -> Int64 {
        guard let last = try storage.newestBrief(of: ChatMessage.self, in: contactID)?.timestamp, last <= now() + 2 * Self.clockTolerance
        else { return time }
        return max(time, last + 1)
    }

    func knownContact(_ id: String, in storage: SessionStorage) throws -> ContactRecord {
        guard let contact = try storage.contact(id), contact.kind == .direct else { throw MessageFailure.unknownContact }
        return contact
    }

    private func currentVanishSession(with contactID: String, in storage: SessionStorage) throws -> VanishSession? {
        let time = now()
        return try storage.vanishSessions(with: contactID).first { time < $0.deadline }
    }

    private func queue(_ control: ControlBody, for contact: ContactRecord, in storage: SessionStorage) throws {
        try queue(newMessage(control.encoded, to: contact.id), for: contact, in: storage)
    }

    func queue(_ message: ChatMessage, for contact: ContactRecord, in storage: SessionStorage) throws {
        if var ratchet = try storage.ratchet(for: contact) {
            try seal(message, for: contact, with: &ratchet, in: storage)
            try storage.save(ratchet, for: contact.id)
        } else {
            guard message.body.utf8.count <= Self.waitingLimit else { throw MessageFailure.tooLong }
            try storage.save(message)
        }
    }

    private func seal(
        _ message: ChatMessage, for contact: ContactRecord, with ratchet: inout DoubleRatchet, in storage: SessionStorage
    ) throws {
        let body = message.vanishing?.wrap(message.body) ?? message.body
        let outgoing = try sealed(body, id: message.id, timestamp: message.timestamp, for: contact, with: &ratchet, in: storage)
        var sealed = message
        sealed.state = .sealed
        try storage.save(sealed)
        try storage.save(outgoing, to: contact.id)
    }

    func sealed(
        _ body: String, id: String, timestamp: Int64, for contact: ContactRecord, with ratchet: inout DoubleRatchet,
        in storage: SessionStorage
    ) throws -> OutgoingRecord {
        let associated = try MessageEnvelope.associatedData(
            storage.owner.signing.publicKey, contact.identity.signing, messageID: id, timestamp: timestamp
        )
        let frame = try ratchet.encrypt(Data(body.utf8), associatedData: associated)
        let outgoing = OutgoingRecord(messageID: id, timestamp: timestamp, frame: frame)
        guard outgoing.envelope.json.count <= WireRecord.maximumPayload else { throw MessageFailure.tooLong }
        return outgoing
    }

    private func resume(_ peer: Hello) throws {
        let storage = try stored()
        guard try storage.contact(peer.stadeID)?.identity.isSamePerson(as: peer.identity) == true else {
            throw ProtocolFailure.identityMismatch
        }
        try change(peer.stadeID) {
            $0.addresses = AddressSharing.merged($0.addresses, fresh: peer.addresses)
            $0.groupProtocol = GroupWire.supported(peer.groupProtocol)
            $0.isReAdding = false
            $0.isUnproven = false
        }
        try storage.setForgotten(peer.stadeID, false)
        noteKeyChange(peer.stadeID)
    }

    private func ratchet(for negotiated: Negotiated, in storage: SessionStorage) throws -> DoubleRatchet {
        guard case .established(let rootKey, let isAlice) = negotiated.session else { throw ProtocolFailure.unexpectedRecord }
        defer { rootKey.erase() }
        return try rootKey.withData {
            try DoubleRatchet(
                rootKey: $0.from(0), ownAgreement: storage.owner.handshake, ownKem: storage.owner.kem,
                peerAgreementKey: negotiated.peer.identity.handshake, peerKemKey: negotiated.peer.identity.kem, isAlice: isAlice
            )
        }
    }

    private func register(_ negotiated: Negotiated, with established: DoubleRatchet) throws {
        let storage = try stored()
        let peer = negotiated.peer
        let known = try storage.contact(peer.stadeID)
        guard known?.identity.isSamePerson(as: peer.identity) ?? true else { throw ProtocolFailure.identityMismatch }
        var contact = known ?? ContactRecord(
            id: peer.stadeID, nickname: DisplayName.sanitize(peer.nickname), identity: peer.identity,
            addresses: peer.addresses, createdAt: now()
        )
        contact.identity = peer.identity
        contact.addresses = AddressSharing.merged(contact.addresses, fresh: peer.addresses)
        contact.hasSession = true
        contact.groupProtocol = GroupWire.supported(peer.groupProtocol)
        contact.isReAdding = false
        contact.kind = try kind(of: known, negotiated: negotiated, in: storage)
        contact.unconfirmedLink = nil
        contact.isUnproven = !negotiated.awaitsConfirmation
        var ratchet = established
        try storage.endExpiredVanishSessions(now: now())
        try storage.records.transaction {
            try storage.save(contact)
            try storage.removeAllOutgoing(to: contact.id)
            for message in try storage.messages(with: contact.id) where message.state == .waitingForSession || message.state == .sealed {
                try seal(message, for: contact, with: &ratchet, in: storage)
            }
            try resealParcels(for: contact, with: &ratchet, in: storage)
            try storage.save(ratchet, for: contact.id)
            try storage.setForgotten(contact.id, false)
            try queueOwnProfile(for: contact, in: storage)
        }
        noteKeyChange(contact.id)
    }

    func offerOutgoing(to contactID: String) async {
        guard let link = links[contactID], !link.isOffering else { return }
        links[contactID]?.isOffering = true
        defer { if links[contactID]?.id == link.id { links[contactID]?.isOffering = false } }
        while let current = links[contactID], current.id == link.id, let storage = opened,
              let next = try? storage.nextOutgoing(to: contactID, after: current.offered) {
            links[contactID]?.offered = next.sequence
            do {
                try await link.connection.send(next.record.envelope.record(wireProtocol: link.wireProtocol).encoded())
            } catch {
                await link.connection.close()
                return
            }
        }
    }

    func keepingPendingWork<Value>(_ change: () throws -> Value) throws -> Value {
        let known = (recipients, announcements, announcedRosters, rostersAhead)
        do {
            return try change()
        } catch {
            (recipients, announcements, announcedRosters, rostersAhead) = known
            throw error
        }
    }

    private func handle(_ record: WireRecord, from contactID: String) throws -> WireRecord? {
        let storage = try stored()
        if record.type != .ping { changeFeed.yield() }
        switch record.type {
        case .message, .binaryMessage:
            guard let envelope = MessageEnvelope(record: record) else { return nil }
            do {
                guard try keepingPendingWork({ try receive(envelope, from: contactID, in: storage) }) else { return nil }
            } catch is DeferredEnvelope {
                return nil
            }
            return WireRecord(type: .acknowledgement, payload: Acknowledgement(messageID: envelope.messageID).json)
        case .acknowledgement:
            guard let messageID = Acknowledgement(json: record.payload)?.messageID else { return nil }
            let farewell = try storage.records.transaction { () -> Bool in
                guard try storage.removeOutgoing(messageID, to: contactID) else { return false }
                try markDelivered(messageID, to: contactID, in: storage)
                return try acknowledgeParcel(messageID, to: contactID, in: storage)
            }
            if farewell { release(subscriber: contactID) }
            return nil
        default:
            return nil
        }
    }

    private func markDelivered(_ messageID: String, to contactID: String, in storage: SessionStorage) throws {
        guard var message = try storage.message(messageID, with: contactID), message.isOutgoing, message.state == .sealed else { return }
        if message.isOutgoingControl { return try storage.removeMessage(messageID, with: contactID) }
        message.state = .delivered
        try storage.save(message)
    }

    private func receive(_ envelope: MessageEnvelope, from contactID: String, in storage: SessionStorage) throws -> Bool {
        if try storage.isProcessed(envelope.messageID, from: contactID) { return true }
        guard var contact = try storage.contact(contactID), var ratchet = try storage.ratchet(for: contact) else { return false }
        let associated = try MessageEnvelope.associatedData(
            storage.owner.signing.publicKey, contact.identity.signing, messageID: envelope.messageID, timestamp: envelope.timestamp
        )
        guard let plaintext = ratchet.decrypt(envelope.ratchetFrame, associatedData: associated) else {
            announce(.decryptFailed(id: contactID))
            return false
        }
        try storage.records.transaction {
            try storage.save(ratchet, for: contactID)
            try storage.markProcessed(envelope.messageID, from: contactID, at: now())
            try apply(plaintext.lossyText, envelope, from: &contact, in: storage)
        }
        return true
    }

    func apply(
        _ body: String, _ envelope: MessageEnvelope, from contact: inout ContactRecord, in storage: SessionStorage
    ) throws {
        if try applyRoom(body, envelope, from: contact, in: storage) { return }
        guard contact.kind == .direct else { return }
        guard MessageBody(body).kind != .control else {
            if let presence = PresenceBody(body) { return try apply(presence, from: contact, in: storage) }
            return try apply(ControlBody(body), from: contact.id, in: storage)
        }
        guard try storage.message(envelope.messageID, with: contact.id) == nil else { return }
        let time = try following(arrival(of: envelope.timestamp), in: contact.id, storage)
        var message = ChatMessage(
            id: envelope.messageID, contactID: contact.id, body: body, timestamp: time, state: .received
        )
        if let tagged = VanishMark.unwrap(body) {
            guard try adopt(tagged.mark, from: contact.id, in: storage) else { return }
            message = ChatMessage(
                id: envelope.messageID, contactID: contact.id, body: tagged.inner, timestamp: time, state: .received,
                vanishing: tagged.mark
            )
        }
        try storage.save(message)
        contact.unread += 1
        try storage.save(contact)
        try noteReceived(from: contact.id, in: storage)
    }

    private func apply(_ control: ControlBody?, from contactID: String, in storage: SessionStorage) throws {
        switch control {
        case .reaction(let target, let adds, let emoji):
            guard emoji.utf8.count <= Self.reactionLimit,
                  var message = try storage.message(target, with: contactID), !message.isOutgoingControl
            else { return }
            message.peerReaction = adds ? emoji : nil
            try storage.save(message)
        case .vanishStart(let id, let startedAt, let duration):
            let time = now()
            let session = VanishSession(id: id, contactID: contactID, startedAt: min(startedAt, time), duration: duration)
            guard (1...VanishDuration.maximum).contains(duration), startedAt > time - duration,
                  try !storage.vanishSessions(with: contactID).contains(where: { $0.id == id })
            else { return }
            try storage.save(session)
        case .vanishCancel(let id):
            guard let session = try storage.vanishSessions(with: contactID).first(where: { $0.id == id }) else { return }
            try storage.endVanishSession(session)
        case nil:
            return
        }
    }

    private func adopt(_ mark: VanishMark, from contactID: String, in storage: SessionStorage) throws -> Bool {
        let time = now()
        guard time < mark.deadline else { return false }
        let duration = min(mark.deadline - time, VanishDuration.maximum)
        if try storage.vanishSessions(with: contactID).contains(where: { $0.id == mark.sessionID }) { return true }
        try storage.save(VanishSession(id: mark.sessionID, contactID: contactID, startedAt: time, duration: duration))
        return true
    }
}
