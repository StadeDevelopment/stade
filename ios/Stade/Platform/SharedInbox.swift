import Foundation
import Observation
import StadeKit

@MainActor
@Observable
final class SharedInbox {
    static let shared = SharedInbox()
    private static let stickerLimit = 64
    private static let byteLimit = 128 * 1024 * 1024

    private(set) var invitation: String?
    private(set) var stickers = [SharedFile]()
    private(set) var refusals = 0

    func receive(_ file: URL) async {
        guard file.isFileURL else { return }
        let content = await Task.detached { () -> SharedContent? in
            let isScoped = file.startAccessingSecurityScopedResource()
            defer {
                if isScoped { file.stopAccessingSecurityScopedResource() }
                Self.removeCopy(file)
            }
            return SharedContent(contentsOf: file)
        }.value
        switch content {
        case .invitation(let code): invitation = code
        case .sticker(let sticker)
            where stickers.count < Self.stickerLimit
                && stickers.reduce(sticker.contents.count) { $0 + $1.contents.count } <= Self.byteLimit:
            stickers.append(sticker)
        case .sticker, nil: refusals += 1
        }
    }

    func takeInvitation() -> String? {
        defer { invitation = nil }
        return invitation
    }

    func takeStickers() -> [SharedFile] {
        defer { stickers = [] }
        return stickers
    }

    func clear() {
        invitation = nil
        stickers = []
    }

    nonisolated static func removeCopy(_ file: URL, documents: URL = .documentsDirectory) {
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        guard file.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path else { return }
        try? FileManager.default.removeItem(at: file)
    }
}

extension AppModel {
    @discardableResult
    func open(_ url: URL, inbox: SharedInbox = .shared) -> Task<Void, Never>? {
        guard url.isFileURL else { return nil }
        guard url.pathExtension.lowercased() == InvitationFile.fileExtension else {
            return Task {
                await inbox.receive(url)
                if let code = inbox.takeInvitation() { receive(invitation: code) }
            }
        }
        receive(url)
        SharedInbox.removeCopy(url)
        return nil
    }
}
