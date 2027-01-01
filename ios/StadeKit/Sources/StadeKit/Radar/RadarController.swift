import Foundation
import Observation

@MainActor
@Observable
public final class RadarController {
    public struct Connecting: Equatable {
        public let peer: RadarPeer
        public var progress = 0.0
    }

    static let tick = Duration.seconds(2)
    private static let ticksPerRefresh = 5

    public let gate: RadarInviteGate
    public private(set) var status = RadarStatus.starting
    public private(set) var peers = [RadarPeer]()
    public private(set) var isDiscoverable = false
    public private(set) var connecting: Connecting?
    public private(set) var candidate: RadarCandidate?
    public private(set) var problem: RadarProblem?

    @ObservationIgnored private let radio: any RadarRadio
    @ObservationIgnored private let directory: any RadarDirectory
    @ObservationIgnored private let server: RadarInviteServer
    @ObservationIgnored private let fetchLimit: Duration
    @ObservationIgnored private let consentLimit: Duration
    @ObservationIgnored private let addresses: @MainActor () -> [String]
    @ObservationIgnored private let time: @MainActor () -> Int64
    @ObservationIgnored private var sightings = RadarPeers()
    @ObservationIgnored private var recognised = Set<String>()
    @ObservationIgnored private var isAttached = false
    @ObservationIgnored private var broadcasts = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var consent: (id: Int, timer: Task<Void, Never>)?
    @ObservationIgnored private var fetch: Task<Void, Never>?
    @ObservationIgnored private var announcement: Task<Void, Never>?

    public convenience init(session: StadeSession, addresses: @escaping @MainActor () -> [String]) {
        self.init(radio: BluetoothRadio(), directory: session, addresses: addresses)
    }

    init(
        radio: any RadarRadio, directory: any RadarDirectory, gate: RadarInviteGate = RadarInviteGate(),
        fetchLimit: Duration = RadarProtocol.fetchLimit, consentLimit: Duration = RadarInviteGate.consentLimit,
        addresses: @escaping @MainActor () -> [String] = { [] },
        time: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.radio = radio
        self.directory = directory
        self.gate = gate
        self.fetchLimit = fetchLimit
        self.consentLimit = consentLimit
        self.addresses = addresses
        self.time = time
        server = RadarInviteServer(gate: gate)
        radio.delegate = self
        server.onTaken = { [weak self] in self?.report { await $0.noteRadarInviteServed() } }
    }

