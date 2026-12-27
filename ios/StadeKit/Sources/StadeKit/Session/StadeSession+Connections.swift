import Foundation

public struct VersionMismatch: Equatable, Sendable {
    public let contactID: String
    public let peerIsNewer: Bool

    public init(contactID: String, peerIsNewer: Bool) {
        self.contactID = contactID
        self.peerIsNewer = peerIsNewer
    }
}

public enum AddressUpdate: Equatable, Sendable {
    case updated
    case invalidInvitation
    case differentPerson
    case noAddress
}

extension StadeSession {
    public func noteVersionMismatch(with stadeID: String, peerIsNewer: Bool) async {
        versionMismatch = VersionMismatch(contactID: stadeID, peerIsNewer: peerIsNewer)
        changeFeed.yield()
    }

    public func noteRejection(of stadeID: String, _ reason: TextKey) async {
        eventFeed.yield(.handshakeRejected(id: stadeID, reason: reason))
    }

    public func clearVersionMismatch() { versionMismatch = nil }

    public func addresses(of contactID: String) throws -> [String] { try stored().contact(contactID)?.addresses ?? [] }

    public func clearAddresses(of contactID: String) throws { try change(contactID) { $0.addresses = [] } }

    public func updateAddresses(of contactID: String, from code: String) throws -> AddressUpdate {
        let storage = try stored()
        guard case .success(let invitation) = Invitation.parse(code.trimmingCharacters(in: .whitespacesAndNewlines)),
              let contact = try storage.contact(contactID)
        else { return .invalidInvitation }
        guard contact.identity.isSamePerson(as: invitation.identity) else { return .differentPerson }
        guard !invitation.addresses.isEmpty else { return .noAddress }
        try storage.records.transaction {
            try change(contactID) { $0.addresses = invitation.addresses }
            try storage.setForgotten(contactID, false)
        }
        return .updated
    }
}
