import CoreGraphics
import Foundation
import Testing
@testable import StadeKit

private struct ChatBodies: Decodable {
    struct Attachment: Decodable {
        let body: String
        let type: String
        let replyTo: String?
        let caption: String
        let bytes: Hex?
        let duration: Int?
    }

    struct Profile: Decodable {
        let bio: String
        let status: String
        let body: String
    }

    struct Control: Decodable {
        struct Profile: Decodable {
            let status: String
            let bio: String
        }

        let body: String
        let avatar: Hex?
        let typing: Bool?
        let profile: Profile?
    }

    struct Preview: Decodable {
        let body: String
        let preview: String
    }

    let limit: Int
    let attachments: [Attachment]
    let profiles: [Profile]
    let controls: [Control]
    let previews: [Preview]
}

private struct ChatTexts: Decodable {
    struct Links: Decodable {
        struct Span: Decodable {
            let start: Int
            let end: Int
            let url: String
        }

        let text: String
        let spans: [Span]
    }

    struct Payment: Decodable {
        let text: String
        let address: String?
        let amount: String?
        let description: String?
        let recipient: String?
        let uri: String?
    }

    struct Amount: Decodable {
        let ms: Int64
        let text: String
    }

    struct Palette: Decodable {
        let seed: Hex
        let index: Int
    }

    let links: [Links]
    let payments: [Payment]
    let remaining: [Amount]
    let durations: [Amount]
    let palette: [Palette]
}

private struct Voices: Decodable {
    struct Hostile: Decodable {
        let name: String
        let stream: Hex
        let samples: Int
    }

    let pcm: Hex
    let stream: Hex
    let decoded: Hex
    let body: String
    let partialSamples: Int
    let partialPackets: Int
    let hostile: [Hostile]
}

private struct Stickers: Decodable {
    struct Archive: Decodable {
        struct Image: Decodable {
            let name: String
            let bytes: Hex
        }

        let name: String
        let archive: Hex
        let rejection: String?
        let title: String?
        let author: String?
        let images: [Image]?
    }

    struct Format: Decodable {
        let bytes: Hex
        let png: Bool
        let gif: Bool
        let webp: Bool
        let animated: Bool
        let jpeg: Bool
        let zip: Bool
    }

    struct Title: Decodable {
        let name: String
        let title: String
    }

    let archives: [Archive]
    let formats: [Format]
    let titles: [Title]
}

enum Speech {
    static func samples(_ count: Int) -> [Int16] {
        (0..<count).map { index in
            let time = Double(index) / 16000
            let envelope = 0.5 + 0.5 * sin(2 * .pi * 3 * time)
            return Int16(envelope * (6000 * sin(2 * .pi * 220 * time) + 3000 * sin(2 * .pi * 660 * time) + 1500 * sin(2 * .pi * 1540 * time)))
        }
    }