    public func attach(broadcasting: Bool) {
        isAttached = true
        broadcasts = broadcasting
        announce(broadcasting)
        radio.turnOn(asking: false)
        refresh()
        ticker?.cancel()
        ticker = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                if count.isMultiple(of: Self.ticksPerRefresh) { await self?.recognise() }
                try? await Task.sleep(for: Self.tick)
                guard !Task.isCancelled, let self else { return }
                count += 1
                if count.isMultiple(of: Self.ticksPerRefresh) { self.refresh() }
                self.sightings.expire(at: .now)
                self.publish()
            }
        }
    }

    public func setBroadcasting(_ broadcasting: Bool) {
        guard isAttached, broadcasts != broadcasting else { return }
        broadcasts = broadcasting
        announce(broadcasting)
        refresh()
    }

    public func detach() {
        guard isAttached else { return }
        isAttached = false
        broadcasts = false
        ticker?.cancel()
        ticker = nil
        cancelConnecting()
        candidate = nil
        problem = nil
        stopRadio()
        sightings.clear()
        peers = []
    }

    public func requestAccess() {
        radio.turnOn(asking: true)
        refresh()
    }

    public func connect(to peer: RadarPeer) {
        guard isAttached, connecting == nil, candidate == nil else { return }
        connecting = Connecting(peer: peer)
        problem = nil
        radio.stopScanning()
        fetch = Task { [weak self] in await self?.run(peer) }
    }

    public func cancelConnecting() {
        fetch?.cancel()
        fetch = nil
        connecting = nil
        if isAttached { refresh() }
    }

    public func approveRequest() async {
        guard let id = gate.pending else { return }
        guard let invitation = try? await directory.radarInvitation(addresses: addresses()) else { return refuse(id) }
        _ = gate.approve(id, with: invitation)
        endConsent(id)
    }

    public func refuseRequest() { if let id = gate.pending { refuse(id) } }

    public func dismissCandidate() { candidate = nil }
    public func dismissProblem() { problem = nil }

    private func refuse(_ id: Int) {
        gate.refuse(id)
        endConsent(id)
    }

    private func endConsent(_ id: Int) {
        guard consent?.id == id else { return }
        consent?.timer.cancel()
        consent = nil
    }

    private func run(_ peer: RadarPeer) async {
        let result: Result<RadarCandidate, RadarProblem>
        do {
            let invitation = try await withDeadline(fetchLimit) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.invitation(of: peer)
            }
            result = .success(try await directory.examine(radarInvitation: invitation))
        } catch {
            result = .failure(error as? RadarProblem ?? .noAnswer)
        }
        guard !Task.isCancelled else { return }
        fetch = nil
        connecting = nil
        switch result {
        case .success(let found): candidate = found
        case .failure(let failure): problem = failure
        }
        refresh()
    }

    private func invitation(of peer: RadarPeer) async throws -> Data {
        let connection = try await radio.connect(to: peer.id)
        defer { connection.close() }
        return try await RadarInviteFetch.run(over: connection) { [weak self] progress in
            guard self?.connecting?.peer.id == peer.id, !Task.isCancelled else { return }
            self?.connecting?.progress = progress
        }
    }

    private func recognise() async {
        guard let keys = try? await directory.radarKeys() else { return }
        let slot = RadarFingerprint.slot(at: time())
        let known = ([keys.own] + keys.contacts).compactMap { try? RadarFingerprint.recognised($0, slot: slot) }
        recognised = known.reduce(into: Set()) { $0.formUnion($1) }
        publish()
    }

    private func refresh() {
        status = radio.status
        guard isAttached, status == .scanning else { return stopRadio() }
        if connecting == nil { radio.startScanning() }
        if broadcasts { radio.startBroadcasting() } else { stopBroadcasting() }
    }

    private func stopRadio() {
        radio.stopScanning()
        stopBroadcasting()
    }

    private func stopBroadcasting() {
        server.stop()
        consent?.timer.cancel()
        consent = nil
        radio.stopBroadcasting()
    }

    private func announce(_ broadcasting: Bool) { report { await $0.radarBroadcastingChanged(broadcasting) } }

    private func report(_ news: @escaping @Sendable (any RadarDirectory) async -> Void) {
        let previous = announcement
        announcement = Task { [directory] in
            await previous?.value
            await news(directory)
        }
    }

    private func publish() {
        let visible = isAttached ? sightings.visible(hiding: recognised) : []
        if visible != peers { peers = visible }
    }
}

extension RadarController: RadarRadioDelegate {
    func radioStatusChanged() { refresh() }

    func radioSaw(_ id: UUID, manufacturerData: Data?, signal: Int) {
        guard isAttached else { return }
        sightings.record(id, RadarAdvertisement(manufacturerData: manufacturerData), signal: signal, at: .now)
        publish()
    }

    func radioIsBroadcasting(_ active: Bool) { if isDiscoverable != active { isDiscoverable = active } }

    func radioRead(
        _ characteristic: RadarProtocol.Characteristic, offset: Int, from reader: UUID, reply: @escaping RadarInviteServer.Reply
    ) {
        guard isAttached, broadcasts else { return reply(.failure(.refused)) }
        let before = gate.pending
        server.read(characteristic, offset: offset, from: reader, reply: reply)
        guard let id = gate.pending, id != before else { return }
        consent = (id, Task { [gate, consentLimit] in
            try? await Task.sleep(for: consentLimit)
            if !Task.isCancelled { gate.refuse(id) }
        })
    }

    func radioWrote(_ value: Data, to characteristic: RadarProtocol.Characteristic, from reader: UUID) -> Bool {
        isAttached && broadcasts && server.write(value, to: characteristic, from: reader)
    }
}
