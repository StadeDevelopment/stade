import AVFoundation
import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
import zlib
@testable import StadeKit

@Suite("Hostile and oversized chat content", .serialized)
struct ChatHardeningTests {
    private static let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private func device() async throws -> (device: TestDevice, contacts: [String]) {
        let alice = try await TestDevice("Alice")
        var contacts = [String]()
        for name in ["Bob", "Carol"] {
            let other = try await TestDevice(name)
            defer { other.remove() }
            contacts.append(try await alice.session.accept(other.session.invitation(), alias: "").contactID)
        }
        return (alice, contacts)
    }

    private static func noise(width: Int, height: Int, as type: UTType) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            for word in bytes.bindMemory(to: UInt64.self).indices { bytes.bindMemory(to: UInt64.self)[word] = generator.next() }
        }
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        return Picture.encoded(image, as: type)
    }

    private static func archive(_ entries: [(name: String, contents: Data)]) -> Data {
        func little(_ value: Int, _ length: Int) -> Data { Data((0..<length).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var archive = Data()
        for entry in entries {
            let checksum = entry.contents.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            archive += Data([0x50, 0x4b, 3, 4]) + little(20, 2) + little(0, 8) + little(Int(checksum), 4)
            archive += little(entry.contents.count, 4) + little(entry.contents.count, 4) + little(entry.name.utf8.count, 2) + little(0, 2)
            archive += Data(entry.name.utf8) + entry.contents
        }
        return archive
    }

    private static func footprint() -> Int {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &information) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Int(information.phys_footprint)
    }

    @Test func anyOwnPhotoBecomesASticker() async throws {
        let (device, _) = try await device()
        defer { device.remove() }
        let heic = Picture.encoded(Picture.make(width: 800, height: 600, color: Self.red), as: .heic)
        let heavy = try Self.noise(width: 2000, height: 1500, as: .jpeg)
        #expect(heavy.count > Attachment.maximumBytes)
        let large = Picture.encoded(Picture.make(width: 6000, height: 4000, color: Self.red), as: .jpeg)
        for photo in [heic, heavy, large, try PictureEditing.rotated(heavy)] {
            await #expect(throws: Never.self) { try await device.session.addSticker(photo) }
        }
        let made = try await device.session.stickers()
        #expect(made.count == 4)
        #expect(made.allSatisfy { StickerFormat.isPNG($0.contents) && $0.contents.count <= Attachment.maximumBytes })
        await #expect(throws: (any Error).self) { try await device.session.addSticker(Data("text".utf8)) }
    }

    @Test func aLongAnimationStaysSmallInMemory() throws {
        let contents = Picture.animation(frames: 91, width: 512, height: 512)
        let before = Self.footprint()
        let animations = (0..<4).compactMap { _ in AnimatedPicture(contents) }
        for animation in animations { for index in animation.delays.indices { #expect(animation.frame(index) != nil) } }
        #expect(animations.count == 4)
        #expect(Self.footprint() - before < 60 * 1024 * 1024)
        withExtendedLifetime(animations) {}
    }

    @Test func junkBehindAnAnimationHeaderIsRefused() throws {
        for header in ["GIF89a", "GIF87a"] { #expect(StickerPicture.normalized(Data(header.utf8) + Data(count: 100_000)) == nil) }
        let webp = Data("RIFF".utf8) + Data([0, 0, 1, 0]) + Data("WEBPVP8X".utf8) + Data([10, 0, 0, 0, 2]) + Data(count: 5000)
        #expect(StickerFormat.isAnimatedWebP(webp))
        #expect(StickerPicture.normalized(webp) == nil)
        #expect(StickerPicture.normalized(Picture.animation(frames: 3, width: 40, height: 40)) != nil)
    }

    @Test func anArchiveCannotFillTheStore() async throws {
        let (device, _) = try await device()
        defer { device.remove() }
        let entries = (0..<30).map { index in
            (name: "\(index).gif", contents: Picture.animation(frames: 2 + index, width: 16, height: 16) + Data(count: 1_700_000))
        }
        let result = try await device.session.importStickers([("big.zip", Self.archive(entries))])
        #expect(result.added == 0 && result.unreadable == 1)
        #expect(try await device.session.stickers().isEmpty)
    }

    @Test func aPackTitleIsShortAndClean() async throws {
        let (device, _) = try await device()
        defer { device.remove() }
        let picture = Picture.encoded(Picture.make(width: 32, height: 32, color: Self.red), as: .png)
        for (index, title) in [String(repeating: "a", count: 100_000), "\u{202e}kedi\u{7}\nler", "\u{7}\u{202e}"].enumerated() {
            var contents = picture
            contents.append(UInt8(index))
            let pack = Self.archive([("title", Data(title.utf8)), ("author", Data(title.utf8)), ("1.png", contents)])
            _ = try await device.session.importStickers([("my_pack.zip", pack)])
            for sticker in try await device.session.stickers() { try await device.session.removeSticker(sticker.id) }
        }
        let packs = try await device.session.stickerPacks()
        #expect(Set(packs.map(\.title)) == [String(repeating: "a", count: 64), "kediler", "my pack"])
        #expect(packs.allSatisfy { $0.author.utf16.count <= 64 })
    }

    @Test(arguments: [12 * 1024, 512 * 1024]) func aHostilePageIsReadQuickly(_ length: Int) {
        for unit in ["<meta property=\"og:title\" ", "<title", "<title>", "<meta property=\"og:title\" content=\""] {
            let page = Data(String(repeating: unit, count: length / unit.utf8.count).utf8)
            let time = ContinuousClock().measure { _ = LinkPreview(url: "http://a", page: page) }
            #expect(time < .seconds(1), "\(unit) \(time)")
        }
    }

    @Test(arguments: [20_000, 1_000_000]) func bracketsAfterALinkAreTrimmedQuickly(_ count: Int) {
        let time = ContinuousClock().measure {
            #expect(LinkFinder.links(in: "http://a.b/" + String(repeating: ")", count: count)).map(\.url) == ["http://a.b/"])
            #expect(LinkFinder.links(in: "http://a.b/(" + String(repeating: "]).", count: count / 3)).first?.url == "http://a.b/(])")
        }
        #expect(time < .seconds(1), "\(time)")
    }

    @Test func fastPageReadingFindsWhatTheOriginalPatternsFind() throws {
        func original(_ pattern: String, _ page: String) -> String? {
            let expression = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            return expression.firstMatch(in: page, range: NSRange(page.startIndex..., in: page)).flatMap { Range($0.range(at: 1), in: page) }
                .map { String(page[$0]) }
        }
        let pieces = [
            " ", "\"", "'", ">", " <meta", "><meta", "><META ", " property=\"og:title\"", " property='og:title'", " content=\"a > b\"", " content='c'",
            "content=", " name=x", "<title", "<title>", "<title lang=x>", "</title>", "text", "<b", " og:title "
        ]
        var generator = SystemRandomNumberGenerator()
        let random = (0..<3000).map { _ in
            "<meta" + (0..<Int.random(in: 1...14, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
        }
        let known = [
            "<meta property=\"og:title\"  content='c'content='<title> name=x",
            "<meta property=\"og:title\" <meta content='c'>",
            "<meta <meta property=\"og:title\" content='c'><meta property=\"og:title\" content='d'>"
        ]
        for page in known + random {
            let markup = PageMarkup(page)
            let meta = "<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']*)[\"']"
            #expect(markup.meta("og:title") == original(meta, page), "\(page)")
            #expect(markup.title == original("<title[^>]*>([^<]*)</title>", page), "\(page)")
        }
    }

    @Test func fastTrimmingKeepsWhatTheOriginalKeeps() {
        func original(_ text: String) -> String {
            var kept = Array(text.utf16)
            while let last = kept.last {
                let rest = kept.dropLast()
                func closes(_ open: UInt16, _ close: UInt16) -> Bool { rest.count { $0 == open } <= rest.count { $0 == close } }
                guard last == 0x29 ? closes(0x28, 0x29) : last == 0x5d ? closes(0x5b, 0x5d) : Set(".,;:!?’'\"".utf16).contains(last) else { break }
                kept.removeLast()
            }
            return String(decoding: kept, as: UTF16.self)
        }
        for _ in 0..<3000 {
            let link = "http://a" + String((0..<Int.random(in: 0...16)).map { _ in "()[].,!b".randomElement()! })
            #expect(LinkFinder.links(in: link).map(\.url) == [original(link)])
        }
    }

    @Test func aScheduledMessageKeepsItsIdentifier() async throws {
        let (device, contacts) = try await device()
        defer { device.remove() }
        try await device.session.schedule("later", to: contacts[0], at: device.clock.now + 1000)
        let planned = try await device.session.scheduledMessages(for: contacts[0])
        device.clock.advance(seconds: 2)
        try await device.session.sendDueMessages()
        #expect(try await device.session.messages(with: contacts[0]).map(\.id) == planned.map(\.id))
    }

    @Test func oneBrokenConversationDoesNotHoldBackTheOthers() async throws {
        let (device, contacts) = try await device()
        defer { device.remove() }
        let session = device.session
        try await session.schedule("first", to: contacts[0], at: device.clock.now + 1000)
        try await session.schedule("second", to: contacts[1], at: device.clock.now + 2000)
        try await session.spoilRatchet(of: contacts[0])
        device.clock.advance(seconds: 3)
        try await session.sendDueMessages()
        #expect(try await session.messages(with: contacts[1]).map(\.body) == ["second"])
        #expect(try await session.scheduledMessages(for: contacts[0]).map(\.text) == ["first"])
        await session.lock()
        await #expect(throws: (any Error).self) { try await session.sendDueMessages() }
    }

    @Test func aScheduledReplyCountsItsHeader() async throws {
        let (device, contacts) = try await device()
        defer { device.remove() }
        try await device.session.send("target", to: contacts[0])
        let target = try await device.session.messages(with: contacts[0])[0].id
        let text = String(repeating: "x", count: StadeSession.waitingLimit)
        try await device.session.schedule(text, to: contacts[0], at: device.clock.now + 1000)
        await #expect(throws: MessageFailure.tooLong) {
            try await device.session.schedule(text, to: contacts[0], at: device.clock.now + 1000, replyingTo: target)
        }
    }

    @Test func aRemovedAvatarReachesAContactWithoutASession() async throws {
        let pair = try await LinkedPair()
        let alice = pair.alice.session, bob = pair.bob.session
        try await alice.setAvatar(picture: Picture.encoded(Picture.make(width: 64, height: 64, color: Self.red), as: .png))
        try await alice.setProfile(status: .dnd, bio: "bio")
        #expect(try await eventually { try await bob.chatAttributes()[pair.aliceID]?.avatar != nil })
        #expect(try await eventually { try await bob.chatAttributes()[pair.aliceID]?.bio == "bio" })
        await alice.disconnect()
        await bob.disconnect()
        for task in pair.tasks { _ = await task.result }
        let fresh = try await TestDevice()
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: backup) }
        let passphrase = UUID().uuidString
        #expect(try await alice.exportBackup(to: backup, passphrase: passphrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: backup, passphrase: passphrase, pin: SyntheticPin.current)
        try await fresh.session.setAvatar(picture: nil)
        try await fresh.session.setProfile(status: .none, bio: "")
        let (near, far) = LoopbackConnection.pair()
        let expected = try await bob.expectedPeer(pair.aliceID)
        let tasks = [
            Task { try await bob.serve(near, outbound: true, expecting: expected) }, Task { try await fresh.session.serve(far, outbound: false) }
        ]
        try await fresh.session.send("restored", to: pair.bobID)
        #expect(try await eventually { try await bob.messages(with: pair.aliceID).contains { $0.body == "restored" } })
        #expect(try await eventually { try await bob.chatAttributes()[pair.aliceID]?.avatar == nil })
        #expect(try await eventually { try await bob.chatAttributes()[pair.aliceID]?.bio ?? "" == "" })
        await fresh.session.disconnect()
        for task in tasks { _ = await task.result }
        fresh.remove()
        await pair.close()
    }

    #if os(macOS)
    @Test func aMovieThatPointsElsewhereIsNotFollowed() async throws {
        let film = try await Film.make(codec: .h264, type: .mov, seconds: 1)
        let pointer = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { for file in [film, pointer] { try? FileManager.default.removeItem(at: file) } }
        let movie = AVMutableMovie()
        let source = AVURLAsset(url: film)
        try movie.insertTimeRange(CMTimeRange(start: .zero, duration: await source.load(.duration)), of: source, at: .zero, copySampleData: false)
        try movie.writeHeader(to: pointer, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)
        #expect(await InMemoryVideo(try Data(contentsOf: film)).poster(maximumEdge: 100) != nil)
        #expect(await InMemoryVideo(try Data(contentsOf: pointer)).poster(maximumEdge: 100) == nil)
    }
    #endif
}

extension StadeSession {
    func spoilRatchet(of contactID: String) throws {
        try change(contactID) { $0.hasSession = true }
        try stored().records.put(.session, id: contactID, parent: "", Data("damaged".utf8))
    }
}
