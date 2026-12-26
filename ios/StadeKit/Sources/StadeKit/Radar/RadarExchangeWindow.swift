import Foundation

struct RadarExchangeWindow: Sendable {
    static let length = Duration.seconds(10 * 60)

    private var closesAt: ContinuousClock.Instant?
    private var isBroadcasting = true

    mutating func noteInviteServed(at now: ContinuousClock.Instant = .now) {
        if isBroadcasting { closesAt = now + Self.length }
    }

    func remaining(at now: ContinuousClock.Instant = .now) -> Duration {
        guard isBroadcasting, let closesAt else { return .zero }
        return max(.zero, now.duration(to: closesAt))
    }

    func isOpen(at now: ContinuousClock.Instant = .now) -> Bool { remaining(at: now) > .zero }

    mutating func broadcastingChanged(_ active: Bool) {
        isBroadcasting = active
        if !active { closesAt = nil }
    }

    mutating func close() { closesAt = nil }
}
