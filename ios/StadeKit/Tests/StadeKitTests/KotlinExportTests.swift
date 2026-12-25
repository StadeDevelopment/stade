import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Export for the Kotlin product")
struct KotlinExportTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STADE_EXPORT_DIR"] != nil))
    func writesAConversationForKotlin() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STADE_EXPORT_DIR"]))
        let vectors: GoldenHandshake = try Golden.load("handshake")
        for (name, peer) in [("low", vectors.low), ("high", vectors.high)] {
            let owner = try LocalIdentity.generate(nickname: "Ayşe \"\\\u{1}🧅", createdAt: 0)
            let ephemeral = try HandshakeEphemeral.generate()
            var hello = Hello(owner: owner, ephemeral: ephemeral, nonce: try CoreCrypto.randomBytes(32))
            hello.addresses = ["tor://swift.onion:5901"]
            hello.wireProtocol = Hello.currentWireProtocol
            hello.commitment = try hello.transcriptCommitment()
            let message = Authentication.message(
                nonce: peer.nonce.data, signer: hello.commitment, peer: peer.commitment.data,
                isStadiumJoin: false, lacksContact: true, linkBinding: nil
            )
            let authentication = Authentication(stadeID: owner.id, signature: try owner.sign(message), lacksContact: true)
            let encapsulation = try CoreCrypto.encapsulateMLKEM768(peerPublicKey: peer.ephemeralKemPublic.data)
            let root = try RootKey.derive(
                owner: owner, peer: peer.peer, ephemeral: ephemeral,
                ciphertext: encapsulation.ciphertext, sharedSecret: encapsulation.sharedSecret
            )
            let peerIdentity = try peer.identity.identity
            var ratchet = try root.withData {
                try DoubleRatchet(
                    rootKey: $0.from(0), ownAgreement: owner.handshake, ownKem: owner.kem,
                    peerAgreementKey: peerIdentity.handshake.publicKey, peerKemKey: peerIdentity.kem.publicKey,
                    isAlice: RootKey.isAlice(owner.id, peerIdentity.id)
                )
            }
            let frames = try ["bir", "iki 🧅", "üç"].enumerated().map { index, text in
                let identifier = "swift-\(index)", time = Int64(1_766_600_000_000 + index)
                let associated = try MessageEnvelope.associatedData(
                    owner.signing.publicKey, peerIdentity.signing.publicKey, messageID: identifier, timestamp: time
                )
                let sealed = try ratchet.encrypt(Data(text.utf8), associatedData: associated)
                return try MessageEnvelope(messageID: identifier, timestamp: time, ratchetFrame: sealed).record(wireProtocol: index == 1 ? 1 : 2).encoded()
            }
            let lines = [
                owner.id,
                try Invitation.create(owner: owner, addresses: hello.addresses),
                try WireRecord(type: .hello, payload: hello.json).encoded().hexadecimal,
                try WireRecord(type: .auth, payload: authentication.json).encoded().hexadecimal,
                try WireRecord(type: .kemOffer, payload: KemOffer(ciphertext: encapsulation.ciphertext).json).encoded().hexadecimal,
                ratchet.snapshot.hexadecimal
            ] + frames.map(\.hexadecimal)
            try Data(lines.joined(separator: "\n").utf8).write(to: directory.appendingPathComponent("swift-\(name).txt"))
        }
        try Data(contentsOf: Bundle.module.url(forResource: "Golden", withExtension: nil)!.appendingPathComponent("handshake.json"))
            .write(to: directory.appendingPathComponent("handshake.json"))
    }
}
