import Foundation
import Testing
@testable import StadeKit

private struct RadarGolden: Decodable {
    struct Key: Decodable {
        struct Slot: Decodable {
            let slot: Int64
            let rotating: String
            let recognised: [String]
        }
        let key: Hex
        let fixed: String
        let slots: [Slot]
    }
    struct Time: Decodable {
        let time: Int64
        let slot: Int64
    }
    struct Payload: Decodable {
        let payload: Hex
        let nickname: String
        let fingerprint: String
        let palette: Int?
    }
    struct Header: Decodable {
        let size: Int
        let header: Hex
    }
    struct Control: Decodable {
        let index: Int
        let size: Int
        let control: Hex
    }
    struct Chunk: Decodable {
        let mtu: Int
        let size: Int
    }
    struct Angle: Decodable {
        let id: String
        let tenths: Int
    }
    struct Distance: Decodable {
        let signal: Int
        let millis: Int
    }
    let service: String
    let info: String
    let control: String
    let data: String
    let manufacturer: Int
    let maximumInvitation: Int
    let peerLifetime: Int
    let fetchLimit: Int
    let consentLimit: Int
    let refusalPause: Int
    let exchangeWindow: Int
    let keys: [Key]
    let times: [Time]
    let payloads: [Payload]
    let headers: [Header]
    let controls: [Control]
    let chunks: [Chunk]
    let angles: [Angle]
    let distances: [Distance]
}

@MainActor
private final class SteadyClock {
    var now = ContinuousClock.now
}

@MainActor
private final class Answer {
    var count = 0
    var data: Data?
    func take(_ value: Data?) {
        count += 1
        data = value
    }
}

@MainActor
private final class ServerLink: RadarConnection {
    var attributeLimit = 185
    var isOpen = true
    var alter: (RadarProtocol.Characteristic, Data) -> Data = { $1 }
    private(set) var reads = 0
    private let server: RadarInviteServer
    private let reader = UUID()

    init(_ server: RadarInviteServer) { self.server = server }

    func read(_ characteristic: RadarProtocol.Characteristic) async throws -> Data {
        reads += 1
        let value = try await withCheckedThrowingContinuation { continuation in
            server.read(characteristic, offset: 0, from: reader) { continuation.resume(with: $0) }
        }
        return alter(characteristic, value)
    }

    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic) async throws {
        guard server.write(value, to: characteristic, from: reader) else { throw RadarReadFailure.refused }
    }

    func close() { isOpen = false }
}

@MainActor
private final class SilentLink: RadarConnection {
    var attributeLimit = 185
    private(set) var isOpen = true
    private var waiting: CheckedContinuation<Data, any Error>?

    func read(_ characteristic: RadarProtocol.Characteristic) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting = $0 }
        } onCancel: {
            Task { @MainActor in self.close() }
        }
    }

    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic) async throws {}

    func close() {
        isOpen = false
        waiting?.resume(throwing: RadarFetchFailure.unreachable)
        waiting = nil
    }
}

@MainActor
private final class FakeRadio: RadarRadio {
    weak var delegate: (any RadarRadioDelegate)?
    var status = RadarStatus.scanning
    var isScanning = false
    var isBroadcasting = false
    var asked = 0
    var link: (() throws -> any RadarConnection)?

    func turnOn(asking: Bool) { if asking { asked += 1 } }
    func startScanning() { isScanning = true }
    func stopScanning() { isScanning = false }
    func startBroadcasting() {
        guard !isBroadcasting else { return }
        isBroadcasting = true
        delegate?.radioIsBroadcasting(true)
    }
    func stopBroadcasting() {
        isBroadcasting = false
        delegate?.radioIsBroadcasting(false)
    }
    func connect(to id: UUID) async throws -> any RadarConnection {
        guard let link else { throw RadarFetchFailure.unreachable }
        return try link()
    }
}

