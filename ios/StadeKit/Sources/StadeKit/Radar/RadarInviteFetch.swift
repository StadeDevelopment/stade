import Foundation

enum RadarFetchFailure: Error, Equatable {
    case unreachable
    case notStade
    case badHeader
    case badChunk
}

@MainActor
protocol RadarConnection: AnyObject {
    var attributeLimit: Int { get }
    func read(_ characteristic: RadarProtocol.Characteristic) async throws -> Data
    func write(_ value: Data, to characteristic: RadarProtocol.Characteristic) async throws
    func close()
}

enum RadarInviteFetch {
    @MainActor
    static func run(over connection: any RadarConnection, onProgress: @MainActor (Double) -> Void) async throws -> Data {
        guard let total = RadarProtocol.invitationLength(in: try await connection.read(.info)) else {
            throw RadarFetchFailure.badHeader
        }
        let size = RadarProtocol.chunkSize(attributeLimit: connection.attributeLimit)
        var invitation = Data(capacity: total)
        var index = 0
        while invitation.count < total {
            try Task.checkCancellation()
            try await connection.write(RadarProtocol.control(index: index, size: size), to: .control)
            let chunk = try await connection.read(.data)
            guard chunk.count == min(size, total - invitation.count) else { throw RadarFetchFailure.badChunk }
            invitation.append(chunk)
            index += 1
            onProgress(Double(invitation.count) / Double(total))
        }
        return invitation
    }
}
