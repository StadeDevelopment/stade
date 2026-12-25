import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Link encryption against the Kotlin product")
struct LinkGoldenTests {
    struct Vectors: Decodable {
        let firstPublic: Hex, firstPrivate: Hex, secondPublic: Hex, secondPrivate: Hex
        let firstFrame: Hex, secondFrame: Hex, binding: Hex
        let texts: [String], fromFirst: [Hex], fromSecond: [Hex]
    }

    @Test func framesAndBindingAreByteIdentical() throws {
        let vectors: Vectors = try Golden.load("link")
        let first = CoreKeyPair(publicKey: vectors.firstPublic.data, privateKey: vectors.firstPrivate.secret)
        let second = CoreKeyPair(publicKey: vectors.secondPublic.data, privateKey: vectors.secondPrivate.secret)
        #expect(LinkCipher.greetingFrame(first.publicKey) == vectors.firstFrame.data)
        #expect(LinkCipher.peerKey(from: vectors.secondFrame.data) == second.publicKey)
        var one = try LinkCipher(own: first, peerKey: second.publicKey), two = try LinkCipher(own: second, peerKey: first.publicKey)
        #expect(one.binding == vectors.binding.data && two.binding == vectors.binding.data)
        for (index, text) in vectors.texts.enumerated() {
            let plain = Data(text.utf8)
            #expect(try one.seal(plain) == vectors.fromFirst[index].data)
            #expect(try two.seal(plain) == vectors.fromSecond[index].data)
            #expect(try two.open(vectors.fromFirst[index].data) == plain)
            #expect(try one.open(vectors.fromSecond[index].data) == plain)
        }
    }

    @Test func badGreetingsAndChangedFramesAreRefused() throws {
        let vectors: Vectors = try Golden.load("link")
        let own = CoreKeyPair(publicKey: vectors.firstPublic.data, privateKey: vectors.firstPrivate.secret)
        #expect(throws: (any Error).self) { try LinkCipher(own: own, peerKey: Data(count: 32)) }
        #expect(throws: (any Error).self) { try LinkCipher(own: own, peerKey: own.publicKey) }
        #expect(LinkCipher.peerKey(from: Data([0xfe, 0x02]) + own.publicKey) == nil)
        #expect(LinkCipher.peerKey(from: Data([0xfe, 0x01]) + own.publicKey + Data([0])) == nil)
        var cipher = try LinkCipher(own: own, peerKey: vectors.secondPublic.data)
        var changed = vectors.fromSecond[0].data
        changed[0] ^= 1
        #expect(try cipher.open(changed) == nil)
        #expect(try cipher.open(vectors.fromSecond[0].data) == nil)
    }
}

@Suite("Local network", .serialized)
struct LocalTransportTests {
    @Test func onlyLocalAddressesAreAccepted() {
        for (text, expected) in [
            ("192.168.1.5", "lan://192.168.1.5:5901"), (" LAN://10.0.0.1:47000 ", "lan://10.0.0.1:47000"),
            ("172.31.0.2:1", "lan://172.31.0.2:1"), ("127.0.0.1", "lan://127.0.0.1:5901"), ("169.254.1.1:80", "lan://169.254.1.1:80")
        ] {
            #expect(LocalAddress(text)?.text == expected)
        }
        for text in [
            "", "8.8.8.8", "172.32.0.1", "example.org", "tor://a.onion:5901", "192.168.1.5:0", "192.168.1.5:70000", "192.168.1.5:",
            "192.168.1", "192.168.1.5:1:2", "::1", "192.168.1.5:٣"
        ] {
            #expect(LocalAddress(text) == nil, "\(text)")
        }
    }

    @Test func theLimiterStopsAFlood() {
        var limiter = InboundLimiter()
        let start = ContinuousClock.now
        var admitted = (0..<9).map { _ in limiter.admits(at: start) }
        #expect(admitted == Array(repeating: true, count: 8) + [false])
        for _ in 0..<52 {
            limiter.release()
            admitted.append(limiter.admits(at: start))
        }
        #expect(admitted.count(where: { $0 }) == 60)
        limiter.release()
        let flooded = limiter.admits(at: start), later = limiter.admits(at: start.advanced(by: .seconds(60)))
        #expect(!flooded && later)
    }

