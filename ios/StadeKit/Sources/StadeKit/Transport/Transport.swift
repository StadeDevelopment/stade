import Foundation

public protocol PeerConnection: Sendable {
    var remoteAddress: String { get }
    var linkBinding: Data? { get }
    func send(_ frame: Data) async throws
    func receive() async throws -> Data?
    func close() async
}

public protocol Transport: Sendable {
    func start() async throws -> AsyncStream<any PeerConnection>
    func stop() async
    func addresses() async -> [String]
    func hosts() async -> AsyncStream<[String]>
    func connect(to address: String) async throws -> any PeerConnection
}

public extension Transport {
    func hosts() async -> AsyncStream<[String]> { AsyncStream { $0.yield(["127.0.0.1"]) } }
}

public enum TransportFailure: Error, Equatable, Sendable {
    case invalidAddress
    case unreachable
    case permissionDenied
    case noFreePort
}

func withDeadline<Value: Sendable>(
    _ limit: Duration, _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: limit)
            throw ProtocolFailure.timedOut
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw ProtocolFailure.closed }
        return value
    }
}
