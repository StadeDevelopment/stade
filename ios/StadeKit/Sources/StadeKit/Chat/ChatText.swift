import Foundation

public enum ChatText {
    private static let previewLength = 120

    public struct Labels: Sendable {
        public let photo: String
        public let voice: String
        public let video: String
        public let sticker: String
        public let unsupported: String

        public init(photo: String, voice: String, video: String, sticker: String, unsupported: String) {
            self.photo = photo
            self.voice = voice
            self.video = video
            self.sticker = sticker
            self.unsupported = unsupported
        }
    }

    public static func preview(of body: MessageBody, labels: Labels) -> String {
        switch body.kind {
        case .image: labels.photo
        case .voice: labels.voice
        case .video: labels.video
        case .sticker: labels.sticker
        case .unsupported: labels.unsupported
        case .text, .control:
            KotlinText.taking(previewLength, of: body.content.utf16.prefix { $0 != 0x0a && $0 != 0x0d })
        }
    }

    public static func isClose(_ time: Int64, after previous: Int64) -> Bool {
        let (gap, overflows) = time.subtractingReportingOverflow(previous)
        return !overflows && gap < 60_000
    }

    public static func duration(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        return "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
    }

    public static func remaining(_ milliseconds: Int64) -> String {
        let minutes = max(0, milliseconds) / 60_000
        guard minutes >= 60 else { return "\(minutes)m" }
        return "\(minutes / 60)h" + (minutes % 60 > 0 ? " \(minutes % 60)m" : "")
    }

    public static func paletteIndex(for seed: Data, count: Int) -> Int {
        Int(seed.reduce(Int32(0)) { ($0 &* 31 &+ Int32(Int8(bitPattern: $1))) & 0x7fffffff }) % count
    }
}
