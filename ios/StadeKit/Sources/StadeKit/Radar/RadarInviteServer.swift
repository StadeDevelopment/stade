import Foundation

enum RadarReadFailure: Error, Equatable {
    case refused
    case badOffset
}

@MainActor
final class RadarInviteServer {
    typealias Reply = @MainActor (Result<Data, RadarReadFailure>) -> Void

    private struct Grant {
        let invitation: Data
        let until: ContinuousClock.Instant
        var chunk: (index: Int, size: Int)?
        var isTaken = false
    }

    var onTaken: (@MainActor () -> Void)?
    private let gate: RadarInviteGate
    private let now: @MainActor () -> ContinuousClock.Instant
    private var grants = [UUID: Grant]()
    private var generation = 0

    init(gate: RadarInviteGate, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.gate = gate
        self.now = now
    }

    func read(_ characteristic: RadarProtocol.Characteristic, offset: Int, from reader: UUID, reply: @escaping Reply) {
        let grant = currentGrant(of: reader)
        switch characteristic {
        case .info:
            if let grant { return reply(Self.slice(RadarProtocol.header(for: grant.invitation), from: offset)) }
            let asked = generation
            gate.request { [weak self] invitation in
                guard let self, let invitation, self.generation == asked else { return reply(.failure(.refused)) }
                self.grants[reader] = Grant(invitation: invitation, until: self.now() + RadarProtocol.fetchLimit)
                reply(Self.slice(RadarProtocol.header(for: invitation), from: offset))
            }
        case .data:
            guard let grant, let chunk = grant.chunk, chunk.index * chunk.size < grant.invitation.count else {
                return reply(.failure(.refused))
            }
            let start = chunk.index * chunk.size
            let value = Self.slice(grant.invitation.slice(start, min(chunk.size, grant.invitation.count - start)), from: offset)
            if case .success = value, !grant.isTaken {
                grants[reader]?.isTaken = true
                onTaken?()
            }
            reply(value)
        case .control:
            reply(.failure(.refused))
        }
    }

    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic, from reader: UUID) -> Bool {
        guard characteristic == .control, let chunk = RadarProtocol.chunk(in: value) else { return false }
        if currentGrant(of: reader) != nil { grants[reader]?.chunk = chunk }
        return true
    }

    func stop() {
        generation += 1
        gate.close()
        grants = [:]
    }

    private func currentGrant(of reader: UUID) -> Grant? {
        let time = now()
        grants = grants.filter { $0.value.until > time }
        return grants[reader]
    }

    private static func slice(_ value: Data, from offset: Int) -> Result<Data, RadarReadFailure> {
        guard (0...value.count).contains(offset) else { return .failure(.badOffset) }
        return .success(value.from(offset))
    }
}
