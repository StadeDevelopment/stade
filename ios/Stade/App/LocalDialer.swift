import Foundation

@MainActor
final class LocalDialer {
    typealias Pause = @Sendable (Duration) async throws -> Void

    enum Outcome { case connected, failed, nothingToDial }

    static let afterFailure = Duration.seconds(30)
    static let afterConnection = Duration.seconds(5)

    private struct Dial {
        let token: UUID
        let task: Task<Void, Never>
        var isResting = false
        var startsAgain = false
    }

    private let pause: Pause
    private let attempt: (String) async -> Outcome
    private var dials = [String: Dial]()
    private var ending = [String: Task<Void, Never>]()
    private var waiting = Set<String>()
    private var settled = Set<String>()
    private var idle = Set<String>()
    private var isRunning = false

    init(pause: @escaping Pause, attempt: @escaping (String) async -> Outcome) {
        self.pause = pause
        self.attempt = attempt
    }

    func start() {
        stop()
        isRunning = true
        waiting.forEach(begin)
    }

    func stop() {
        isRunning = false
        Array(dials.keys).forEach(end)
        settled = []
        idle = []
    }

    func follow(waiting contacts: Set<String>, connected: Set<String>) {
        waiting = contacts
        settled.formUnion(connected)
        idle.subtract(connected)
        for (id, dial) in dials where !contacts.contains(id) && (dial.isResting || !connected.contains(id)) { end(id) }
        guard isRunning else { return }
        for id in contacts where dials[id] == nil { begin(id) }
    }

    func restart(_ id: String) {
        settled.remove(id)
        idle.remove(id)
        guard isRunning, waiting.contains(id) else { return }
        if dials[id]?.isResting == false {
            dials[id]?.startsAgain = true
            return
        }
        end(id)
        begin(id)
    }

    private func begin(_ id: String) {
        guard !idle.contains(id) else { return }
        let previous = ending[id], rests = settled.remove(id) != nil, token = UUID()
        let task = Task { [weak self] in
            await previous?.value
            await self?.run(id, token: token, restingFirst: rests)
        }
        dials[id] = Dial(token: token, task: task)
    }

    private func end(_ id: String) {
        guard let dial = dials.removeValue(forKey: id) else { return }
        dial.task.cancel()
        ending[id] = dial.task
        Task { [weak self] in
            await dial.task.value
            if self?.ending[id] == dial.task { self?.ending[id] = nil }
        }
    }

    private func run(_ id: String, token: UUID, restingFirst: Bool) async {
        if restingFirst { await rest(id, token: token, for: Self.afterConnection) }
        while dials[id]?.token == token {
            let outcome = await attempt(id)
            guard let dial = dials[id], dial.token == token else { return }
            if outcome == .connected || !waiting.contains(id) {
                dials[id] = nil
                settled.insert(id)
                if waiting.contains(id) { begin(id) }
                return
            }
            if dial.startsAgain {
                dials[id]?.startsAgain = false
                continue
            }
            if outcome == .nothingToDial {
                dials[id] = nil
                idle.insert(id)
                return
            }
            await rest(id, token: token, for: Self.afterFailure)
        }
    }

    private func rest(_ id: String, token: UUID, for duration: Duration) async {
        guard dials[id]?.token == token else { return }
        dials[id]?.isResting = true
        try? await pause(duration)
        if dials[id]?.token == token { dials[id]?.isResting = false }
    }
}
