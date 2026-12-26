import Foundation
import StadeCrypto
import StadeTor
import Testing
@testable import StadeKit

final class Circle: @unchecked Sendable {
    let devices: [TestDevice]
    let ids: [String]
    private let lock = NSLock()
    private var links = [Task<Void, Never>]()

    init(_ names: [String]) async throws {
        var devices = [TestDevice](), ids = [String]()
        for name in names {
            let device = try await TestDevice(name)
            devices.append(device)
            ids.append(try await device.identity.stadeID)
        }
        self.devices = devices
        self.ids = ids
    }

    subscript(_ index: Int) -> StadeSession { devices[index].session }

    func remove() { for device in devices { device.remove() } }

    func befriend(_ one: Int, _ two: Int) async throws {
        _ = try await self[one].accept(self[two].invitation(), alias: "")
        _ = try await self[two].accept(self[one].invitation(), alias: "")
        try await connect(one, two)
    }

    func dial(_ one: Int, _ two: Int) async throws -> (Task<Void, any Error>, Task<Void, any Error>) {
        let (near, far) = LoopbackConnection.pair(addresses: ("tor://\(one).onion:5901", "tor://\(two).onion:5901"))
        let dialer = self[one], listener = self[two]
        let expected = try await dialer.expectedPeer(ids[two])
        return (
            Task { try await dialer.serve(near, outbound: true, expecting: expected) },
            Task { try await listener.serve(far, outbound: false) }
        )
    }

    func connect(_ one: Int, _ two: Int) async throws {
        let (dialer, listener) = try await dial(one, two)
        let link = Task { _ = await (dialer.result, listener.result) }
        lock.withLock { links.append(link) }
        #expect(await eventually { await isLinked(one, two) })
    }

    private func isLinked(_ one: Int, _ two: Int) async -> Bool {
        let outward = await self[one].isConnected(to: ids[two]), inward = await self[two].isConnected(to: ids[one])
        return outward && inward
    }

    func disconnectAll() async {
        for device in devices { await device.session.disconnect() }
        for link in lock.withLock({ defer { links = [] }; return links }) { await link.value }
    }

    func finish() async {
        await disconnectAll()
        for device in devices { await device.session.lock() }
        remove()
    }

    func texts(_ index: Int, _ group: String) async throws -> [String] {
        try await self[index].groupMessages(group).map(\.content.content)
    }

    func posts(_ index: Int, _ stadium: String) async throws -> [String] {
        try await self[index].stadiumMessages(stadium).map(\.content.content)
    }

    func members(_ index: Int, _ group: String) async throws -> Set<String> {
        Set(try await self[index].group(group)?.members.map(\.id) ?? [])
    }

    func group(_ creator: Int, _ others: [Int], named name: String = "Synthetic") async throws -> String {
        let id = try await self[creator].createGroup(named: name, inviting: others.map { ids[$0] })
        let everyone = Set(([creator] + others).map { ids[$0] })
        for index in [creator] + others { #expect(try await eventually { try await members(index, id) == everyone }) }
        return id
    }
}

extension StadeSession {
    func inject(_ body: String, id: String = UUID().uuidString, at time: Int64 = 1, from contactID: String) throws {
        let storage = try stored()
        var contact = try #require(try storage.contact(contactID))
        let envelope = MessageEnvelope(messageID: id, timestamp: time, ratchetFrame: Data())
        try storage.records.transaction { try apply(body, envelope, from: &contact, in: storage) }
        flushRecipients()
    }

    func edit(_ body: @Sendable (SessionStorage) throws -> Void) throws { try body(stored()) }
    func look<Value: Sendable>(_ body: @Sendable (SessionStorage) throws -> Value) throws -> Value { try body(stored()) }
}

let syntheticOnion = OnionPeerAddress(label: try! OnionServiceKey(seed: SecretBytes(copying: Data(repeating: 7, count: 32))).label).text

extension StadeSession {
    func queueRaw(_ body: String, to contactID: String, id: String?, at time: Int64?) throws {
        let storage = try stored()
        let contact = try #require(try storage.contact(contactID))
        try storage.records.transaction { try queue(body, id: id, at: time, for: contact, in: storage) }
        flushRecipients()
    }
}
