import Foundation
import StadeCrypto

extension StadeSession {
    public func stickers() throws -> [Sticker] { try stored().stickers() }
    public func stickerPacks() throws -> [StickerPack] { try stored().stickerPacks() }

    public func addSticker(_ contents: Data) throws {
        guard let made = StickerPicture.made(from: contents) else { throw MessageImage.Failure.unreadable }
        try keep(made)
    }

    public func keepSticker(from message: ChatMessage) throws {
        guard message.content.kind == .sticker, let contents = message.content.attachment, let kept = StickerPicture.normalized(contents)
        else { throw MessageImage.Failure.unreadable }
        try keep(kept)
    }

    private func keep(_ normalized: Data) throws {
        try stored().save(Sticker(id: newID(), contents: normalized, createdAt: now(), packID: nil, hash: nil))
        changeFeed.yield()
    }

    public func removeSticker(_ id: String) throws {
        try stored().records.delete(.sticker, id: id)
        changeFeed.yield()
    }

    public func removeStickerPack(_ id: String) throws {
        let storage = try stored()
        try storage.records.transaction {
            for sticker in try storage.stickers() where sticker.packID == id { try storage.records.delete(.sticker, id: sticker.id) }
            try storage.records.delete(.stickerPack, id: id)
        }
        changeFeed.yield()
    }

    public func importStickers(_ files: [(name: String, contents: Data)]) async throws -> StickerImportResult {
        var result = StickerImportResult()
        var loose = [Data]()
        for file in files {
            if StickerFormat.isZip(file.contents) {
                guard let pack = try? await Self.prepare(file.contents, named: file.name) else {
                    result.unreadable += 1
                    continue
                }
                result.unreadable += pack.unreadable
                let identifier = try newID()
                let added = try store(pack.images, packID: identifier, result: &result) {
                    try $0.save(StickerPack(id: identifier, title: pack.title, author: pack.author, createdAt: self.now()))
                }
                if added > 0 { result.packs.append(pack.title) }
            } else if let image = await Self.normalize(file.contents) {
                loose.append(image)
            } else {
                result.unreadable += 1
            }
        }
        _ = try store(loose, packID: nil, result: &result) { _ in }
        changeFeed.yield()
        return result
    }

    private struct PreparedPack: Sendable {
        let title: String
        let author: String
        let images: [Data]
        let unreadable: Int
    }

    private static func normalize(_ contents: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) { StickerPicture.normalized(contents) }.value
    }

    private static func prepare(_ archive: Data, named name: String) async throws -> PreparedPack {
        try await Task.detached(priority: .userInitiated) {
            let pack = try StickerArchive.read(archive, named: name) { contents in autoreleasepool { StickerPicture.normalized(contents) } }
            return PreparedPack(title: pack.title, author: pack.author, images: pack.images.map(\.contents), unreadable: pack.unreadable)
        }.value
    }

    private func store(
        _ images: [Data], packID: String?, result: inout StickerImportResult, prepare: (SessionStorage) throws -> Void
    ) throws -> Int {
        let storage = try stored()
        var known = Set(try storage.stickers().compactMap(\.hash))
        var fresh = [(contents: Data, hash: String)]()
        for image in images {
            let hash = try CoreCrypto.blake2b256(image).hexadecimal
            if known.insert(hash).inserted { fresh.append((image, hash)) } else { result.duplicates += 1 }
        }
        guard !fresh.isEmpty else { return 0 }
        let time = now()
        try storage.records.transaction {
            try prepare(storage)
            for (index, image) in fresh.enumerated() {
                try storage.save(Sticker(
                    id: newID(), contents: image.contents, createdAt: time + Int64(index), packID: packID, hash: image.hash
                ))
            }
        }
        result.added += fresh.count
        return fresh.count
    }
}
