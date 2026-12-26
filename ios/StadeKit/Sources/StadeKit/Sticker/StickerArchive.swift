import Foundation
import zlib

public enum StickerFormat {
    static func isZip(_ contents: Data) -> Bool {
        contents.starts(with: [0x50, 0x4b]) && contents.count >= 4 && [3, 5, 7].contains(contents.slice(2, 1).first)
    }

    static func isWebP(_ contents: Data) -> Bool {
        contents.count >= 12 && contents.starts(with: Data("RIFF".utf8)) && contents.slice(8, 4) == Data("WEBP".utf8)
    }

    static func isAnimatedWebP(_ contents: Data) -> Bool {
        isWebP(contents) && contents.count >= 21 && contents.slice(12, 4) == Data("VP8X".utf8) && contents.slice(20, 1).first! & 2 != 0
    }

    static func isPNG(_ contents: Data) -> Bool { contents.count >= 8 && contents.starts(with: [0x89, 0x50, 0x4e, 0x47]) }
    static func isJPEG(_ contents: Data) -> Bool { contents.starts(with: [0xff, 0xd8, 0xff]) }

    static func isGIF(_ contents: Data) -> Bool {
        contents.count >= 6 && (contents.starts(with: Data("GIF87a".utf8)) || contents.starts(with: Data("GIF89a".utf8)))
    }

    static func isSticker(_ contents: Data) -> Bool { isWebP(contents) || isPNG(contents) || isJPEG(contents) || isGIF(contents) }
    public static func isAnimated(_ contents: Data) -> Bool { isGIF(contents) || isAnimatedWebP(contents) }
}

enum StickerArchive {
    enum Rejection: Error, Equatable {
        case notReadable
        case empty
        case tooLarge
    }

    struct Image: Equatable {
        let name: String
        let contents: Data
    }

    struct Pack: Equatable {
        var title = ""
        var author = ""
        var images = [Image]()
        var unreadable = 0
    }

    static let maximumImages = 120
    private static let fallbackTitle = "Stickers"
    static let maximumLength = 64 * 1024 * 1024
    static let maximumKept = 32 * 1024 * 1024

    static func read(_ archive: Data, named fileName: String, prepare: (Data) -> Data? = { $0 }) throws -> Pack {
        guard archive.count <= maximumLength else { throw Rejection.tooLarge }
        guard StickerFormat.isZip(archive) else { throw Rejection.notReadable }
        var reader = ZipReader(archive)
        var pack = Pack()
        var kept = 0
        while let entry = try reader.next() {
            guard !entry.name.hasSuffix("/") else {
                _ = try reader.contents(of: entry, limit: 0)
                continue
            }
            let name = entry.name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            if !KotlinText.trimmed(name).isEmpty, !name.hasPrefix("."), pack.images.count + pack.unreadable >= maximumImages { break }
            let contents = try reader.contents(of: entry, limit: Attachment.maximumBytes)
            guard let contents, !KotlinText.trimmed(name).isEmpty, !name.hasPrefix(".") else { continue }
            let lowered = name.lowercased()
            if lowered == "identifier" || lowered == "title" {
                pack.title = KotlinText.trimmed(contents.lossyText)
            } else if lowered == "author" {
                pack.author = KotlinText.trimmed(contents.lossyText)
            } else if lowered.hasSuffix(".json") {
                let text = contents.lossyText
                if KotlinText.trimmed(pack.title).isEmpty { pack.title = field(["name", "title", "identifier"], in: text) }
                if KotlinText.trimmed(pack.author).isEmpty { pack.author = field(["publisher", "author"], in: text) }
            } else if StickerFormat.isSticker(contents), stem(of: lowered) != "tray" {
                guard let prepared = prepare(contents) else {
                    pack.unreadable += 1
                    continue
                }
                kept += prepared.count
                guard kept <= maximumKept else { throw Rejection.tooLarge }
                pack.images.append(Image(name: name, contents: prepared))
            }
        }
        guard !pack.images.isEmpty else { throw Rejection.empty }
        pack.title = DisplayName.sanitize(pack.title)
        pack.author = DisplayName.sanitize(pack.author)
        if pack.title.isEmpty { pack.title = DisplayName.sanitize(title(from: fileName)) }
        if pack.title.isEmpty { pack.title = fallbackTitle }
        return pack
    }