    @Test func aSecondListenerTakesTheNextPort() async throws {
        let first = LocalTransport(port: 47_520, loopbackOnly: true), second = LocalTransport(port: 47_520, loopbackOnly: true)
        _ = try await first.start()
        _ = try await second.start()
        let ports = await [first.addresses(), second.addresses()].map { $0.compactMap(LocalAddress.init).first?.port ?? 0 }
        #expect(ports[0] != ports[1] && ports.allSatisfy { (47_520..<47_530).contains($0) })
        await first.stop()
        await second.stop()
        #expect(await first.addresses().isEmpty)
    }

    @Test func unreachableAndForeignAddressesFail() async {
        let transport = LocalTransport(loopbackOnly: true)
        await #expect(throws: TransportFailure.invalidAddress) { try await transport.connect(to: "tor://a.onion:5901") }
        await #expect(throws: TransportFailure.unreachable) { try await transport.connect(to: "127.0.0.1:47539") }
    }

    @Test func aLargeFrameSurvivesTheSocket() async throws {
        let transport = LocalTransport(port: 47_540, loopbackOnly: true)
        let incoming = try await transport.start()
        let address = try #require(await transport.addresses().first)
        let dialer = Task { try await transport.connect(to: address) }
        var iterator = incoming.makeAsyncIterator()
        let accepted = try #require(await iterator.next()), dialed = try await dialer.value
        #expect(accepted.linkBinding == dialed.linkBinding && dialed.linkBinding?.count == 32)
        let frame = try CoreCrypto.randomBytes(WireRecord.maximumFrame)
        let sending = Task {
            try await dialed.send(frame)
            try await dialed.send(Data("next".utf8))
        }
        #expect(try await accepted.receive() == frame)
        #expect(try await accepted.receive() == Data("next".utf8))
        try await sending.value
        await #expect(throws: ProtocolFailure.tooLarge) { try await dialed.send(frame + Data([0])) }
        await dialed.close()
        #expect((try? await accepted.receive()) == nil)
        await transport.stop()
    }

    @Test func twoDevicesTalkOverARealSocket() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let transport = LocalTransport(port: 47_550, loopbackOnly: true)
        let incoming = try await transport.start()
        let addresses = await transport.addresses()
        let server = Task {
            for await connection in incoming { Task { try? await bob.session.serve(connection, outbound: false, addresses: addresses) } }
        }
        let bobID = try await alice.session.accept(bob.session.invitation(addresses: addresses), alias: "").contactID
        let aliceID = try await alice.identity.stadeID
        let address = try #require(try await alice.session.contact(bobID)?.localAddress)

        let refused = try await transport.connect(to: address.text)
        await #expect(throws: (any Error).self) { try await alice.session.serve(refused, outbound: true) }
        #expect(try await bob.session.snapshot().chats.isEmpty)

        try await bob.session.openInvitationWindow()
        let wire = try await transport.connect(to: address.text)
        let expected = try await alice.session.expectedPeer(bobID)
        let link = Task { try await alice.session.serve(wire, outbound: true, expecting: expected) }
        try await alice.session.send("over the wire", to: bobID)
        let delivered = try await eventually { try await alice.session.messages(with: bobID).allSatisfy { $0.state == .delivered } }
        #expect(delivered)
        #expect(try await bob.session.messages(with: aliceID).map(\.body) == ["over the wire"])
        #expect(try await bob.session.snapshot().chats[0].isConnected)
        await bob.session.disconnect()
        _ = await link.result
        let gone = try await eventually { try await alice.session.contact(bobID)?.isConnected == false }
        #expect(gone)
        await transport.stop()
        await server.value
    }

    @Test func aHealthyConnectionIsKeptWhenBothSidesDial() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        let (low, high) = aliceID < bobID ? (alice, bob) : (bob, alice)
        let highID = max(aliceID, bobID)
        func link(_ dialer: TestDevice, _ listener: TestDevice) -> [Task<Void, any Error>] {
            let wires = LoopbackConnection.pair()
            return [
                Task { try await dialer.session.serve(wires.0, outbound: true, stepLimit: .seconds(10)) },
                Task { try await listener.session.serve(wires.1, outbound: false, stepLimit: .seconds(10)) }
            ]
        }
        let first = link(low, high)
        let connected = try await eventually { try await low.session.contact(highID)?.isConnected == true }
        #expect(connected)
        for task in link(high, low) { await #expect(throws: (any Error).self) { try await task.value } }
        #expect(try await low.session.contact(highID)?.isConnected == true)
        let third = link(low, high)
        for task in first { _ = await task.result }
        let replaced = try await eventually { try await low.session.contact(highID)?.isConnected == true }
        #expect(replaced)
        await low.session.disconnect()
        for task in third { _ = await task.result }
    }
}

