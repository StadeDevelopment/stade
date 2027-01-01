import Foundation

public enum InvitationFile {
    public static let fileExtension = "stadeid"
    public static let maximumBytes = 128 * 1024
    private static let prefix = "STADE2-"
    private static let byteOrderMark = "\u{feff}"

    public static func validText(_ text: String) -> String? {
        let trimmed = KotlinText.trimmed(text)
        guard KotlinText.hasPrefix(trimmed, prefix), trimmed.utf16.count > prefix.utf16.count,
              !trimmed.utf16.contains(where: { KotlinText.isWhitespace($0) || KotlinText.isControl($0) })
        else { return nil }
        return trimmed
    }

    public static func text(from contents: Data) -> String? {
        guard contents.count <= maximumBytes, let decoded = String(data: contents, encoding: .utf8) else { return nil }
        return validText(KotlinText.hasPrefix(decoded, byteOrderMark) ? KotlinText.dropping(byteOrderMark, from: decoded) : decoded)
    }

    public static func read(_ url: URL) -> String? {
        guard url.isFileURL, url.pathExtension.lowercased() == fileExtension,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        guard let contents = try? handle.read(upToCount: maximumBytes + 1) else { return nil }
        return text(from: contents)
    }
}