    static func title(from fileName: String) -> String {
        let last = fileName.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let cleaned = KotlinText.trimmed(stem(of: last).replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        return cleaned.isEmpty ? fallbackTitle : cleaned
    }

    private static func stem(of name: String) -> String {
        name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
    }

    private static func field(_ keys: [String], in text: String) -> String {
        for key in keys {
            guard let pattern = try? NSRegularExpression(pattern: "\"\(key)\"\\s*:\\s*\"([^\"]*)\"", options: .caseInsensitive),
                  let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text)
            else { continue }
            let value = KotlinText.trimmed(String(text[range]))
            if !value.isEmpty { return value }
        }
        return ""
    }
}

struct ZipReader {
    struct Entry {
        let name: String
        fileprivate let method: Int
        fileprivate let hasDescriptor: Bool
        fileprivate let checksum: Int
        fileprivate let compressedLength: Int
    }

    private static let headerLength = 30
    private static let maximumExpansion = 256 * 1024 * 1024
    private let archive: Data
    private var offset = 0
    private var expanded = 0

    init(_ archive: Data) { self.archive = Data(archive) }

    mutating func next() throws -> Entry? {
        guard offset + Self.headerLength <= archive.count, little(offset, 4) == 0x04034b50 else { return nil }
        let flags = little(offset + 6, 2), nameLength = little(offset + 26, 2), extraLength = little(offset + 28, 2)
        let start = offset + Self.headerLength
        guard flags & 1 == 0, start + nameLength + extraLength <= archive.count else { throw StickerArchive.Rejection.notReadable }
        let entry = Entry(
            name: archive.slice(start, nameLength).lossyText, method: little(offset + 8, 2), hasDescriptor: flags & 8 != 0,
            checksum: little(offset + 14, 4), compressedLength: little(offset + 18, 4)
        )
        offset = start + nameLength + extraLength
        return entry
    }

    mutating func contents(of entry: Entry, limit: Int) throws -> Data? {
        var kept = Data()
        var checksum = crc32(0, nil, 0)
        var length = 0
        func accept(_ bytes: UnsafeRawBufferPointer) throws {
            guard !bytes.isEmpty else { return }
            expanded += bytes.count
            guard expanded <= Self.maximumExpansion else { throw StickerArchive.Rejection.notReadable }
            checksum = crc32(checksum, bytes.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count))
            length += bytes.count
            if length <= limit { kept.append(contentsOf: bytes) } else { kept = Data() }
        }
        switch entry.method {
        case 0:
            guard !entry.hasDescriptor, offset + entry.compressedLength <= archive.count else { throw StickerArchive.Rejection.notReadable }
            try archive.slice(offset, entry.compressedLength).withUnsafeBytes(accept)
            offset += entry.compressedLength
        case 8:
            offset += try inflated(accept)
        default:
            throw StickerArchive.Rejection.notReadable
        }
        guard checksum == uLong(try expectedChecksum(of: entry)) else { throw StickerArchive.Rejection.notReadable }
        return length <= limit ? kept : nil
    }

    private mutating func expectedChecksum(of entry: Entry) throws -> Int {
        guard entry.hasDescriptor else { return entry.checksum }
        guard offset + 12 <= archive.count else { throw StickerArchive.Rejection.notReadable }
        let isMarked = little(offset, 4) == 0x08074b50
        let start = offset + (isMarked ? 4 : 0)
        guard start + 12 <= archive.count else { throw StickerArchive.Rejection.notReadable }
        offset = start + 12
        return little(start, 4)
    }

    private func inflated(_ accept: (UnsafeRawBufferPointer) throws -> Void) throws -> Int {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw StickerArchive.Rejection.notReadable
        }
        defer { inflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: 64 * 1024)
        return try archive.withUnsafeBytes { source in
            let base = source.bindMemory(to: Bytef.self).baseAddress!
            stream.next_in = UnsafeMutablePointer(mutating: base + offset)
            stream.avail_in = uInt(archive.count - offset)
            while true {
                let status = output.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw StickerArchive.Rejection.notReadable }
                let produced = output.count - Int(stream.avail_out)
                try output.withUnsafeBytes { try accept(UnsafeRawBufferPointer(rebasing: $0[..<produced])) }
                if status == Z_STREAM_END { return archive.count - offset - Int(stream.avail_in) }
            }
        }
    }

    private func little(_ position: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { $0 | Int(archive[position + $1]) << (8 * $1) }
    }
}
