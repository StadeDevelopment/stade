import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Identity and invitations against the Kotlin product")
struct IdentityGoldenTests {
    struct Vectors: Decodable {
        struct Normalised: Decodable { let input: String, output: String, valid: Bool }
        struct Expansion: Decodable { let secret: Hex, salt: Hex, info: String, length: Int, output: Hex }
        struct Name: Decodable { let input: String, output: String }
        let people: [GoldenIdentity]
        let legacyId: String
        let normalised: [Normalised]
        let hkdf: [Expansion]
        let fingerprint: String
        let safetyNumber: String
        let displayNames: [Name]
    }

    struct Invitations: Decodable {
        struct Parsed: Decodable { let id: String, nickname: String, addresses: [String] }
        struct Case: Decodable { let name: String, code: String, result: String }
        struct File: Decodable { let input: String, output: String? }
        let owner: GoldenIdentity
        let addresses: [String]
        let display: String
        let plainDisplay: String
        let parsed: Parsed
        let cases: [Case]
        let files: [File]
    }

    @Test func stadeIDsMatch() throws {
        let vectors: Vectors = try Golden.load("identity")
        for person in vectors.people { #expect(try person.identity.id == person.id) }
        #expect(try StadeID.derive(signingKey: vectors.people[0].signingPublic.data, dsaKey: Data()) == vectors.legacyId)
        for value in vectors.normalised {
            #expect(StadeID.normalize(value.input) == value.output, "\(value.input)")
            #expect(StadeID.isValid(value.input) == value.valid, "\(value.input)")
        }
    }

    @Test func keyExpansionUsesBlake2b() throws {
        for value in try Golden.load("identity", as: Vectors.self).hkdf {
            #expect(try CoreCrypto.hkdfBLAKE2b256(
                secret: value.secret.data, salt: value.salt.data, info: Data(value.info.utf8), length: value.length
            ) == value.output.data)
        }
    }

    @Test func fingerprintsAndNamesMatch() throws {
        let vectors: Vectors = try Golden.load("identity")
        let first = vectors.people[0].signingPublic.data, second = vectors.people[1].signingPublic.data
        #expect(try Fingerprint.text(of: first) == vectors.fingerprint)
        #expect(try Fingerprint.safetyNumber(first, second) == vectors.safetyNumber)
        #expect(try Fingerprint.safetyNumber(second, first) == vectors.safetyNumber)
        for name in vectors.displayNames { #expect(DisplayName.sanitize(name.input) == name.output) }
    }

    @Test func kotlinInvitationsOpen() throws {
        let vectors: Invitations = try Golden.load("invitation")
        let invitation = try Invitation.parse(vectors.display).get()
        #expect(invitation.stadeID == vectors.parsed.id)
        #expect(invitation.nickname == vectors.parsed.nickname)
        #expect(invitation.addresses == vectors.parsed.addresses)
        #expect(try invitation.identity == vectors.owner.identity.publicIdentity)
    }

    @Test func createdInvitationsHaveTheSameSignedPart() throws {
        let vectors: Invitations = try Golden.load("invitation")
        for (code, addresses) in [(vectors.display, vectors.addresses), (vectors.plainDisplay, [])] {
            let created = try Invitation.create(owner: vectors.owner.identity, addresses: addresses)
            let expected = Base32.decodeIgnoringForeignCharacters(code.utf8.dropFirst(7))
            let actual = Base32.decodeIgnoringForeignCharacters(created.utf8.dropFirst(7))
            #expect(created.hasPrefix("STADE2-"))
            #expect(actual.count == expected.count)
            #expect(actual.dropLast(DualSignature.dsaLength) == expected.dropLast(DualSignature.dsaLength))
            #expect(try Invitation.parse(created).get() == Invitation.parse(code).get())
        }
    }

    @Test func damagedInvitationsFailTheSameWay() throws {
        let vectors: Invitations = try Golden.load("invitation")
        #expect(vectors.cases.count == 14)
        for value in vectors.cases {
            #expect(describe(Invitation.parseIgnoringPunctuation(value.code)) == value.result, "\(value.name)")
        }
        #expect(Invitation.parse(vectors.owner.id.lowercased()) == .failure(.stadeIDInstead))
    }

    @Test func invitationFilesFollowTheSameRules() throws {
        let vectors: Invitations = try Golden.load("invitation")
        for value in vectors.files { #expect(InvitationFile.validText(value.input) == value.output) }
        #expect(InvitationFile.text(from: Data("\u{feff}STADE2-ABCD\n".utf8)) == "STADE2-ABCD")
        #expect(InvitationFile.text(from: Data([0xff, 0xfe])) == nil)
        #expect(InvitationFile.text(from: Data(repeating: 0x41, count: InvitationFile.maximumBytes + 1)) == nil)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for name in ["stadeid", "txt"] { try? FileManager.default.removeItem(at: url.appendingPathExtension(name)) } }
        for name in ["stadeid", "txt"] { try Data(vectors.display.utf8).write(to: url.appendingPathExtension(name)) }
        #expect(InvitationFile.read(url.appendingPathExtension("stadeid")) == vectors.display)
        #expect(InvitationFile.read(url.appendingPathExtension("txt")) == nil)
    }

    private func describe(_ result: Result<Invitation, InvitationFailure>) -> String {
        switch result {
        case .success: "ok"
        case .failure(let failure):
            switch failure {
            case .missingPrefix(let first): "missingPrefix:" + first
            case .stadeIDInstead: "stadeID"
            case .tooShort(let expected, let actual): "tooShort:\(expected):\(actual)"
            case .badMagic: "badMagic"
            case .badVersion(let version): "badVersion:\(version)"
            case .badNickname(let length): "badNickname:\(length)"
            case .badAddresses(let length): "badAddressBlob:\(length)"
            case .classicalSignature: "edVerifyFail"
            case .postQuantumSignature: "mlDsaVerifyFail"
            case .trailingBytes(let extra): "trailingBytes:\(extra)"
            }
        }
    }
}

@Suite("Handshake and envelope against the Kotlin product")
struct HandshakeGoldenTests {
    let vectors: GoldenHandshake

    init() throws { vectors = try Golden.load("handshake") }

    @Test func helloIsByteIdentical() throws {
        for side in [vectors.low, vectors.high] {
            var hello = Hello(owner: try side.identity.identity, ephemeral: side.ephemeral, nonce: side.nonce.data)
            hello.addresses = side.addresses
            hello.requestsReAdd = side.reAdd
            hello.groupProtocol = side.groupProtocol
            hello.wireProtocol = side.wireProtocol
            hello.commitment = try hello.transcriptCommitment()
            #expect(hello.commitment == side.commitment.data)
            #expect(hello.json == Data(side.hello.utf8))
            #expect(Hello(json: Data(side.hello.utf8)) == hello)
        }
    }

    @Test func helloIgnoresUnknownFieldsAndRejectsBadBytes() throws {
        let text = vectors.high.hello
        #expect(Hello(json: Data(text.replacingOccurrences(of: "{\"protocolVersion\"", with: "{\"later\":[1],\"protocolVersion\"").utf8)) == Hello(json: Data(text.utf8)))
        #expect(Hello(json: Data(text.replacingOccurrences(of: "\"signingPublicKey\":[", with: "\"signingPublicKey\":[128,").utf8)) == nil)
        #expect(Hello(json: Data(text.replacingOccurrences(of: "\"nonce\"", with: "\"other\"").utf8)) == nil)
    }

    @Test func authenticationMatches() throws {
        let pairs = [(vectors.low, vectors.high, false, true, Data?.none), (vectors.high, vectors.low, true, false, Data((0..<32).map { UInt8($0) }))]
        for (own, peer, joins, lacks, binding) in pairs {
            let message = Authentication.message(
                nonce: peer.nonce.data, signer: own.commitment.data, peer: peer.commitment.data,
                isStadiumJoin: joins, lacksContact: lacks, linkBinding: binding
            )
            #expect(message == own.authMessage.data)
            let received = try #require(Authentication(json: Data(own.auth.utf8)))
            #expect(received.isStadiumJoin == joins)
            #expect(received.lacksContact == lacks)
            #expect(received.json == Data(own.auth.utf8))
            let owner = try own.identity.identity
            #expect(CoreCrypto.verifyEd25519(publicKey: owner.signing.publicKey, message: message, signature: received.signature.ed25519))
            #expect(CoreCrypto.verifyMLDSA65(publicKey: owner.dsa.publicKey, message: message, signature: received.signature.dsa))
            #expect(try owner.sign(message).ed25519 == received.signature.ed25519)
        }
    }

    @Test func bothSidesDeriveTheKotlinRootKey() throws {
        let offer = try #require(KemOffer(json: Data(vectors.kemOffer.utf8)))
        #expect(offer.ciphertext == vectors.ciphertext.data)
        #expect(offer.json == Data(vectors.kemOffer.utf8))
        let secret = try CoreCrypto.decapsulateMLKEM768(privateKey: vectors.high.ephemeral.kem.privateKey, ciphertext: offer.ciphertext)
        #expect(secret.matches(vectors.sharedSecret.secret))
        for (own, peer) in [(vectors.low, vectors.high), (vectors.high, vectors.low)] {
            let root = try RootKey.derive(
                owner: own.identity.identity, peer: peer.peer, ephemeral: own.ephemeral,
                ciphertext: offer.ciphertext, sharedSecret: secret
            )
            #expect(root.matches(vectors.rootKey.secret))
            #expect(RootKey.isAlice(own.identity.id, peer.identity.id) == own.isAlice)
        }
    }

    @Test func envelopesAndRecordsMatch() throws {
        let message = vectors.message
        let envelope = MessageEnvelope(messageID: message.id, timestamp: message.timestamp, ratchetFrame: message.frame.data)
        #expect(envelope.json == Data(message.json.utf8))
        #expect(envelope.binary == message.binary.data)
        #expect(MessageEnvelope(json: Data(message.json.utf8)) == envelope)
        #expect(MessageEnvelope(binary: message.binary.data) == envelope)
        #expect(envelope.record(wireProtocol: 1).type == .message)
        #expect(envelope.record(wireProtocol: 2).type == .binaryMessage)
        let first = vectors.low.identity.signingPublic.data, second = vectors.high.identity.signingPublic.data
        for (left, right) in [(first, second), (second, first)] {
            #expect(try MessageEnvelope.associatedData(left, right, messageID: message.id, timestamp: message.timestamp) == message.associatedData.data)
        }
        #expect(Acknowledgement(messageID: vectors.ackId).json == Data(vectors.ack.utf8))
        #expect(Acknowledgement(json: Data(vectors.ack.utf8))?.messageID == vectors.ackId)
        #expect(vectors.records.count == RecordType.allCases.count)
        for record in vectors.records {
            let expected = WireRecord(type: try #require(RecordType(rawValue: record.type)), payload: record.payload.data)
            #expect(try expected.encoded() == record.frame.data)
            #expect(WireRecord(frame: record.frame.data) == expected)
        }
    }

    @Test func malformedRecordsAreRejected() {
        #expect(WireRecord(frame: Data([1, 0, 0, 0])) == nil)
        #expect(WireRecord(frame: Data([9, 0, 0, 0, 0])) == nil)
        #expect(WireRecord(frame: Data([1, 0, 0, 0, 2, 1])) == nil)
        #expect(WireRecord(frame: Data([1, 0xff, 0xff, 0xff, 0xff])) == nil)
        #expect(throws: ProtocolFailure.tooLarge) { try WireRecord(type: .message, payload: Data(count: WireRecord.maximumPayload + 1)).encoded() }
        #expect(MessageEnvelope(binary: Data([1, 0]) + Data(count: 20)) == nil)
        #expect(MessageEnvelope(binary: Data([2, 1]) + Data(count: 20)) == nil)
        #expect(MessageEnvelope(binary: Data([1, 200]) + Data(count: 20)) == nil)
    }
}

final class ReplayedKeys: RatchetKeySource, @unchecked Sendable {
    struct Draw: Decodable { let kind: String, first: Hex, second: Hex }

    private let lock = NSLock()
    private var draws: ArraySlice<Draw>

    init(_ draws: [Draw]) { self.draws = draws[...] }

    var remaining: Int { lock.withLock { draws.count } }

    private func next(_ kind: String) throws -> Draw {
        try lock.withLock {
            guard let draw = draws.popFirst(), draw.kind == kind else { throw CryptoFailure.unexpected }
            return draw
        }
    }

    func agreementPair() throws -> CoreKeyPair {
        let draw = try next("dh")
        return CoreKeyPair(publicKey: draw.first.data, privateKey: draw.second.secret)
    }

    func kemPair() throws -> CoreKeyPair {
        let draw = try next("kem")
        return CoreKeyPair(publicKey: draw.first.data, privateKey: draw.second.secret)
    }

    func encapsulate(to peer: Data) throws -> Encapsulation {
        let draw = try next("encapsulation")
        return Encapsulation(ciphertext: draw.first.data, sharedSecret: draw.second.secret)
    }
}

@Suite("Ratchet against the Kotlin product")
struct RatchetGoldenTests {
    struct Vectors: Decodable {
        struct Party: Decodable {
            let name: String
            let dhPublic: Hex, dhPrivate: Hex, kemPublic: Hex, kemPrivate: Hex
            let draws: [ReplayedKeys.Draw]
            let initial: String
        }
        struct Step: Decodable { let action: String, by: String, text: String, frame: Hex, opened: Hex?, state: String }
        let rootKey: Hex
        let context: Hex
        let parties: [Party]
        let steps: [Step]
    }

    private func party(_ index: Int, in vectors: Vectors, keys: ReplayedKeys) throws -> DoubleRatchet {
        let own = vectors.parties[index], other = vectors.parties[1 - index]
        return try DoubleRatchet(
            rootKey: vectors.rootKey.data,
            ownAgreement: CoreKeyPair(publicKey: own.dhPublic.data, privateKey: own.dhPrivate.secret),
            ownKem: CoreKeyPair(publicKey: own.kemPublic.data, privateKey: own.kemPrivate.secret),
            peerAgreementKey: other.dhPublic.data, peerKemKey: other.kemPublic.data, isAlice: own.name == "a", keys: keys
        )
    }

    @Test func everyStepAndStateIsByteIdentical() throws {
        let vectors: Vectors = try Golden.load("ratchet")
        let keys = vectors.parties.map { ReplayedKeys($0.draws) }
        var states = try [0, 1].map { try party($0, in: vectors, keys: keys[$0]) }
        for index in 0...1 { #expect(states[index].snapshot == Data(vectors.parties[index].initial.utf8)) }
        #expect(vectors.steps.count == 23)
        for (number, step) in vectors.steps.enumerated() {
            let index = step.by == "a" ? 0 : 1
            switch step.action {
            case "seal":
                #expect(try states[index].encrypt(Data(step.text.utf8), associatedData: vectors.context.data) == step.frame.data, "\(number)")
            case "open":
                #expect(states[index].decrypt(step.frame.data, associatedData: vectors.context.data, keys: keys[index]) == step.opened?.data, "\(number)")
            default:
                #expect(states[index].decrypt(step.frame.data, associatedData: Data("other context".utf8), keys: keys[index]) == nil)
            }
            #expect(states[index].snapshot == Data(step.state.utf8), "\(number)")
            #expect(DoubleRatchet(snapshot: Data(step.state.utf8)) == states[index])
        }
        #expect(keys.allSatisfy { $0.remaining == 0 })
    }

    @Test func aRecordedKotlinConversationOpens() throws {
        struct Conversation: Decodable {
            let dialer: GoldenIdentity, listener: GoldenIdentity
            let fromDialer: [Hex], fromListener: [Hex]
            let messageId: String, timestamp: Int64, text: String
            let listenerRootKey: Hex, listenerIsAlice: Bool
        }
        let vectors: Conversation = try Golden.load("conversation")
        func records(_ frames: [Hex]) -> [WireRecord] { frames.compactMap { WireRecord(frame: $0.data) } }
        let dialer = records(vectors.fromDialer), listener = records(vectors.fromListener)
        #expect(dialer.count == vectors.fromDialer.count && listener.count == vectors.fromListener.count)
        let hellos = try [dialer, listener].map { try #require(Hello(json: $0[0].payload)) }
        for (own, peer, record) in [(hellos[0], hellos[1], dialer[1]), (hellos[1], hellos[0], listener[1])] {
            #expect(own.json == (own == hellos[0] ? dialer : listener)[0].payload)
            #expect(try own.transcriptCommitment() == own.commitment)
            #expect(own.wireProtocol == Hello.currentWireProtocol)
            let answer = try #require(Authentication(json: record.payload))
            let message = Authentication.message(
                nonce: peer.nonce, signer: own.commitment, peer: peer.commitment,
                isStadiumJoin: answer.isStadiumJoin, lacksContact: answer.lacksContact, linkBinding: nil
            )
            #expect(CoreCrypto.verifyEd25519(publicKey: own.identity.signing, message: message, signature: answer.signature.ed25519))
            #expect(CoreCrypto.verifyMLDSA65(publicKey: own.identity.dsa, message: message, signature: answer.signature.dsa))
        }
        let listenerIdentity = try vectors.listener.identity, dialerIdentity = try vectors.dialer.identity
        var ratchet = try DoubleRatchet(
            rootKey: vectors.listenerRootKey.data, ownAgreement: listenerIdentity.handshake, ownKem: listenerIdentity.kem,
            peerAgreementKey: dialerIdentity.handshake.publicKey, peerKemKey: dialerIdentity.kem.publicKey, isAlice: vectors.listenerIsAlice
        )
        let envelope = try #require(dialer.compactMap(MessageEnvelope.init(record:)).first)
        #expect(envelope.messageID == vectors.messageId && envelope.timestamp == vectors.timestamp)
        let associated = try MessageEnvelope.associatedData(
            listenerIdentity.signing.publicKey, dialerIdentity.signing.publicKey, messageID: envelope.messageID, timestamp: envelope.timestamp
        )
        #expect(ratchet.decrypt(envelope.ratchetFrame, associatedData: associated) == Data(vectors.text.utf8))
        #expect(listener.last?.type == .acknowledgement)
        #expect(Acknowledgement(json: try #require(listener.last).payload)?.messageID == vectors.messageId)
    }

    @Test func skippedKeysAreBounded() throws {
        let vectors: Vectors = try Golden.load("ratchet")
        let own = vectors.parties[0], other = vectors.parties[1]
        func make(_ me: Vectors.Party, _ peer: Vectors.Party) throws -> DoubleRatchet {
            try DoubleRatchet(
                rootKey: vectors.rootKey.data,
                ownAgreement: CoreKeyPair(publicKey: me.dhPublic.data, privateKey: me.dhPrivate.secret),
                ownKem: CoreKeyPair(publicKey: me.kemPublic.data, privateKey: me.kemPrivate.secret),
                peerAgreementKey: peer.dhPublic.data, peerKemKey: peer.kemPublic.data, isAlice: me.name == "a"
            )
        }
        var sender = try make(own, other), receiver = try make(other, own)
        var frames = [Data]()
        for index in 0...1001 { frames.append(try sender.encrypt(Data(String(index).utf8), associatedData: Data())) }
        let before = receiver
        #expect(receiver.decrypt(frames[1001], associatedData: Data()) == nil)
        #expect(receiver == before)
        #expect(receiver.decrypt(frames[1000], associatedData: Data()) == Data("1000".utf8))
        #expect(receiver.skipped.count == 1000)
        #expect(receiver.decrypt(frames[1001], associatedData: Data()) == Data("1001".utf8))
        #expect(DoubleRatchet(snapshot: receiver.snapshot) == receiver)
    }
}

@Suite("Message bodies against the Kotlin product")
struct BodyGoldenTests {
    struct Vectors: Decodable {
        struct Message: Decodable { let body: String, type: String, replyTo: String?, display: String, caption: String }
        let messages: [Message]
        let control: [String]
    }

    @Test func bodiesAreClassifiedLikeKotlin() throws {
        let vectors: Vectors = try Golden.load("bodies")
        for message in vectors.messages {
            let body = MessageBody(message.body)
            #expect(body.kind.rawValue.uppercased() == message.type, "\(message.body)")
            #expect(body.replyTo == message.replyTo)
            #expect(body.content == message.display)
            #expect(body.caption == message.caption)
        }
        for control in vectors.control {
            let kind = MessageBody(control).kind
            #expect(kind == (control.hasPrefix("STADE_VTG_V1:") ? .unsupported : .control), "\(control)")
            #expect(!MessageBody.isPlainText(control))
        }
        #expect(MessageBody.isPlainText("merhaba"))
        #expect(!MessageBody.isPlainText("STADE_RPL_V1:9:abc"))
    }
}
