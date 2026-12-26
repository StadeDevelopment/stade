import Foundation

public struct RadarPeer: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let nickname: String
    public let fingerprint: String
    public let paletteIndex: Int?
    public let signal: Int
    let lastSeen: ContinuousClock.Instant

    public var angle: Double { Self.angle(of: id.uuidString) }
    public var distance: Double { Self.distance(at: signal) }

    static func angle(of text: String) -> Double {
        var hash: UInt32 = 2_166_136_261
        for unit in text.utf16 { hash = (hash ^ UInt32(unit)) &* 16_777_619 }
        return Double((hash & 0x7fff_ffff) % 3600) / 10
    }

    static func distance(at signal: Int) -> Double {
        let clamped = min(max(signal, -100), -40)
        return 0.30 + Double(-40 - clamped) / 60 * 0.50
    }

    public var proximity: RadarProximity {
        switch signal {
        case (-60)...: .near
        case (-80)...: .medium
        default: .far
        }
    }
}

public enum RadarProximity: Equatable, Sendable {
    case near
    case medium
    case far
}

struct RadarPeers {
    static let limit = 64

    private var seen = [UUID: RadarPeer]()

    mutating func record(_ id: UUID, _ advertisement: RadarAdvertisement, signal: Int, at now: ContinuousClock.Instant) {
        var previous = seen[id]
        if !advertisement.fingerprint.isEmpty,
           let earlier = seen.values.first(where: { $0.id != id && $0.fingerprint == advertisement.fingerprint }) {
            seen[earlier.id] = nil
            previous = previous ?? earlier
        }
        let name = DisplayName.sanitize(advertisement.nickname)
        let measured = signal < 0 ? signal : nil
        seen[id] = RadarPeer(
            id: id,
            nickname: name.isEmpty ? previous?.nickname ?? "" : name,
            fingerprint: advertisement.fingerprint.isEmpty ? previous?.fingerprint ?? "" : advertisement.fingerprint,
            paletteIndex: advertisement.paletteIndex ?? previous?.paletteIndex,
            signal: measured ?? previous?.signal ?? -100,
            lastSeen: now
        )
        if seen.count > Self.limit, let weakest = seen.values.min(by: { $0.signal < $1.signal }) { seen[weakest.id] = nil }
    }

    mutating func expire(at now: ContinuousClock.Instant) {
        seen = seen.filter { $0.value.lastSeen.duration(to: now) <= RadarProtocol.peerLifetime }
    }

    mutating func clear() { seen = [:] }

    func visible(hiding known: Set<String>) -> [RadarPeer] {
        seen.values.filter { $0.fingerprint.isEmpty || !known.contains($0.fingerprint) }
            .sorted { ($0.signal, $0.id.uuidString) > ($1.signal, $1.id.uuidString) }
    }
}
