import Foundation
import Observation

@MainActor
@Observable
public final class RadarInviteGate {
    nonisolated static let consentLimit = Duration.seconds(25)
    nonisolated static let refusalPause = Duration.seconds(15)

    private struct Waiting {
        let id: Int
        let since: ContinuousClock.Instant
        let answer: @MainActor (Data?) -> Void
    }

    public private(set) var pending: Int?
    @ObservationIgnored private var waiting: Waiting?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var refusingUntil: ContinuousClock.Instant?
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant

    init(now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) { self.now = now }

    func request(_ answer: @escaping @MainActor (Data?) -> Void) {
        let time = now()
        guard waiting == nil, refusingUntil.map({ time >= $0 }) ?? true else { return answer(nil) }
        waiting = Waiting(id: nextID, since: time, answer: answer)
        pending = nextID
        nextID += 1
    }

    func approve(_ id: Int, with invitation: Data) -> Bool {
        guard let asked = take(id) else { return false }
        let inTime = asked.since.duration(to: now()) < Self.consentLimit
        asked.answer(inTime ? invitation : nil)
        return inTime
    }

    func refuse(_ id: Int) {
        guard let asked = take(id) else { return }
        refusingUntil = now() + Self.refusalPause
        asked.answer(nil)
    }

    func close() {
        guard let id = waiting?.id else { return }
        take(id)?.answer(nil)
    }

    private func take(_ id: Int) -> Waiting? {
        guard let asked = waiting, asked.id == id else { return nil }
        waiting = nil
        pending = nil
        return asked
    }
}
