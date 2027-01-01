import Foundation

enum RadarProtocol {
    enum Characteristic: String, CaseIterable, Sendable {
        case info = "7e63a471-4e9c-4cd8-99b5-9586b85ba33e"
        case control = "7e63a472-4e9c-4cd8-99b5-9586b85ba33e"
        case data = "7e63a473-4e9c-4cd8-99b5-9586b85ba33e"
    }

    static let service = "7e63a470-4e9c-4cd8-99b5-9586b85ba33e"
    static let manufacturer = Data([0xff, 0xff])
    static let marker: UInt8 = 0x53
    static let version: UInt8 = 0x03
    static let fingerprintLength = 4
    static let maximumInvitation = 64 * 1024
    static let chunkRange = 16...480
    static let attributeOverhead = 5
    static let peerLifetime = Duration.seconds(15)
    static let fetchLimit = Duration.seconds(45)

    static func chunkSize(attributeLimit: Int) -> Int {
        min(max(attributeLimit - attributeOverhead, chunkRange.lowerBound), chunkRange.upperBound)
    }

    static func header(for invitation: Data) -> Data {
        .concatenating(Data([version]), UInt32(invitation.count).bigEndianData)
    }

    static func invitationLength(in header: Data) -> Int? {
        guard header.count >= 5, header.first == version else { return nil }
        let length = Int(header.unsignedInteger(at: 1, length: 4))
        return (1...maximumInvitation).contains(length) ? length : nil
    }

    static func control(index: Int, size: Int) -> Data {
        .concatenating(UInt16(index).bigEndianData, UInt16(size).bigEndianData)
    }

    static func chunk(in control: Data) -> (index: Int, size: Int)? {
        guard control.count >= 4 else { return nil }
        let size = Int(control.unsignedInteger(at: 2, length: 2))
        return (
            Int(control.unsignedInteger(at: 0, length: 2)), min(max(size, chunkRange.lowerBound), chunkRange.upperBound)
        )
    }
}

struct RadarAdvertisement: Equatable, Sendable {
    var nickname = ""
    var fingerprint = ""
    var paletteIndex: Int?

    init() {}

    init(manufacturerData: Data?) {
        let isStade = manufacturerData?.prefix(2) == RadarProtocol.manufacturer
        self.init(payload: isStade ? manufacturerData?.from(2) ?? Data() : Data())
    }

    init(payload: Data) {
        let nameOffset = 3 + RadarProtocol.fingerprintLength
        guard payload.count >= nameOffset else { return }
        let bytes = payload.from(0)
        guard bytes[0] == RadarProtocol.marker, bytes[1] == RadarProtocol.version else { return }
        nickname = KotlinText.trimmed(bytes.from(nameOffset).lossyText)
        let mark = bytes.slice(3, RadarProtocol.fingerprintLength)
        fingerprint = mark.allSatisfy { $0 == 0 } ? "" : mark.hexadecimal
        paletteIndex = bytes[2] == 0 ? nil : Int(bytes[2]) - 1
    }
}
