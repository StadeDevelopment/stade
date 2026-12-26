import CoreGraphics
import Foundation
import Testing
@testable import StadeKit

@Suite("Chat features together with rooms")
struct JoinedFeatureTests {
    private func dress(_ session: StadeSession) async throws {
        let picture = Picture.make(width: 64, height: 64, color: CGColor(srgbRed: 1, green: 0.2, blue: 0, alpha: 1))
        try await session.setAvatar(picture: Picture.encoded(picture, as: .png))
        try await session.setProfile(status: .dnd, bio: "bio")
    }

    private func waiting(_ circle: Circle, from one: Int, to two: Int) async throws -> Int {
        let target = circle.ids[two]
        return try await circle[one].look { try $0.outgoing(to: target).count }
    }

    @Test func aNewContactReceivesTheProfileOnce() async throws {
        let circle = try await Circle(["Ada", "Bo"])
        try await dress(circle[0])
        try await circle.befriend(0, 1)
        let ada = circle.ids[0]
        #expect(try await eventually { try await circle[1].chatAttributes()[ada]?.bio == "bio" })
        try await circle[0].send("last", to: circle.ids[1])
        #expect(try await eventually { try await circle[1].messages(with: ada).map(\.body) == ["last"] })
        #expect(try await circle[1].look { try $0.processed(from: ada).count } == 3)
        await circle.finish()
    }

    @Test func onlyContactsReceiveTheProfile() async throws {
        let circle = try await Circle(["Host", "Guest"])
        try await dress(circle[0])
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        try await circle.connect(1, 0)
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        #expect(try await eventually { try await waiting(circle, from: 0, to: 1) == 0 })
        await circle.disconnectAll()
        try await dress(circle[0])
        #expect(try await waiting(circle, from: 0, to: 1) == 0)
        _ = try await circle[0].accept(circle[1].invitation(), alias: "")
        #expect(try await waiting(circle, from: 0, to: 1) == 3)
        await circle.finish()
    }

    @Test func removingAContactForgetsTheMute() async throws {
        let circle = try await Circle(["Ada", "Bo"])
        let bo = try await circle[0].accept(circle[1].invitation(), alias: "").contactID
        try await circle[0].setMuted(contact: bo, true)
        #expect(try await circle[0].snapshot().chats.map(\.isMuted) == [true])
        try await circle[0].removeContact(bo)
        _ = try await circle[0].accept(circle[1].invitation(), alias: "")
        #expect(try await circle[0].snapshot().chats.map(\.isMuted) == [false])
        await circle.finish()
    }

    @Test func removingARoomClearsItsChatData() async throws {
        let circle = try await Circle(["Host"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await circle[0].edit { try $0.change(chat: stadium) { $0.archivedAt = 1 } }
        #expect(try await circle[0].look { try $0.chats().count } == 1)
        try await circle[0].deleteStadium(stadium)
        #expect(try await circle[0].look { try $0.chats().isEmpty })
        await circle.finish()
    }
}
