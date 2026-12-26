import Foundation
import StadeCrypto
import StadeSecurity

public protocol DeviceSecretStore: Sendable {
    func read() throws -> SecretBytes?
    func write(_ secret: SecretBytes) throws
    func delete() throws
}

public struct KeychainDeviceSecretStore: DeviceSecretStore {
    private static let account = "vault"
    private let store: KeychainStore

    public init(namespace: KeychainNamespace) {
        store = KeychainStore(namespace: namespace, purpose: "device-secret")
    }

    public func read() throws -> SecretBytes? {
        guard var value = try store.read(account: Self.account) else { return nil }
        return SecretBytes(consuming: &value)
    }

    public func write(_ secret: SecretBytes) throws {
        try secret.withData { try store.write($0, account: Self.account, protection: .whileUnlocked) }
    }

    public func delete() throws { try store.delete(account: Self.account) }
}
