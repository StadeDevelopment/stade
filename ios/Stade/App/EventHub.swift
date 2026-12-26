import Foundation

enum AppEvent: Equatable, Sendable {
    case unlocked
    case changed
    case opened(String?)
    case locked
    case wiped
}

@MainActor
final class EventHub<Event: Sendable> {
    private var readers = [UUID: AsyncStream<Event>.Continuation]()

    func subscribe() -> AsyncStream<Event> {
        let (stream, reader) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(128))
        let id = UUID()
        readers[id] = reader
        reader.onTermination = { [weak self] _ in Task { @MainActor in self?.readers[id] = nil } }
        return stream
    }

    func send(_ event: Event) { for reader in readers.values { reader.yield(event) } }
}
