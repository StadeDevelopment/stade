import AVFoundation
import StadeKit
import StadeUI
import SwiftUI
import UIKit
import XCTest
@testable import Stade

@MainActor
final class ChatPartsTests: XCTestCase {
    private var model: AppModel!
    private var contactID = ""
    private var window: UIWindow!

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        )
        await model.open()
        await model.create(pin: SyntheticPins().current, nickname: "Synthetic")
        _ = await model.accept(try Invitation.create(owner: .generate(nickname: "Mira", createdAt: 0), addresses: []), alias: "")
        contactID = try XCTUnwrap(model.snapshot.chats.first?.id)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        await model.wipe()
    }

    private func tools(_ language: AppLocale = .english) -> ConversationTools {
        ConversationTools(room: .contact(contactID), access: model, strings: ChatStrings(language), player: VoicePlayer()) { "\($0)" }
    }

    private func messages() async -> [ChatMessage] {
        let id = contactID
        return await model.perform { try await $0.messages(with: id) } ?? []
    }

    private func picture(_ color: UIColor = .systemTeal, width: Int = 320, height: Int = 200) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.systemYellow.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        }
    }

    private func animation() throws -> Data {
        let contents = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(contents, "com.compuserve.gif" as CFString, 2, nil))
        for color in [UIColor.systemRed, .systemBlue] {
            let frame = try XCTUnwrap(UIImage(data: picture(color, width: 96, height: 96))?.cgImage)
            CGImageDestinationAddImage(target, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return contents as Data
    }

    private func voice() throws -> VoiceNote {
        try VoiceNote(recording: (0..<OpusVoice.sampleRate * 2).map { Int16(9000 * sin(Double($0) * 2 * .pi * 440 / Double(OpusVoice.sampleRate))) })
    }

    private func video() async throws -> MessageVideo {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("stade-test-" + UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 240
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 8), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try await MessageVideo(preparing: file)
    }

    func testOneSendDeliversEveryAttachmentAsTheOriginalDoes() async throws {
        let tools = tools()
        await tools.open()
        XCTAssertEqual(tools.buttonMode, .microphone)
        tools.draft = "  Caption  "
        tools.pictures = [try MessageImage(preparing: picture()), try MessageImage(preparing: picture(.red))]
        tools.video = try await video()
        tools.voice = try voice()
        XCTAssertEqual(tools.buttonMode, .send)
        await tools.send()
        let sent = await messages()
        XCTAssertEqual(sent.map(\.content.kind), [.image, .image, .video, .voice])
        XCTAssertEqual(sent.map(\.content.caption), ["Caption", "", "", ""])
        XCTAssertNil(tools.notice)
        XCTAssertFalse(tools.canSend)
        XCTAssertEqual(sent.last?.content.voice?.duration, try voice().duration)
    }

    func testTextIsSentAloneAndAFailureKeepsIt() async {
        let tools = tools()
        await tools.open()
        tools.draft = " Hello "
        await tools.send()
        let sent = await messages()
        XCTAssertEqual(sent.map { ChatText.preview(of: $0.content, labels: ChatStrings(.english).labels) }, ["Hello"])
        tools.draft = String(repeating: "a", count: 5_000_000)
        await tools.send()
        let after = await messages()
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(tools.draft.count, 5_000_000)
        XCTAssertEqual(tools.notice?.kind, .error)
    }

    func testTheDraftReturnsAndLeavesAfterSending() async {
        let first = tools()
        await first.open()
        first.draft = "Unfinished"
        await first.leave()
        let second = tools()
        await second.open()
        XCTAssertEqual(second.draft, "Unfinished")
        await second.send()
        await second.leave()
        let third = tools()
        await third.open()
        XCTAssertEqual(third.draft, "")
    }

    func testSchedulingTakesOnlyTextInTheFuture() async {
        let tools = tools()
        await tools.open()
        XCTAssertFalse(tools.canSchedule())
        XCTAssertEqual(tools.notice?.kind, .info)
        tools.draft = "Later"
        await tools.schedule(at: 1000)
        XCTAssertEqual(tools.draft, "Later")
        XCTAssertTrue(tools.scheduled.isEmpty)
        await tools.schedule(at: Int64(Date.now.timeIntervalSince1970 * 1000) + 3_600_000)
        XCTAssertEqual(tools.draft, "")
        XCTAssertEqual(tools.scheduled.map(\.text), ["Later"])
        await tools.cancelScheduled(tools.scheduled[0])
        XCTAssertTrue(tools.scheduled.isEmpty)
    }

    func testStickersPinsStarsSearchAndDeletion() async throws {
        let tools = tools()
        await tools.open()
        await tools.addSticker(try animation())
        await tools.addSticker(Data("not a picture".utf8))
        XCTAssertEqual(tools.notice?.text, "Couldn't create sticker")
        XCTAssertEqual(tools.stickers.count, 1)
        let huge = Data("GIF8".utf8) + Data(count: 2_000_000)
        let isHandled = await tools.addsWithoutEditing(huge), needsMaker = await tools.addsWithoutEditing(picture())
        XCTAssertTrue(isHandled)
        XCTAssertFalse(needsMaker)
        XCTAssertEqual(tools.notice?.text, "That GIF is too large. Try one under 1.8 MB.")
        XCTAssertEqual(tools.stickers.count, 1)
        await tools.send(tools.stickers[0])
        for text in ["one apple", "two apples"] {
            tools.draft = text
            await tools.send()
        }
        let sent = await messages()
        XCTAssertEqual(sent.first?.content.kind, .sticker)
        let found = await tools.find("apple", .all)
        XCTAssertEqual(Set(found), Set(sent.dropFirst().map(\.id)))
        let marked = sent[1].id, both = Set(sent.dropFirst().map(\.id))
        await tools.pin([marked])
        XCTAssertEqual(tools.pinned, [marked])
        await tools.pin([marked])
        XCTAssertEqual(tools.pinned, [])
        await tools.star([marked])
        await tools.star(both)
        XCTAssertEqual(tools.starred, both)
        await tools.star(both)
        XCTAssertEqual(tools.starred, [])
        await tools.star(both)
        await tools.delete([marked])
        XCTAssertEqual(tools.starred, both.subtracting([marked]))
        let left = await messages()
        XCTAssertEqual(left.count, 2)
        await tools.remove(tools.stickers[0])
        XCTAssertTrue(tools.stickers.isEmpty)
    }

    func testOnlyWebAddressesBecomeLinks() {
        let text = "Bak 👀 www.example.com, (http://a.onion/x) javascript:alert(1) tel:123"
        let linked = LinkedText.linked(text, .red)
        XCTAssertEqual(String(linked.characters), text)
        XCTAssertEqual(linked.runs.compactMap { $0.link?.absoluteString }, ["https://www.example.com", "http://a.onion/x"])
    }

    func testLockingRemovesPlainMediaFiles() async throws {
        let left = try MediaFiles.newFile(extension: "mov")
        try Data("video".utf8).write(to: left)
        model.lockNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
        let another = try MediaFiles.newFile(extension: "mov")
        try Data("video".utf8).write(to: another)
        await model.open()
        XCTAssertFalse(FileManager.default.fileExists(atPath: another.path))
    }

    func testRecordingEndsWhenTheSystemTakesTheMicrophone() {
        func interruption(_ type: AVAudioSession.InterruptionType) -> Notification {
            Notification(name: AVAudioSession.interruptionNotification, userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
        }
        XCTAssertTrue(VoiceRecorder.takesMicrophone(interruption(.began)))
        XCTAssertFalse(VoiceRecorder.takesMicrophone(interruption(.ended)))
        XCTAssertFalse(VoiceRecorder.takesMicrophone(Notification(name: .AVAudioEngineConfigurationChange)))
    }

    func testLeavingAChatWithoutRecordingLeavesTheMicrophoneAlone() {
        let recorder = VoiceRecorder()
        recorder.cancel()
        XCTAssertFalse(Mirror(reflecting: recorder).children.contains { $0.value is AVAudioEngine })
    }

    func testSearchStepsWrapAround() {
        let state = ChatSearchState()
        state.show(["a", "b", "c"])
        XCTAssertEqual(state.current, "a")
        state.step(forward: false)
        XCTAssertEqual(state.current, "c")
        state.step(forward: true)
        XCTAssertEqual(state.current, "a")
        state.close()
        XCTAssertNil(state.current)
    }

    func testTypingIsSentOnceAndEndsWhenTheFieldIsEmpty() async throws {
        var sent = [Bool]()
        let reporter = TypingReporter { sent.append($0) }
        for text in ["a", "ab", "abc", ""] {
            reporter.changed(text)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(sent, [true, false])
        reporter.stop()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(sent, [true, false])
        reporter.changed("a")
        try await Task.sleep(for: .milliseconds(3400))
        XCTAssertEqual(sent, [true, false, true, false])
    }

    func testVoicePausesAndResumes() async throws {
        let player = VoicePlayer(), note = try voice()
        try await player.toggle(note, id: "a")
        XCTAssertTrue(player.isPlaying("a"))
        try await player.toggle(note, id: "a")
        XCTAssertFalse(player.isPlaying("a"))
        XCTAssertEqual(player.playing, "a")
        try await player.toggle(note, id: "a")
        XCTAssertTrue(player.isPlaying("a"))
        player.stop()
        XCTAssertNil(player.playing)
    }

    func testEditedPictureKeepsTheChosenArea() async throws {
        let tools = tools()
        tools.pictures = [try MessageImage(preparing: picture())]
        let cut = try PictureEditing.apply(crop: CropArea.full.resized(.bottomRight, x: -0.5, y: -0.5), strokes: [], to: tools.pictures[0].data)
        await tools.replacePicture(at: 0, with: cut)
        let shown = try XCTUnwrap(UIImage(data: tools.pictures[0].data))
        XCTAssertEqual(shown.size.width * shown.scale, 160)
        XCTAssertEqual(shown.size.height * shown.scale, 100)
        await tools.replacePicture(at: 5, with: cut)
        XCTAssertEqual(tools.pictures.count, 1)
    }

    func testEveryPartIsDrawn() async throws {
        let still = picture()
        let id = contactID
        let turkish = tools(.turkish), clip = try voice(), film = try await video(), moving = try animation()
        await turkish.open()
        turkish.voice = clip
        turkish.video = film
        turkish.pictures = [try MessageImage(preparing: still)]
        await turkish.send()
        await turkish.addSticker(moving)
        await turkish.addSticker(still)
        await turkish.send(turkish.stickers[0])
        let sent = await messages()
        await turkish.star([sent[0].id, sent[2].id])
        let starred = await model.perform { try await $0.starredMessages() } ?? []
        XCTAssertEqual(starred.count, 2)
        let page = "<title>Başlık</title><meta property=\"og:description\" content=\"Kısa açıklama metni\">"
        let link = try XCTUnwrap(LinkPreview(url: "http://example.onion/a", page: Data(page.utf8)))
        let stored = await model.perform { try await $0.preferences() }
        let preferences = try XCTUnwrap(stored)
        let address = "4" + String(repeating: "A", count: 94)
        let payment = try XCTUnwrap(MoneroPayment(in: "monero:\(address)?tx_amount=1.5"))
        await model.perform { try await $0.schedule("Yarın görüşürüz", to: id, at: Int64(Date.now.timeIntervalSince1970 * 1000) + 90_000_000) }
        await turkish.refresh()
        turkish.draft = "Merhaba"
        turkish.pictures = [try MessageImage(preparing: still)]
        turkish.voice = clip
        turkish.video = film
        for scheme in [ColorScheme.dark, .light] {
            let name = scheme == .dark ? "dark" : "light"
            try await show(VStack(alignment: .leading, spacing: 12) {
                VoiceMessageContent(id: sent[2].id, content: sent[2].content, player: VoicePlayer())
                VideoMessageContent(id: sent[1].id, content: sent[1].content)
                StickerMessageContent(id: sent[3].id, content: sent[3].content)
                LinkPreviewCard(
                    preview: link, isOutgoing: false
                )
                MoneroPaymentCard(payment: payment, isOutgoing: true)
                TypingBubble()
            }.padding(), scheme, "messages-" + name)
            try await show(VStack(spacing: 0) {
                PinnedMessageBanner(snippet: "Sabit mesaj", count: 1) {} onUnpin: {}
                ChatSearchBar(state: turkish.search) { _, _ in [] }
                Spacer()
                ConversationComposer(tools: turkish) {}
            }, scheme, "composer-" + name)
            try await show(RecordingStrip(elapsed: 7000, cancelProgress: 0.3) {}.padding(), scheme, "recording-" + name)
            try await show(StickerPanel(
                stickers: turkish.stickers, packs: [], onSend: { _ in }, onCreate: {}, onImport: {}, onDelete: { _ in }, onDeletePack: { _ in },
                tab: .stickers
            ), scheme, "stickers-" + name)
            try await show(ScheduleMessageDialog {} onConfirm: { _ in }, scheme, "schedule-" + name)
            try await show(ScheduledMessagesSheet(messages: turkish.scheduled) { _ in }, scheme, "scheduled-" + name)
            try await show(MyProfilePanel(
                nickname: "Deniz", signingKey: Data([3]), preferences: preferences, onSave: { _, _ in }, onAvatar: { _ in }, onClose: {}
            ), scheme, "profile-" + name)
            try await show(StarredMessagesList(messages: starred, onBack: {}) { _ in } onUnstar: { _ in }, scheme, "starred-" + name)
            try await show(ArchiveSettings(keepsArchived: .constant(true), archivedCount: 2) {} onUnarchiveAll: {}, scheme, "archive-" + name)
        }
        try await show(try XCTUnwrap(PictureEditor(contents: still, onSave: { _ in }, onCancel: {})), .dark, "editor")
        try await show(try XCTUnwrap(PictureEditor(contents: still, isCircular: true, onSave: { _ in }, onCancel: {})), .dark, "avatar-editor")
        try await show(StickerMaker(contents: still, onSave: { _ in }, onCancel: {}), .dark, "sticker-maker")
        try await show(PhotoScreen(content: sent[0].content), .dark, "viewer")
        try await show(StickerDetails(contents: moving, timestamp: 1_790_000_000_000, canSave: true, onSave: {}, onClose: {}), .dark, "sticker-details")
        XCTAssertNil(PictureEditor(contents: Data("x".utf8), onSave: { _ in }, onCancel: {}))
    }

    private func show(_ content: some View, _ scheme: ColorScheme, _ name: String) async throws {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return XCTFail("no scene") }
        window?.isHidden = true
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: ZStack {
            StadePalette.stade.background.color.ignoresSafeArea()
            content
        }
        .environment(\.chatStrings, ChatStrings(.turkish))
        .environment(model))
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(900))
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = "stade-parts-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
