import Foundation

public struct SharedFile: Equatable, Sendable {
    public let name: String
    public let contents: Data
}

public enum SharedContent: Equatable, Sendable {
    public static let fileLimit = 64 * 1024 * 1024

    case invitation(String)
    case sticker(SharedFile)

    public init?(contentsOf file: URL) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let contents = try? handle.read(upToCount: Self.fileLimit + 1) else { return nil }
        self.init(name: file.lastPathComponent, contents: contents)
    }

    public init?(name: String, contents: Data) {
        if let text = InvitationFile.text(from: contents) {
            self = .invitation(text)
        } else if contents.count <= Self.fileLimit, Self.isPicture(contents) || Self.isArchive(contents) {
            self = .sticker(SharedFile(name: name, contents: contents))
        } else {
            return nil
        }
    }

    private static func isPicture(_ contents: Data) -> Bool {
        let head = [UInt8](contents.prefix(12))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool { head.dropFirst(offset).starts(with: bytes) }
        return starts([0x89, 0x50, 0x4e, 0x47]) || starts([0xff, 0xd8, 0xff]) || starts(Array("GIF8".utf8))
            || (starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8))
    }

    private static func isArchive(_ contents: Data) -> Bool {
        let head = [UInt8](contents.prefix(4))
        return head.count == 4 && head.starts(with: [0x50, 0x4b]) && [0x03, 0x05, 0x07].contains(head[2])
    }
}