    static func samples(_ bytes: Data) -> [Int16] {
        stride(from: 0, to: bytes.count - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
    }

    static func correlation(_ left: [Int16], _ right: [Int16]) -> Double {
        (-400...400).map { lag in
            var both = 0.0, first = 0.0, second = 0.0
            for index in 1600..<(min(left.count, right.count) - 1600) {
                let a = Double(left[index]), b = Double(right[index + lag])
                both += a * b
                first += a * a
                second += b * b
            }
            return both / (first * second).squareRoot()
        }.max()!
    }
}

@Suite("Chat bodies made by the Kotlin product")
struct ChatVectorTests {
    @Test func attachmentsMatchKotlin() throws {
        let vectors: ChatBodies = try Golden.load("chatbodies")
        #expect(vectors.limit == Attachment.maximumBytes)
        for item in vectors.attachments {
            let body = MessageBody(item.body)
            #expect(body.kind.rawValue.uppercased() == item.type, "\(item.body)")
            #expect(body.replyTo == item.replyTo)
            #expect(body.caption == item.caption)
            #expect((body.kind == .voice ? body.voice?.stream : body.attachment) == item.bytes?.data, "\(item.body)")
            #expect(body.voice?.duration == item.duration)
            if let voice = body.voice, item.replyTo == nil { #expect(voice.body == item.body) }
            if let contents = body.attachment, item.replyTo == nil {
                if body.kind == .video { #expect(Attachment.video(contents, caption: item.caption) == item.body) }
                if body.kind == .sticker { #expect(Attachment.sticker(contents) == item.body) }
            }
        }
    }

    @Test func profilesAvatarsAndTypingMatchKotlin() throws {
        let vectors: ChatBodies = try Golden.load("chatbodies")
        for item in vectors.profiles {
            #expect(PresenceBody.profile(ChatProfile(status: item.status, bio: item.bio)).encoded == item.body)
        }
        for item in vectors.controls {
            let parsed = PresenceBody(item.body)
            #expect(MessageBody(item.body).kind == .control)
            switch parsed {
            case .avatar(let contents):
                #expect(contents == item.avatar?.data)
                #expect(item.typing == nil && item.profile == nil)
            case .typing(let isTyping): #expect(isTyping == item.typing)
            case .profile(let profile):
                #expect(profile.status == item.profile?.status)
                #expect(profile.bio == item.profile?.bio)
            case nil: #expect(item.avatar == nil && item.typing == nil && item.profile == nil, "\(item.body)")
            }
        }
        #expect(PresenceBody.avatar(Data([1, 2, 3, 255])).encoded == vectors.controls[0].body)
        #expect(PresenceBody.avatar(nil).encoded == vectors.controls[1].body)
        #expect(PresenceBody.typing(true).encoded == vectors.controls[3].body)
        #expect(PresenceBody.typing(false).encoded == vectors.controls[4].body)
    }

    @Test func previewsMatchKotlin() throws {
        let vectors: ChatBodies = try Golden.load("chatbodies")
        let labels = ChatText.Labels(photo: "P", voice: "V", video: "D", sticker: "S", unsupported: "U")
        for item in vectors.previews { #expect(ChatText.preview(of: MessageBody(item.body), labels: labels) == item.preview) }
    }

    @Test func oversizedAttachmentsAreNotDecoded() {
        let limit = Data(count: Attachment.maximumBytes)
        #expect(MessageBody(Attachment.sticker(limit)).attachment?.count == Attachment.maximumBytes)
        #expect(MessageBody(Attachment.sticker(limit + [0])).attachment == nil)
        #expect(PresenceBody(PresenceBody.avatar(limit + [0]).encoded) == .avatar(nil))
    }

    @Test func linksMatchKotlin() throws {
        let vectors: ChatTexts = try Golden.load("chattext")
        for item in vectors.links {
            let expected = item.spans.map { LinkSpan(range: NSRange(location: $0.start, length: $0.end - $0.start), url: $0.url) }
            #expect(LinkFinder.links(in: item.text) == expected, "\(item.text)")
        }
    }

    @Test func moneroRequestsMatchKotlin() throws {
        let vectors: ChatTexts = try Golden.load("chattext")
        for item in vectors.payments {
            let payment = MoneroPayment(in: item.text)
            #expect(payment?.address == item.address, "\(item.text)")
            #expect(payment?.amount == item.amount)
            #expect(payment?.description == item.description)
            #expect(payment?.recipient == item.recipient)
            let isAscii = [item.description, item.recipient].compactMap(\.self).allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } }
            if isAscii {
                #expect(payment?.uri == item.uri)
            } else {
                let written = try #require(payment)
                #expect(written.uri.hasSuffix("?tx_amount=0.25&recipient_name=Ay%C5%9Fe%20K&tx_description=Kahve%20ve%20s%C3%BCt"))
                #expect(MoneroPayment(in: written.uri) == written)
            }
        }
        let code = try #require(MoneroPayment(in: "monero:4" + String(repeating: "A", count: 94))?.code)
        #expect(code.width == code.height && code.width >= 37)
    }

    @Test func amountsAndPaletteMatchKotlin() throws {
        let vectors: ChatTexts = try Golden.load("chattext")
        for item in vectors.remaining { #expect(ChatText.remaining(item.ms) == item.text) }
        for item in vectors.durations { #expect(ChatText.duration(Int(item.ms)) == item.text) }
        for item in vectors.palette {
            #expect((1...64).contains { ChatText.paletteIndex(for: item.seed.data, count: $0) == item.index })
        }
    }

    @Test func kotlinVoiceIsHeardOnApple() throws {
        let vectors: Voices = try Golden.load("voice")
        let source = Speech.samples(vectors.pcm.data)
        #expect(source.count == 16000)
        let voice = try #require(MessageBody(vectors.body).voice)
        #expect(voice.stream == vectors.stream.data)
        #expect(voice.duration == 1000)
        let heard = try voice.samples(), reference = Speech.samples(vectors.decoded.data)
        #expect(heard.count == reference.count)
        #expect(Speech.correlation(reference, heard) > 0.999)
        #expect(Speech.correlation(source, heard) > 0.9)
    }

    @Test func hostileVoiceIsTreatedLikeKotlin() throws {
        let vectors: Voices = try Golden.load("voice")
        for item in vectors.hostile {
            if item.samples < 0 {
                #expect(throws: VoiceFailure.self, "\(item.name)") { try OpusVoice.decode(item.stream.data) }
            } else {
                #expect(try OpusVoice.decode(item.stream.data).count == item.samples, "\(item.name)")
            }
        }
    }

    @Test func voiceSurvivesItsOwnRoundTrip() throws {
        let source = Speech.samples(48_123)
        let voice = try VoiceNote(recording: source)
        #expect(voice.duration == 48_123 / 16)
        #expect(voice.stream.count < 12_000)
        let again = try #require(MessageBody(voice.body).voice)
        #expect(again == voice)
        let heard = try again.samples()
        #expect(heard.count >= source.count && heard.count <= source.count + 960)
        #expect(Speech.correlation(source, heard) > 0.9)
        #expect(throws: VoiceFailure.tooShort) { try VoiceNote(recording: Speech.samples(15_999)) }
    }

    @Test func stickerArchivesMatchKotlin() throws {
        let vectors: Stickers = try Golden.load("stickers")
        for item in vectors.archives {
            guard let rejection = item.rejection else {
                let pack = try StickerArchive.read(item.archive.data, named: item.name)
                #expect(pack.title == item.title)
                #expect(pack.author == item.author)
                #expect(pack.images.map(\.name) == item.images?.map(\.name))
                #expect(pack.images.map(\.contents) == item.images?.map(\.bytes.data))
                continue
            }
            let expected: StickerArchive.Rejection = rejection == "Empty" ? .empty : rejection == "TooLarge" ? .tooLarge : .notReadable
            #expect(throws: expected, "\(item.name)") { try StickerArchive.read(item.archive.data, named: item.name) }
        }
        for item in vectors.titles { #expect(StickerArchive.title(from: item.name) == item.title) }
        for item in vectors.formats {
            let contents = item.bytes.data
            #expect(StickerFormat.isPNG(contents) == item.png)
            #expect(StickerFormat.isGIF(contents) == item.gif)
            #expect(StickerFormat.isWebP(contents) == item.webp)
            #expect(StickerFormat.isAnimatedWebP(contents) == item.animated)
            #expect(StickerFormat.isJPEG(contents) == item.jpeg)
            #expect(StickerFormat.isZip(contents) == item.zip)
        }
    }

    @Test func damagedArchivesNeverCrash() throws {
        let vectors: Stickers = try Golden.load("stickers")
        let archive = vectors.archives[0].archive.data
        for length in 0..<archive.count { _ = try? StickerArchive.read(archive.prefix(length), named: "a.zip") }
        for index in archive.indices {
            for mask in [UInt8(0xff), 0x01, 0x80] {
                var changed = archive
                changed[index] ^= mask
                _ = try? StickerArchive.read(changed, named: "a.zip")
            }
        }
    }
}