@MainActor
private func settled(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor
private final class Steps {
    var values = [Double]()
}

private actor HeldDirectory: RadarDirectory {
    private(set) var broadcasts = [Bool]()
    private(set) var served = 0
    private(set) var isWaiting = false
    private var holdsInvitation = false
    private var holdsServed = false
    private var failsInvitation = false
    private var waiting: CheckedContinuation<Void, Never>?

    func hold(invitation: Bool = false, served: Bool = false, failing: Bool = false) {
        (holdsInvitation, holdsServed, failsInvitation) = (invitation, served, failing)
    }

    func release() {
        (holdsInvitation, holdsServed, isWaiting) = (false, false, false)
        waiting?.resume()
        waiting = nil
    }

    private func wait() async {
        await withCheckedContinuation {
            waiting = $0
            isWaiting = true
        }
    }

    func radarKeys() async throws -> RadarKeys { RadarKeys(own: Data(count: 32), contacts: []) }
    func examine(radarInvitation: Data) async throws -> RadarCandidate { throw RadarProblem.ownInvitation }
    func radarBroadcastingChanged(_ active: Bool) async { broadcasts.append(active) }

    func radarInvitation(addresses: [String]) async throws -> Data {
        if holdsInvitation { await wait() }
        if failsInvitation { throw RadarProblem.noAnswer }
        return Data(repeating: 7, count: 100)
    }

    func noteRadarInviteServed() async {
        served += 1
        if holdsServed { await wait() }
    }
}

@Suite struct RadarFormatTests {
    private let golden: RadarGolden

    init() throws { golden = try Golden.load("radar") }

    @Test func constantsMatchKotlin() {
        #expect(RadarProtocol.service == golden.service)
        #expect(RadarProtocol.Characteristic.info.rawValue == golden.info)
        #expect(RadarProtocol.Characteristic.control.rawValue == golden.control)
        #expect(RadarProtocol.Characteristic.data.rawValue == golden.data)
        #expect(RadarProtocol.manufacturer == UInt16(golden.manufacturer).bigEndianData)
        #expect(RadarProtocol.maximumInvitation == golden.maximumInvitation)
        #expect(RadarProtocol.peerLifetime == .milliseconds(golden.peerLifetime))
        #expect(RadarProtocol.fetchLimit == .milliseconds(golden.fetchLimit))
        #expect(RadarInviteGate.consentLimit == .milliseconds(golden.consentLimit))
        #expect(RadarInviteGate.refusalPause == .milliseconds(golden.refusalPause))
        #expect(RadarExchangeWindow.length == .milliseconds(golden.exchangeWindow))
    }

    @Test func fingerprintsMatchKotlin() throws {
        for key in golden.keys {
            #expect(try RadarFingerprint.fixed(key.key.data) == key.fixed)
            for slot in key.slots {
                #expect(try RadarFingerprint.rotating(key.key.data, slot: slot.slot) == slot.rotating)
                #expect(try RadarFingerprint.recognised(key.key.data, slot: slot.slot).sorted() == slot.recognised)
            }
        }
        for time in golden.times { #expect(RadarFingerprint.slot(at: time.time) == time.slot) }
    }

    @Test func advertisementsReadLikeKotlin() {
        #expect(golden.payloads.count == 30)
        for expected in golden.payloads {
            let read = RadarAdvertisement(manufacturerData: RadarProtocol.manufacturer + expected.payload.data)
            #expect(read.nickname == expected.nickname)
            #expect(read.fingerprint == expected.fingerprint)
            #expect(read.paletteIndex == expected.palette)
        }
        let foreign = RadarAdvertisement(manufacturerData: Data([0x4c, 0x00]) + golden.payloads[1].payload.data)
        #expect(foreign == RadarAdvertisement())
        #expect(RadarAdvertisement(manufacturerData: nil) == RadarAdvertisement())
        #expect(RadarAdvertisement(manufacturerData: Data([0xff])) == RadarAdvertisement())
    }

    @Test func framesMatchKotlin() throws {
        for header in golden.headers {
            #expect(RadarProtocol.header(for: Data(count: header.size)) == header.header.data)
            #expect(RadarProtocol.invitationLength(in: header.header.data) == header.size)
        }
        for control in golden.controls {
            #expect(RadarProtocol.control(index: control.index, size: control.size) == control.control.data)
            let read = try #require(RadarProtocol.chunk(in: control.control.data))
            #expect(read.index == control.index && read.size == control.size)
        }
        for chunk in golden.chunks { #expect(RadarProtocol.chunkSize(attributeLimit: chunk.mtu) == chunk.size) }
    }

    @Test func placementMatchesKotlin() {
        for angle in golden.angles { #expect(Int((RadarPeer.angle(of: angle.id) * 10).rounded()) == angle.tenths) }
        for distance in golden.distances {
            #expect(Int((RadarPeer.distance(at: distance.signal) * 1000).rounded()) == distance.millis)
        }
    }

    @Test func hostileHeadersAreRefused() {
        for header in [Data(), Data([3]), Data([3, 0, 0, 0]), Data([3, 0, 0, 0, 0]), Data([2, 0, 0, 1, 0]), Data([3, 0, 1, 0, 1]),
                       Data([3, 0xff, 0xff, 0xff, 0xff])] {
            #expect(RadarProtocol.invitationLength(in: header) == nil)
        }
        #expect(RadarProtocol.chunk(in: Data([0, 1, 0])) == nil)
        #expect(RadarProtocol.chunk(in: Data([0, 1, 0, 0]))?.size == 16)
        #expect(RadarProtocol.chunk(in: Data([0, 1, 0xff, 0xff, 9]))?.size == 480)
    }
}

@MainActor
@Suite struct RadarGateTests {
    private let clock = SteadyClock()
    private let gate: RadarInviteGate
    private let invitation = Data([1, 2, 3])

    init() {
        let clock = clock
        gate = RadarInviteGate { clock.now }
    }

    private func ask() -> Answer {
        let answer = Answer()
        gate.request(answer.take)
        return answer
    }

    @Test func nothingIsAnsweredUntilThePersonDecides() {
        let reader = ask()
        #expect(reader.count == 0)
        #expect(gate.pending != nil)
    }

    @Test func approvingHandsTheInviteToThatReaderOnce() throws {
        let reader = ask()
        let id = try #require(gate.pending)
        #expect(gate.approve(id, with: invitation))
        #expect(reader.data == invitation)
        #expect(gate.pending == nil)
        #expect(!gate.approve(id, with: invitation))
        #expect(reader.count == 1)
    }

    @Test func refusingRevealsNothingAndKeepsPromptsAwayForAWhile() throws {
        let reader = ask()
        gate.refuse(try #require(gate.pending))
        #expect(reader.count == 1 && reader.data == nil)
        let eager = ask()
        #expect(eager.count == 1 && eager.data == nil)
        #expect(gate.pending == nil)
        clock.now += RadarInviteGate.refusalPause
        #expect(ask().count == 0)
    }

    @Test func onlyOneReaderCanWaitAtATime() throws {
        let first = ask()
        let second = ask()
        #expect(second.count == 1 && second.data == nil)
        #expect(gate.approve(try #require(gate.pending), with: invitation))
        #expect(first.data == invitation && second.data == nil)
    }

    @Test func aLateApprovalSharesNothing() throws {
        let reader = ask()
        let id = try #require(gate.pending)
        clock.now += RadarInviteGate.consentLimit
        #expect(!gate.approve(id, with: invitation))
        #expect(reader.count == 1 && reader.data == nil)
    }

    @Test func closingAnswersTheWaitingReaderWithNothing() {
        let reader = ask()
        gate.close()
        #expect(reader.count == 1 && reader.data == nil)
        #expect(gate.pending == nil)
    }

    @Test func theAdmissionWindowOpensForTenMinutesOnlyWhileBroadcasting() {
        var window = RadarExchangeWindow()
        let start = ContinuousClock.now
        #expect(!window.isOpen(at: start))
        window.noteInviteServed(at: start)
        #expect(window.isOpen(at: start + .seconds(599)))
        #expect(!window.isOpen(at: start + .seconds(600)))
        window.broadcastingChanged(false)
        #expect(!window.isOpen(at: start))
        window.noteInviteServed(at: start)
        #expect(!window.isOpen(at: start))
        window.broadcastingChanged(true)
        #expect(!window.isOpen(at: start))
        window.noteInviteServed(at: start)
        window.close()
        #expect(!window.isOpen(at: start))
    }
}

@MainActor
@Suite struct RadarExchangeTests {
    private let clock = SteadyClock()
    private let gate: RadarInviteGate
    private let server: RadarInviteServer
    private let invitation = Data((0..<6583).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    init() {
        let clock = clock
        gate = RadarInviteGate { clock.now }
        server = RadarInviteServer(gate: gate) { clock.now }
    }

    private func approve() async throws {
        #expect(await settled { gate.pending != nil })
        #expect(gate.approve(try #require(gate.pending), with: invitation))
    }

    @Test(arguments: [23, 24, 185, 247, 517]) func theWholeInviteCrossesAtEveryLinkSize(limit: Int) async throws {
        let link = ServerLink(server)
        link.attributeLimit = limit
        let steps = Steps()
        async let fetched = RadarInviteFetch.run(over: link) { steps.values.append($0) }
        try await approve()
        #expect(try await fetched == invitation)
        #expect(steps.values.last == 1 && steps.values == steps.values.sorted())
    }

    @Test func aRefusedReaderGetsNothing() async throws {
        let link = ServerLink(server)
        let fetch = Task { try await RadarInviteFetch.run(over: link) { _ in } }
        #expect(await settled { gate.pending != nil })
        gate.refuse(try #require(gate.pending))
        await #expect(throws: RadarReadFailure.refused) { try await fetch.value }
    }

    @Test func dataIsRefusedWithoutConsentAndAfterItRunsOut() async throws {
        let stranger = UUID(), guest = UUID()
        var answers = [Result<Data, RadarReadFailure>]()
        #expect(server.write(RadarProtocol.control(index: 0, size: 180), to: .control, from: stranger))
        server.read(.data, offset: 0, from: stranger) { answers.append($0) }
        #expect(answers == [.failure(.refused)])
        server.read(.info, offset: 0, from: guest) { answers.append($0) }
        #expect(gate.approve(try #require(gate.pending), with: invitation))
        server.read(.data, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
        #expect(server.write(RadarProtocol.control(index: 1, size: 180), to: .control, from: guest))
        server.read(.data, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .success(invitation.slice(180, 180)))
        server.read(.data, offset: 170, from: guest) { answers.append($0) }
        #expect(answers.last == .success(invitation.slice(350, 10)))
        server.read(.data, offset: 181, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.badOffset))
        #expect(server.write(RadarProtocol.control(index: 65535, size: 480), to: .control, from: guest))
        server.read(.data, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
        server.read(.data, offset: 0, from: stranger) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
        server.read(.control, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
        #expect(!server.write(Data([0, 0, 0]), to: .control, from: guest))
        #expect(!server.write(RadarProtocol.control(index: 0, size: 180), to: .info, from: guest))
        #expect(server.write(RadarProtocol.control(index: 0, size: 180), to: .control, from: guest))
        clock.now += RadarProtocol.fetchLimit
        server.read(.data, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
        #expect(gate.pending == nil)
        server.read(.info, offset: 0, from: guest) { answers.append($0) }
        #expect(gate.pending != nil)
    }

    @Test func stoppingWithdrawsTheConsent() throws {
        let guest = UUID()
        var answers = [Result<Data, RadarReadFailure>]()
        server.read(.info, offset: 0, from: guest) { answers.append($0) }
        #expect(gate.approve(try #require(gate.pending), with: invitation))
        #expect(server.write(RadarProtocol.control(index: 0, size: 180), to: .control, from: guest))
        server.stop()
        server.read(.data, offset: 0, from: guest) { answers.append($0) }
        #expect(answers.last == .failure(.refused))
    }

    @Test func hostileServersCannotBreakTheReader() async throws {
        let attacks: [(RadarProtocol.Characteristic, Data) -> Data] = [
            { $0 == .info ? Data() : $1 },
            { $0 == .info ? Data([3, 0xff, 0xff, 0xff, 0xff]) : $1 },
            { $0 == .info ? Data([9]) + $1.from(1) : $1 },
            { $0 == .data ? Data() : $1 },
            { $0 == .data ? $1 + Data([1]) : $1 },
            { $0 == .data ? Data(count: 512) : $1 }
        ]
        for attack in attacks {
            let link = ServerLink(server)
            link.alter = attack
            let fetch = Task { try await RadarInviteFetch.run(over: link) { _ in } }
            try await approve()
            await #expect(throws: RadarFetchFailure.self) { try await fetch.value }
            #expect(link.reads <= 2)
        }
    }

    @Test func peersMergeExpireAndStayBounded() {
        var peers = RadarPeers()
        let start = ContinuousClock.now
        let first = UUID(), second = UUID()
        func seen(_ name: String, _ print: String, _ palette: Int?) -> RadarAdvertisement {
            var value = RadarAdvertisement()
            (value.nickname, value.fingerprint, value.paletteIndex) = (name, print, palette)
            return value
        }
        peers.record(first, seen("", "", nil), signal: -70, at: start)
        peers.record(first, seen("Ada", "01020304", 3), signal: -60, at: start)
        peers.record(first, seen("", "", nil), signal: 127, at: start)
        var visible = peers.visible(hiding: [])
        #expect(visible.count == 1)
        #expect(visible[0].nickname == "Ada" && visible[0].paletteIndex == 3 && visible[0].signal == -60)
        peers.record(second, seen("", "01020304", nil), signal: -50, at: start + .seconds(10))
        visible = peers.visible(hiding: [])
        #expect(visible.map(\.id) == [second] && visible[0].nickname == "Ada")
        #expect(peers.visible(hiding: ["01020304"]).isEmpty)
        peers.expire(at: start + .seconds(25))
        #expect(peers.visible(hiding: []).count == 1)
        peers.expire(at: start + .seconds(26))
        #expect(peers.visible(hiding: []).isEmpty)
        peers.record(first, seen("\u{202e}evil\u{0}" + String(repeating: "x", count: 500), "", nil), signal: -50, at: start)
        #expect(peers.visible(hiding: [])[0].nickname.utf16.count == DisplayName.maximumLength)
        for _ in 0..<1000 { peers.record(UUID(), seen("flood", "", nil), signal: -90, at: start) }
        visible = peers.visible(hiding: [])
        #expect(visible.count == RadarPeers.limit && visible[0].id == first)
    }
}

@MainActor
@Suite struct RadarControllerTests {
    private let radio = FakeRadio()

    private func manufacturerData(name: String, fingerprint: String) -> Data {
        RadarProtocol.manufacturer + Data([0x53, 3, 1]) + (Data(hexadecimal: fingerprint) ?? Data(count: 4)) + Data(name.utf8)
    }

    @Test func twoSessionsExchangeInvitesWithConsentOnBothSides() async throws {
        let ada = try await TestDevice("Ada"), bo = try await TestDevice("Bo")
        defer {
            ada.remove()
            bo.remove()
        }
        let holder = RadarController(radio: radio, directory: ada.session) { ["lan://192.168.1.5:5901"] }
        holder.attach(broadcasting: true)
        #expect(radio.isScanning && radio.isBroadcasting && holder.isDiscoverable && holder.status == .scanning)

        let readerRadio = FakeRadio()
        let reader = RadarController(radio: readerRadio, directory: bo.session)
        let bridge = DelegateLink(holder)
        readerRadio.link = { bridge }
        reader.attach(broadcasting: false)
        #expect(!readerRadio.isBroadcasting)
        reader.radioSaw(UUID(), manufacturerData: nil, signal: -55)
        let peer = try #require(reader.peers.first)
        #expect(peer.nickname.isEmpty && peer.proximity == .near)

        reader.connect(to: peer)
        #expect(reader.connecting?.peer == peer && !readerRadio.isScanning)
        #expect(await settled { holder.gate.pending != nil })
        #expect(await ada.session.radarAdmissionRemaining == .zero)
        await holder.approveRequest()
        #expect(await settled { await ada.session.radarAdmissionRemaining > .seconds(590) })
        #expect(await settled { reader.candidate != nil })
        let found = try #require(reader.candidate)
        let adaID = try await ada.identity.stadeID
        #expect(found.nickname == "Ada" && found.stadeID == adaID)
        #expect(!bridge.isOpen && readerRadio.isScanning && reader.connecting == nil)
        #expect(try await bo.session.accept(found.code, alias: "").isNew)

        reader.dismissCandidate()
        reader.connect(to: peer)
        #expect(await settled { holder.gate.pending != nil || reader.problem != nil })
        if holder.gate.pending != nil { await holder.approveRequest() }
        #expect(await settled { reader.problem == .alreadyAdded(found.stadeID) })

        let stranger = try await TestDevice("Cy")
        defer { stranger.remove() }
        let id = try await stranger.identity.stadeID
        #expect(try await ada.session.admitsNewContact(stadeID: id))
        holder.setBroadcasting(false)
        #expect(!radio.isBroadcasting && !holder.isDiscoverable)
        #expect(await settled { (try? await ada.session.admitsNewContact(stadeID: id)) == false })
        holder.detach()
        reader.detach()
        #expect(!radio.isScanning && holder.peers.isEmpty)
    }

    @Test func leavingTheScreenKeepsTheAdmissionWindowOpen() async throws {
        let ada = try await TestDevice("Ada")
        defer { ada.remove() }
        let controller = RadarController(radio: radio, directory: ada.session)
        controller.attach(broadcasting: true)
        await ada.session.noteRadarInviteServed()
        controller.detach()
        #expect(!radio.isScanning && !radio.isBroadcasting)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await ada.session.radarAdmissionRemaining > .seconds(590))
        controller.attach(broadcasting: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await ada.session.radarAdmissionRemaining > .seconds(590))
        controller.setBroadcasting(false)
        #expect(await settled { await ada.session.radarAdmissionRemaining == .zero })
        controller.detach()
    }

    @Test func leavingIsNotReportedAsHiding() async {
        let directory = HeldDirectory()
        let controller = RadarController(radio: radio, directory: directory)
        controller.attach(broadcasting: true)
        controller.detach()
        controller.attach(broadcasting: true)
        #expect(await settled { await directory.broadcasts.filter { $0 }.count == 2 })
        #expect(await directory.broadcasts == [true, true])
        controller.detach()
    }

    @Test func approvingOneReaderKeepsTheNextReadersTimeout() async {
        let directory = HeldDirectory()
        await directory.hold(served: true)
        let controller = RadarController(radio: radio, directory: directory, consentLimit: .seconds(3))
        controller.attach(broadcasting: true)
        controller.radioRead(.info, offset: 0, from: UUID()) { _ in }
        let first = controller.gate.pending
        let approval = Task { await controller.approveRequest() }
        #expect(await settled { controller.gate.pending != first })
        controller.radioRead(.info, offset: 0, from: UUID()) { _ in }
        #expect(controller.gate.pending != nil && controller.gate.pending != first)
        await directory.release()
        await approval.value
        #expect(controller.gate.pending != nil)
        #expect(await settled { controller.gate.pending == nil })
        controller.detach()
    }

    @Test(arguments: [false, true]) func anApprovalThatArrivesLateLeavesTheNextReaderAlone(failing: Bool) async {
        let directory = HeldDirectory()
        await directory.hold(invitation: true, failing: failing)
        let controller = RadarController(radio: radio, directory: directory, consentLimit: .seconds(3))
        controller.attach(broadcasting: true)
        controller.radioRead(.info, offset: 0, from: UUID()) { _ in }
        let approval = Task { await controller.approveRequest() }
        #expect(await settled { await directory.isWaiting })
        controller.setBroadcasting(false)
        controller.setBroadcasting(true)
        var answers = [Result<Data, RadarReadFailure>]()
        controller.radioRead(.info, offset: 0, from: UUID()) { answers.append($0) }
        let next = controller.gate.pending
        await directory.release()
        await approval.value
        #expect(next != nil && controller.gate.pending == next && answers.isEmpty)
        #expect(await settled { controller.gate.pending == nil })
        #expect(answers == [.failure(.refused)])
        controller.detach()
    }

    @Test func theAdmissionWindowOpensWhenTheApprovedReaderTakesTheInvite() async throws {
        let directory = HeldDirectory()
        let controller = RadarController(radio: radio, directory: directory)
        controller.attach(broadcasting: true)
        let departed = UUID(), present = UUID()
        controller.radioRead(.info, offset: 0, from: departed) { _ in }
        await controller.approveRequest()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await directory.served == 0)
        controller.radioRead(.info, offset: 0, from: present) { _ in }
        await controller.approveRequest()
        controller.radioRead(.data, offset: 0, from: present) { _ in }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await directory.served == 0)
        #expect(controller.radioWrote(RadarProtocol.control(index: 0, size: 60), to: .control, from: present))
        controller.radioRead(.data, offset: 0, from: present) { _ in }
        #expect(await settled { await directory.served == 1 })
        #expect(controller.radioWrote(RadarProtocol.control(index: 1, size: 60), to: .control, from: present))
        controller.radioRead(.data, offset: 0, from: present) { _ in }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await directory.served == 1)
        controller.detach()
    }

    @Test func lockingClosesTheAdmissionWindow() async throws {
        let ada = try await TestDevice("Ada")
        defer { ada.remove() }
        await ada.session.noteRadarInviteServed()
        #expect(await ada.session.radarAdmissionRemaining > .zero)
        await ada.session.lock()
        #expect(await ada.session.radarAdmissionRemaining == .zero)
    }

    @Test func knownPeopleAndOwnDevicesAreHidden() async throws {
        let ada = try await TestDevice("Ada")
        defer { ada.remove() }
        let time: Int64 = 1_766_600_000_000
        let key = try await ada.session.radarKeys().own
        let controller = RadarController(radio: radio, directory: ada.session, time: { time })
        controller.attach(broadcasting: false)
        let own = try RadarFingerprint.rotating(key, slot: RadarFingerprint.slot(at: time))
        controller.radioSaw(UUID(), manufacturerData: manufacturerData(name: "Me", fingerprint: own), signal: -50)
        controller.radioSaw(UUID(), manufacturerData: manufacturerData(name: "Bo", fingerprint: "01020304"), signal: -70)
        #expect(await settled { controller.peers.map { $0.nickname } == ["Bo"] })
        controller.detach()
    }

    @Test func aSilentDeviceEndsInAProblemAndCancellingWorks() async throws {
        let ada = try await TestDevice("Ada")
        defer { ada.remove() }
        let controller = RadarController(radio: radio, directory: ada.session, fetchLimit: .milliseconds(100))
        controller.attach(broadcasting: false)
        controller.radioSaw(UUID(), manufacturerData: nil, signal: -90)
        let peer = try #require(controller.peers.first)
        let silent = SilentLink()
        radio.link = { silent }
        controller.connect(to: peer)
        #expect(await settled { controller.problem == .noAnswer })
        #expect(!silent.isOpen && radio.isScanning)

        let second = SilentLink()
        radio.link = { second }
        controller.connect(to: peer)
        #expect(controller.problem == nil)
        controller.cancelConnecting()
        #expect(controller.connecting == nil && radio.isScanning)
        #expect(await settled { !second.isOpen || !radio.isScanning })
        #expect(controller.problem == nil)
        controller.detach()
    }

    @Test func rubbishInvitesAreReported() async throws {
        let ada = try await TestDevice("Ada"), bo = try await TestDevice("Bo")
        defer {
            ada.remove()
            bo.remove()
        }
        await #expect(throws: RadarProblem.invalid(.tooShort(expected: 6583, actual: 10))) {
            try await ada.session.examine(radarInvitation: Data(count: 10))
        }
        await #expect(throws: RadarProblem.ownInvitation) {
            try await ada.session.examine(radarInvitation: ada.session.radarInvitation(addresses: []))
        }
        var changed = try await bo.session.radarInvitation(addresses: [])
        changed[changed.count - 1] ^= 1
        let forged = changed
        await #expect(throws: RadarProblem.invalid(.postQuantumSignature)) { try await ada.session.examine(radarInvitation: forged) }
    }

    @Test func permissionsAndPowerStopTheRadio() async throws {
        let ada = try await TestDevice("Ada")
        defer { ada.remove() }
        radio.status = .permissionRequired(denied: false)
        let controller = RadarController(radio: radio, directory: ada.session)
        controller.attach(broadcasting: true)
        #expect(controller.status == .permissionRequired(denied: false) && !radio.isScanning && !radio.isBroadcasting)
        radio.status = .scanning
        controller.requestAccess()
        #expect(radio.asked == 1 && radio.isScanning && radio.isBroadcasting)
        radio.status = .bluetoothOff
        controller.radioStatusChanged()
        #expect(controller.status == .bluetoothOff && !radio.isScanning && !controller.isDiscoverable)
        var answers = 0
        controller.radioRead(.info, offset: 0, from: UUID()) { _ in answers += 1 }
        #expect(controller.gate.pending != nil)
        controller.detach()
        #expect(answers == 1 && controller.gate.pending == nil)
        controller.radioRead(.info, offset: 0, from: UUID()) { #expect($0 == .failure(.refused)) }
        #expect(controller.gate.pending == nil)
    }
}

@MainActor
private final class DelegateLink: RadarConnection {
    let attributeLimit = 185
    private(set) var isOpen = true
    private let target: any RadarRadioDelegate
    private let reader = UUID()

    init(_ target: any RadarRadioDelegate) { self.target = target }

    func read(_ characteristic: RadarProtocol.Characteristic) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            target.radioRead(characteristic, offset: 0, from: reader) { continuation.resume(with: $0) }
        }
    }

    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic) async throws {
        guard target.radioWrote(value, to: characteristic, from: reader) else { throw RadarReadFailure.refused }
    }

    func close() { isOpen = false }
}
