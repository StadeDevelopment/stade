import Foundation
import StadeCrypto
import StadeStorage

public actor StadeSession {
    public static let invitationWindow: Int64 = 24 * 60 * 60 * 1000
    private static let previewDepth = 20
    private static let previewLength = 200

    private struct Link {
        let id = UUID()
        let connection: any PeerConnection
        let wireProtocol: Int
        var offered = Set<String>()
    }

    private let directory: ProtectedDirectory
    private let vault: PinVault
    private let now: @Sendable () -> Int64
    private var opened: SessionStorage?
    private var links = [String: Link]()

    public init(
        directory: URL,
        deviceSecret: any DeviceSecretStore,
        parameters: Argon2Parameters? = nil,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) throws {
        self.directory = try ProtectedDirectory(url: directory)
        self.now = now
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
        opened?.erase()
        opened = nil
        let closing = links.values
        links = [:]
        for link in closing { await link.connection.close() }
    }

    public func wipe() async -> Bool {
        await lock()
        let destroyed = vault.destroy()
        return removeStoreFiles() && destroyed
    }

    public func snapshot() throws -> SessionSnapshot {
        let storage = try storage()
        var snapshot = SessionSnapshot()
        snapshot.identity = IdentitySummary(
            stadeID: storage.owner.id, nickname: storage.owner.nickname,
            fingerprint: try Fingerprint.text(of: storage.owner.signing.publicKey)
        )
        snapshot.settings = try storage.settings
        snapshot.hasDuressPin = vault.hasDuressPin
        snapshot.chats = try storage.contacts().map { try summary(of: $0, in: storage) }
            .sorted { $0.lastActivity > $1.lastActivity }
        return snapshot
    }

    public func update(_ change: @Sendable (inout SessionSettings) -> Void) throws {
        let storage = try storage()
        var settings = try storage.settings
        change(&settings)
        try storage.save(settings)
    }

    public func invitation(addresses: [String] = []) throws -> String {
        try Invitation.create(owner: try storage().owner, addresses: addresses)
    }

    public func openInvitationWindow() throws {
        let until = now() + Self.invitationWindow
        try update { $0.invitationsOpenUntil = until }
    }

    public func accept(_ code: String, alias: String) throws -> Acceptance {
        let storage = try storage()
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
            try storage.save(known)
            return Acceptance(contactID: known.id, isNew: false)
        }
        try storage.save(ContactRecord(
            id: invitation.stadeID, nickname: name.isEmpty ? DisplayName.sanitize(invitation.nickname) : name,
            identity: invitation.identity, addresses: invitation.addresses, createdAt: now()
        ))
        return Acceptance(contactID: invitation.stadeID, isNew: true)
    }

    public func contact(_ id: String) throws -> ContactDetail? {
        let storage = try storage()
        guard let contact = try storage.contact(id) else { return nil }
        return ContactDetail(
            id: contact.id, nickname: contact.nickname, isVerified: contact.isVerified, hasSession: contact.hasSession,
            addressCount: contact.addresses.count,
            safetyNumber: try Fingerprint.safetyNumber(storage.owner.signing.publicKey, contact.identity.signing)
        )
    }

    public func expectedPeer(_ id: String) throws -> ExpectedPeer? {
        try storage().contact(id).map { ExpectedPeer(stadeID: $0.id, identity: $0.identity) }
    }

    public func rename(_ id: String, to nickname: String) throws {
        let name = DisplayName.sanitize(nickname)
        guard !name.isEmpty else { return }
        try change(id) { $0.nickname = name }
    }

    public func setVerified(_ id: String, _ isVerified: Bool) throws { try change(id) { $0.isVerified = isVerified } }
    public func markRead(_ id: String) throws { try change(id) { $0.unread = 0 } }

    public func removeContact(_ id: String) async throws {
        try storage().removeContact(id)
        await links.removeValue(forKey: id)?.connection.close()
    }

    public func messages(with contactID: String) throws -> [ChatMessage] {
        try storage().messages(with: contactID).filter { $0.content.kind != .control }
    }

    public func send(_ text: String, to contactID: String) async throws {
        let body = KotlinText.trimmed(text)
        guard !body.isEmpty else { throw MessageFailure.empty }
        guard MessageBody.isPlainText(body) else { throw MessageFailure.reserved }
        let storage = try storage()
        guard let contact = try storage.contact(contactID) else { throw MessageFailure.unknownContact }
        let message = ChatMessage(
            id: try CoreCrypto.randomBytes(16).hexadecimal, contactID: contactID, body: body,
            timestamp: now(), state: .waitingForSession
        )
        try storage.records.transaction {
            if var ratchet = try storage.ratchet(for: contact) {
                try seal(message, for: contact, with: &ratchet, in: storage)
                try storage.save(ratchet, for: contactID)
            } else {
                guard body.utf8.count <= WireRecord.maximumPayload / 2 else { throw MessageFailure.tooLong }
                try storage.save(message)
            }
        }
        await offerOutgoing(to: contactID)
    }

    public func serve(
        _ connection: any PeerConnection,
        outbound: Bool,
        expecting expected: ExpectedPeer? = nil,
        addresses: [String] = [],
        stepLimit: Duration = HandshakeNegotiator.stepLimit
    ) async throws {
        do {
            let negotiator = HandshakeNegotiator(owner: try storage().owner, directory: self, addresses: addresses, stepLimit: stepLimit)
            let negotiated = try await negotiator.negotiate(over: connection, outbound: outbound, expecting: expected)
            let contactID = negotiated.peer.stadeID
            guard links[contactID] == nil else { throw ProtocolFailure.sessionUnavailable }
            try register(negotiated)
            let link = Link(connection: connection, wireProtocol: negotiated.peer.wireProtocol)
            links[contactID] = link
            defer { if links[contactID]?.id == link.id { links[contactID] = nil } }
            await offerOutgoing(to: contactID)
            while let frame = try await connection.receive() {
                guard let record = WireRecord(frame: frame) else { continue }
                if record.type == .bye { break }
                if let answer = try handle(record, from: contactID) { try await connection.send(answer.encoded()) }
            }
            await connection.close()
        } catch {
            await connection.close()
            throw error
        }
    }

    private var storeFile: URL { directory.file(RecordStore.fileName) }

    private func storage() throws -> SessionStorage {
        guard let opened else { throw VaultFailure.locked }
        return opened
    }

    private func open(with dataKey: SecretBytes) throws {
        let storage = try SessionStorage(records: RecordStore(file: storeFile, dataKey: dataKey, creating: false))
        try storage.pruneProcessed(now: now())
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

    private func change(_ id: String, _ body: (inout ContactRecord) -> Void) throws {
        let storage = try storage()
        guard let known = try storage.contact(id) else { return }
        var changed = known
        body(&changed)
        if changed != known { try storage.save(changed) }
    }

    private func summary(of contact: ContactRecord, in storage: SessionStorage) throws -> ChatSummary {
        let last = try storage.messages(with: contact.id, newest: Self.previewDepth).last { $0.content.kind != .control }
        return ChatSummary(
            id: contact.id, nickname: contact.nickname, isVerified: contact.isVerified, hasSession: contact.hasSession,
            unread: contact.unread,
            preview: last.map {
                let content = $0.content
                let text = content.kind == .text ? content.content : content.caption
                return MessagePreview(kind: content.kind, text: String(text.prefix(Self.previewLength)), isOutgoing: $0.isOutgoing)
            },
            lastActivity: last?.timestamp ?? contact.createdAt
        )
    }

    private func seal(
        _ message: ChatMessage, for contact: ContactRecord, with ratchet: inout DoubleRatchet, in storage: SessionStorage
    ) throws {
        let associated = try MessageEnvelope.associatedData(
            storage.owner.signing.publicKey, contact.identity.signing, messageID: message.id, timestamp: message.timestamp
        )
        let frame = try ratchet.encrypt(Data(message.body.utf8), associatedData: associated)
        let outgoing = OutgoingRecord(messageID: message.id, timestamp: message.timestamp, frame: frame)
        guard outgoing.envelope.json.count <= WireRecord.maximumPayload else { throw MessageFailure.tooLong }
        var sealed = message
        sealed.state = .sealed
        try storage.save(sealed)
        try storage.save(outgoing, to: contact.id)
    }

    private func register(_ negotiated: Negotiated) throws {
        let storage = try storage()
        let peer = negotiated.peer
        let known = try storage.contact(peer.stadeID)
        guard known?.identity.isSamePerson(as: peer.identity) ?? true else { throw ProtocolFailure.identityMismatch }
        guard case .established(let rootKey, let isAlice) = negotiated.session else {
            try change(peer.stadeID) { $0.addresses = AddressSharing.merged($0.addresses, fresh: peer.addresses) }
            return
        }
        defer { rootKey.erase() }
        var contact = known ?? ContactRecord(
            id: peer.stadeID, nickname: DisplayName.sanitize(peer.nickname), identity: peer.identity,
            addresses: peer.addresses, createdAt: now()
        )
        contact.identity = peer.identity
        contact.addresses = AddressSharing.merged(contact.addresses, fresh: peer.addresses)
        contact.hasSession = true
        var ratchet = try rootKey.withData {
            try DoubleRatchet(
                rootKey: $0.from(0), ownAgreement: storage.owner.handshake, ownKem: storage.owner.kem,
                peerAgreementKey: peer.identity.handshake, peerKemKey: peer.identity.kem, isAlice: isAlice
            )
        }
        try storage.records.transaction {
            try storage.save(contact)
            try storage.removeAllOutgoing(to: contact.id)
            for message in try storage.messages(with: contact.id) where message.state == .waitingForSession || message.state == .sealed {
                try seal(message, for: contact, with: &ratchet, in: storage)
            }
            try storage.save(ratchet, for: contact.id)
        }
    }

    private func offerOutgoing(to contactID: String) async {
        while let link = links[contactID], let storage = opened,
              let next = try? storage.outgoing(to: contactID).first(where: { !link.offered.contains($0.messageID) }) {
            links[contactID]?.offered.insert(next.messageID)
            do {
                try await link.connection.send(next.envelope.record(wireProtocol: link.wireProtocol).encoded())
            } catch {
                await link.connection.close()
                return
            }
        }
    }

    private func handle(_ record: WireRecord, from contactID: String) throws -> WireRecord? {
        let storage = try storage()
        switch record.type {
        case .message, .binaryMessage:
            guard let envelope = MessageEnvelope(record: record) else { return nil }
            guard try receive(envelope, from: contactID, in: storage) else { return nil }
            return WireRecord(type: .acknowledgement, payload: Acknowledgement(messageID: envelope.messageID).json)
        case .acknowledgement:
            guard let messageID = Acknowledgement(json: record.payload)?.messageID else { return nil }
            try storage.records.transaction {
                guard try storage.removeOutgoing(messageID, to: contactID),
                      var message = try storage.message(messageID, with: contactID), message.isOutgoing
                else { return }
                message.state = .delivered
                try storage.save(message)
            }
            return nil
        default:
            return nil
        }
    }

    private func receive(_ envelope: MessageEnvelope, from contactID: String, in storage: SessionStorage) throws -> Bool {
        if try storage.isProcessed(envelope.messageID, from: contactID) { return true }
        guard var contact = try storage.contact(contactID), var ratchet = try storage.ratchet(for: contact) else { return false }
        let associated = try MessageEnvelope.associatedData(
            storage.owner.signing.publicKey, contact.identity.signing, messageID: envelope.messageID, timestamp: envelope.timestamp
        )
        guard let plaintext = ratchet.decrypt(envelope.ratchetFrame, associatedData: associated) else { return false }
        try storage.records.transaction {
            try storage.save(ratchet, for: contactID)
            try storage.markProcessed(envelope.messageID, from: contactID, at: now())
            guard try storage.message(envelope.messageID, with: contactID) == nil else { return }
            let message = ChatMessage(
                id: envelope.messageID, contactID: contactID, body: plaintext.lossyText, timestamp: envelope.timestamp, state: .received
            )
            try storage.save(message)
            if message.content.kind != .control {
                contact.unread += 1
                try storage.save(contact)
            }
        }
        return true
    }
}

extension StadeSession: HandshakeDirectory {
    public func storedIdentity(stadeID: String, signingKey: Data) throws -> PublicIdentity? {
        let known = try storage().contacts().filter(\.hasSession)
        return (known.first { $0.id == stadeID } ?? known.first { $0.identity.signing == signingKey })?.identity
    }

    public func admitsNewContact(stadeID: String) throws -> Bool {
        let storage = try storage()
        if let known = try storage.contact(stadeID), !known.hasSession { return true }
        return try storage.settings.invitationsOpenUntil > now()
    }
}
