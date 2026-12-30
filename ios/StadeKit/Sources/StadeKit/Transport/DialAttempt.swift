import Foundation

public struct DialAttempt: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case trying
        case verifying
        case connected
        case unreachable
        case refused
    }

    public let address: String
    public let status: Status
    public let number: Int
    public let time: Date

    public init(address: String, status: Status, number: Int = 1, time: Date = .now) {
        self.address = address
        self.status = status
        self.number = number
        self.time = time
    }
}
