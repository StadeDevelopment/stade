import Foundation
import StadeCrypto

extension DoubleRatchet {
    public var snapshot: Data {
        var output = KotlinJSON()
        output.add("rootKey", base64: rootKey)
        output.add("sendChainKey", base64: sendChainKey)
        output.add("recvChainKey", base64: receiveChainKey)
        output.add("dhSendPriv", base64: sendPrivateKey)
        output.add("dhSendPub", base64: sendPublicKey)
        output.add("dhRecvPub", base64: receivePublicKey)
        output.add("mlkemSendPriv", base64: kemPrivateKey)
        output.add("mlkemSendPub", base64: kemPublicKey)
        output.add("mlkemRecvPub", base64: peerKemPublicKey)
        output.add("pendingKemCiphertext", base64: pendingKemCiphertext)
        output.add("sendCounter", Int(sendCounter))
        output.add("recvCounter", Int(receiveCounter))
        output.add("previousSendCounter", Int(previousSendCounter))
        var keys = KotlinJSON()
        for key in skipped {
            keys.add(key.ratchetKey.hexadecimal + ":" + String(key.counter), base64: key.messageKey)
        }
        output.add("skipped", raw: String(decoding: keys.data, as: UTF8.self))
        return output.data
    }

    public init?(snapshot: Data) {
        struct Fields: Decodable {
            let rootKey: Data
            let sendChainKey: Data?
            let recvChainKey: Data?
            let dhSendPriv: Data
            let dhSendPub: Data
            let dhRecvPub: Data?
            let mlkemSendPriv: Data?
            let mlkemSendPub: Data?
            let mlkemRecvPub: Data?
            let pendingKemCiphertext: Data?
            let sendCounter: Int32
            let recvCounter: Int32
            let previousSendCounter: Int32
            let skipped: [String: Data]
        }
        guard let fields = KotlinJSON.decode(Fields.self, from: snapshot) else { return nil }
        rootKey = fields.rootKey
        sendChainKey = fields.sendChainKey
        receiveChainKey = fields.recvChainKey
        sendPrivateKey = fields.dhSendPriv
        sendPublicKey = fields.dhSendPub
        receivePublicKey = fields.dhRecvPub
        kemPrivateKey = fields.mlkemSendPriv ?? Data()
        kemPublicKey = fields.mlkemSendPub ?? Data()
        peerKemPublicKey = fields.mlkemRecvPub
        pendingKemCiphertext = fields.pendingKemCiphertext
        sendCounter = fields.sendCounter
        receiveCounter = fields.recvCounter
        previousSendCounter = fields.previousSendCounter
        for token in snapshot.split(separator: UInt8(ascii: "\"")) {
            let name = String(decoding: token, as: UTF8.self)
            guard let messageKey = fields.skipped[name] else { continue }
            let parts = name.split(separator: ":")
            guard parts.count == 2, let key = Data(hexadecimal: String(parts[0])), let counter = Int32(parts[1]) else { return nil }
            skipped.append(SkippedKey(ratchetKey: key, counter: counter, messageKey: messageKey))
        }
        guard skipped.count == fields.skipped.count else { return nil }
    }
}
