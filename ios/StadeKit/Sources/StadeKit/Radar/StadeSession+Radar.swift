import Foundation

public struct RadarCandidate: Equatable, Sendable {
    public let stadeID: String
    public let nickname: String
    public let code: String
    public let hasAddresses: Bool
    public let isLocalOnly: Bool
}

public enum RadarProblem: Error, Equatable, Sendable {
    case noAnswer
    case invalid(InvitationFailure)
    case ownInvitation
    case alreadyAdded(String)
}

struct RadarKeys: Equatable, Sendable {
    let own: Data
    let contacts: [Data]
}

protocol RadarDirectory: Sendable {
    func radarKeys() async throws -> RadarKeys
    func radarInvitation(addresses: [String]) async throws -> Data
    func examine(radarInvitation: Data) async throws -> RadarCandidate
    func noteRadarInviteServed() async
    func radarBroadcastingChanged(_ active: Bool) async
}

extension StadeSession: RadarDirectory {
    public var radarAdmissionRemaining: Duration { radarExchange.remaining() }
    public var radarAdmissionMinutes: Int { Int((radarAdmissionRemaining + .seconds(59)) / .seconds(60)) }

    func radarKeys() throws -> RadarKeys {
        let storage = try stored()
        return RadarKeys(own: storage.owner.signing.publicKey, contacts: try storage.directContacts().map(\.identity.signing))
    }

    func radarInvitation(addresses: [String]) throws -> Data {
        Base32.decodeIgnoringForeignCharacters(try invitation(addresses: addresses).utf8.dropFirst(RadarCode.prefix.utf8.count))
    }

    func examine(radarInvitation: Data) throws -> RadarCandidate {
        let code = RadarCode.prefix + Base32.encode(radarInvitation)
        let storage = try stored()
        switch Invitation.parse(code) {
        case .failure(let failure): throw RadarProblem.invalid(failure)
        case .success(let invitation):
            guard invitation.identity.signing != storage.owner.signing.publicKey else { throw RadarProblem.ownInvitation }
            guard try storage.contact(invitation.stadeID)?.kind != .direct else { throw RadarProblem.alreadyAdded(invitation.stadeID) }
            return RadarCandidate(
                stadeID: invitation.stadeID, nickname: DisplayName.sanitize(invitation.nickname), code: code,
                hasAddresses: !invitation.addresses.isEmpty,
                isLocalOnly: !invitation.addresses.isEmpty && invitation.addresses.allSatisfy(AddressSharing.isLocal)
            )
        }
    }

    func noteRadarInviteServed() { radarExchange.noteInviteServed() }
    func radarBroadcastingChanged(_ active: Bool) { radarExchange.broadcastingChanged(active) }
}

private enum RadarCode {
    static let prefix = "STADE2-"
}
