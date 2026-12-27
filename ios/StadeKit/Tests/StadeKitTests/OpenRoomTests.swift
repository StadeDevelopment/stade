import Foundation
import Testing
@testable import StadeKit

@Suite("Open rooms")
struct OpenRoomTests {
    private func fill(_ session: StadeSession, _ group: String, _ stadium: String, count: Int, every: Int = 5, bytes: Int = 64) async throws {
        for index in 0..<count {
            let video = "STADE_VID_V1:" + Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            let body = index % every == 0 ? video : "Synthetic \(index)"
            try await session.edit { storage in
                try storage.save(GroupMessageRecord(
                    id: "g\(index)", groupID: group, senderID: "x", body: body, timestamp: Int64(index), isOutgoing: false
                ))
                try storage.save(StadiumMessageRecord(
                    id: "s\(index)", stadiumID: stadium, body: body, timestamp: Int64(index), isOutgoing: true
                ))
            }
        }
    }

    @Test func aRoomReadTwiceShowsEveryChange() async throws {
        let device = try await TestDevice("Alice")
        let session = device.session
        let group = try await session.createGroup(named: "Synthetic"), stadium = try await session.createStadium(named: "Synthetic")
        try await fill(session, group, stadium, count: 12)
        #expect(try await session.groupMessages(group, newest: 3).map(\.id) == ["g9", "g10", "g11"])
        let first = try await session.groupMessages(group)
        #expect(first.map(\.id) == (0..<12).map { "g\($0)" } && first[0].content.kind == .video)
        #expect(try await session.groupMessages(group) == first)
        try await session.react(with: "👍", toGroupMessage: "g4")
        #expect(try await session.groupMessages(group)[4].reactions.map(\.emoji) == ["👍"])
        try await session.deleteGroupMessages(["g0"], inGroup: group)
        #expect(try await session.groupMessages(group).first?.id == "g1")
        try await session.send("Synthetic new", toGroup: group)
        #expect(try await session.groupMessages(group).last?.content.content == "Synthetic new")
        let posts = try await session.stadiumMessages(stadium)
        #expect(posts.count == 12)
        try await session.deleteStadiumMessage("s1", inStadium: stadium)
        #expect(try await session.stadiumMessages(stadium) == posts.filter { $0.id != "s1" })
        try await session.closeRoom(group)
        #expect(try await session.groupMessages(group).count == 12)
        await session.lock()
        await #expect(throws: (any Error).self) { try await session.groupMessages(group) }
        device.remove()
    }

    @Test func aRoomFullOfVideosIsReadQuicklyAgain() async throws {
        let device = try await TestDevice("Alice")
        let session = device.session
        let group = try await session.createGroup(named: "Synthetic"), stadium = try await session.createStadium(named: "Synthetic")
        try await fill(session, group, stadium, count: 100, bytes: 600_000)
        let clock = ContinuousClock()
        for (name, read) in [
            ("group", { _ = try await session.groupMessages(group) }), ("stadium", { _ = try await session.stadiumMessages(stadium) })
        ] as [(String, () async throws -> Void)] {
            let first = try await clock.measure(read), second = try await clock.measure(read)
            print("MEASURE \(name) first \(first) again \(second)")
            #expect(second * 4 < first)
        }
        device.remove()
    }
}