@Suite("Live connection with the Kotlin product", .serialized)
struct KotlinLiveTests {
    static let directory = ProcessInfo.processInfo.environment["STADE_LIVE_DIR"].map { URL(fileURLWithPath: $0) }

    private func text(_ name: String) async throws -> String {
        let file = try #require(Self.directory).appendingPathComponent(name)
        for _ in 0..<2400 {
            if let contents = try? String(contentsOf: file, encoding: .utf8) { return contents }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ProtocolFailure.timedOut
    }

    private func publish(_ name: String, _ contents: String) throws {
        let file = try #require(Self.directory).appendingPathComponent(name)
        try Data(contents.utf8).write(to: file, options: .atomic)
    }

    private func soon(_ condition: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<600 {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test(.enabled(if: directory != nil))
    func conversationInBothDirections() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try StadeSession(directory: directory, deviceSecret: MemoryDeviceSecret(), parameters: fastParameters)
        try await session.create(pin: SyntheticPin.current, nickname: "Swift")
        let transport = LocalTransport(port: 47_611, loopbackOnly: true)
        let incoming = try await transport.start()
        let addresses = await transport.addresses()
        let server = Task {
            for await connection in incoming { Task { try? await session.serve(connection, outbound: false, addresses: addresses) } }
        }

        let kotlin = try await session.accept(text("kotlin-invite.txt"), alias: "").contactID
        let address = try #require(try await session.contact(kotlin)?.localAddress)
        let expected = try await session.expectedPeer(kotlin)
        let wire = try await transport.connect(to: address.text)
        let link = Task { try await session.serve(wire, outbound: true, expecting: expected, addresses: addresses) }
        try await session.send("swift one", to: kotlin)
        #expect(try await soon { try await session.messages(with: kotlin).contains { $0.body == "kotlin secret" } })
        var conversation = try await session.conversation(with: kotlin)
        let own = conversation.messages[0], reply = conversation.messages[1], secret = conversation.messages[2]
        #expect(own.state == .delivered && own.peerReaction == "❤️")
        #expect(reply.content.replyTo == own.id && reply.content.content == "kotlin answer 🧅")
        #expect(secret.vanishes && !reply.vanishes)
        #expect(conversation.vanishing?.duration == VanishDuration.options[0])

        try await session.react(with: "👍", to: reply.id, in: kotlin)
        try await session.send("swift secret", to: kotlin, replyingTo: reply.id)
        let large = String(repeating: "büyük ", count: 50_000)
        try await session.send(large, to: kotlin)
        #expect(try await soon { try await session.messages(with: kotlin).contains { $0.body == "kotlin saw everything" } })
        try await session.stopVanishing(in: kotlin)
        #expect(try await soon { try await session.messages(with: kotlin).contains { $0.body == "kotlin forgot" } })
        conversation = try await session.conversation(with: kotlin)
        #expect(conversation.vanishing == nil)
        #expect(conversation.messages.map(\.content.content) == ["swift one", "kotlin answer 🧅", "kotlin forgot"])

        await session.disconnect()
        _ = await link.result
        try await session.send("swift after a break", to: kotlin)
        try publish("swift-address.txt", addresses[0])
        #expect(try await soon { try await session.messages(with: kotlin).last?.body == "kotlin after a break" })
        #expect(try await soon { try await session.messages(with: kotlin).allSatisfy { $0.state == .delivered || $0.state == .received } })

        try publish("swift-refuses.txt", addresses[0])
        #expect(try await text("kotlin-refused.txt") == "true")
        #expect(try await session.snapshot().chats.count == 1)
        try await session.openInvitationWindow()
        try publish("swift-invite.txt", try await session.invitation(addresses: addresses))
        #expect(try await soon { try await session.snapshot().chats.contains { $0.nickname == "Newcomer" && $0.preview?.text == "newcomer" } })
        #expect(try await text("kotlin-done.txt") == "true")
        try publish("swift-done.txt", "true")
        await session.lock()
        await transport.stop()
        await server.value
    }
}
