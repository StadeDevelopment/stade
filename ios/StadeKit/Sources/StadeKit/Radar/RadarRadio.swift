import Foundation

public enum RadarStatus: Equatable, Sendable {
    case unsupported
    case permissionRequired(denied: Bool)
    case bluetoothOff
    case starting
    case scanning
}

@MainActor
protocol RadarRadioDelegate: AnyObject {
    func radioStatusChanged()
    func radioSaw(_ id: UUID, manufacturerData: Data?, signal: Int)
    func radioIsBroadcasting(_ active: Bool)
    func radioRead(
        _ characteristic: RadarProtocol.Characteristic, offset: Int, from reader: UUID, reply: @escaping RadarInviteServer.Reply
    )
    func radioWrote(_ value: Data, to characteristic: RadarProtocol.Characteristic, from reader: UUID) -> Bool
}

@MainActor
protocol RadarRadio: AnyObject {
    var delegate: (any RadarRadioDelegate)? { get set }
    var status: RadarStatus { get }
    func turnOn(asking: Bool)
    func startScanning()
    func stopScanning()
    func startBroadcasting()
    func stopBroadcasting()
    func connect(to id: UUID) async throws -> any RadarConnection
}
