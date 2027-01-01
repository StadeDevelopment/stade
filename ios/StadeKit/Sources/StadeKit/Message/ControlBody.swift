import Foundation

public enum VanishDuration {
    public static let options: [Int64] = [30, 60, 6 * 60, 12 * 60, 24 * 60].map { $0 * 60 * 1000 }
    static let maximum: Int64 = 24 * 60 * 60 * 1000
}

public struct VanishSession: Codable, Equatable, Sendable {
    public let id: String
    let contactID: String
    let startedAt: Int64
    let duration: Int64

    public var deadline: Int64 { startedAt &+ duration }
}

struct VanishMark: Codable, Equatable {
    static let prefix = "STADE_VTG_V1:"

    let sessionID: String
    let deadline: Int64

    func wrap(_ inner: String) -> String {
        let header = sessionID + "|" + String(deadline)
        return LengthPrefixed.join(Self.prefix, header, inner)
    }

    static func unwrap(_ body: String) -> (mark: VanishMark, inner: String)? {
        guard let parts = LengthPrefixed.split(body, after: prefix) else { return nil }
        let header = String(decoding: parts.field, as: UTF16.self)
        guard let pipe = header.firstIndex(of: "|"), let deadline = Int64(header[header.index(after: pipe)...]) else { return nil }
        return (VanishMark(sessionID: String(header[..<pipe]), deadline: deadline), String(decoding: parts.rest, as: UTF16.self))
    }
}

enum ControlBody: Equatable {
    case reaction(target: String, adds: Bool, emoji: String)
    case vanishStart(id: String, startedAt: Int64, duration: Int64)
    case vanishCancel(id: String)

    private static let reactionPrefix = "STADE_RXN_V1:"
    private static let startPrefix = "STADE_VST_V1:"
    private static let cancelPrefix = "STADE_VCL_V1:"

    init?(_ body: String) {
        if let parts = LengthPrefixed.split(body, after: Self.reactionPrefix) {
            guard let action = parts.rest.first, action == 0x41 || action == 0x52, parts.rest.count > 1 else { return nil }
            self = .reaction(
                target: String(decoding: parts.field, as: UTF16.self), adds: action == 0x41,
                emoji: String(decoding: parts.rest.dropFirst(), as: UTF16.self)
            )
        } else if KotlinText.hasPrefix(body, Self.startPrefix) {
            let fields = String(decoding: body.utf16.dropFirst(Self.startPrefix.utf16.count), as: UTF16.self).components(separatedBy: ":")
            guard fields.count == 3, let startedAt = Int64(fields[1]), let duration = Int64(fields[2]) else { return nil }
            self = .vanishStart(id: fields[0], startedAt: startedAt, duration: duration)
        } else if KotlinText.hasPrefix(body, Self.cancelPrefix) {
            self = .vanishCancel(id: String(decoding: body.utf16.dropFirst(Self.cancelPrefix.utf16.count), as: UTF16.self))
        } else {
            return nil
        }
    }

    var encoded: String {
        switch self {
        case .reaction(let target, let adds, let emoji): LengthPrefixed.join(Self.reactionPrefix, target, (adds ? "A" : "R") + emoji)
        case .vanishStart(let id, let startedAt, let duration): Self.startPrefix + "\(id):\(startedAt):\(duration)"
        case .vanishCancel(let id): Self.cancelPrefix + id
        }
    }
}

enum LengthPrefixed {
    static func join(_ prefix: String, _ field: String, _ rest: String) -> String {
        prefix + String(field.utf16.count) + ":" + field + rest
    }

    static func split(_ body: String, after prefix: String) -> (field: ArraySlice<UInt16>, rest: ArraySlice<UInt16>)? {
        guard KotlinText.hasPrefix(body, prefix) else { return nil }
        let units = Array(body.utf16.dropFirst(prefix.utf16.count))
        guard let separator = units.firstIndex(of: 0x3a),
              let length = Int32(String(decoding: units[..<separator], as: UTF16.self)), length >= 0,
              Int(length) <= units.count - separator - 1
        else { return nil }
        let start = separator + 1, end = start + Int(length)
        return (units[start..<end], units[end...])
    }
}
