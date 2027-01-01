import Foundation
import StadeCrypto
import StadeTor

extension StadeSession {
    public func onionKey() throws -> OnionServiceKey {
        let storage = try stored()
        if var known = try storage.records.get(.onion, id: SessionStorage.onionID) {
            defer { known.erase() }
            guard known.count == SessionStorage.onionSeedLength else { throw StoreFailure.damaged }
            return try OnionServiceKey(seed: SecretBytes(copying: known))
        }
        var seed = try CoreCrypto.randomBytes(SessionStorage.onionSeedLength)
        defer { seed.erase() }
        let key = try OnionServiceKey(seed: SecretBytes(copying: seed))
        try storage.records.put(.onion, id: SessionStorage.onionID, seed)
        return key
    }

    public func onionAddress() throws -> OnionPeerAddress {
        let key = try onionKey()
        defer { key.erase() }
        return OnionPeerAddress(label: key.label)
    }

    func onionPeers() throws -> [OnionPeer] {
        try stored().contacts().filter { !isConnected(to: $0.id) }.compactMap { contact in
            let addresses = contact.addresses.compactMap(OnionPeerAddress.init)
            guard !addresses.isEmpty else { return nil }
            return OnionPeer(expected: ExpectedPeer(stadeID: contact.id, identity: contact.identity), addresses: addresses)
        }
    }
}
