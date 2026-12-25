import Foundation

public protocol PeerConnection: Sendable {
    var remoteAddress: String { get }
    var linkBinding: Data? { get }
    func send(_ frame: Data) async throws
    func receive() async throws -> Data?
    func close() async
}

public enum TransportStatus: Equatable, Sendable {
    case unavailable
    case connecting
    case ready
}

public protocol Transport: Sendable {
    var status: TransportStatus { get async }
    func addresses() async -> [String]
    func connect(to address: String) async throws -> any PeerConnection
}

public struct UnavailableTransport: Transport {
    public init() {}
    public var status: TransportStatus { .unavailable }
    public func addresses() async -> [String] { [] }
    public func connect(to address: String) async throws -> any PeerConnection { throw ProtocolFailure.sessionUnavailable }
}
