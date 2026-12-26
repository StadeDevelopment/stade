import Foundation

public struct PlatformSettings: Codable, Equatable, Sendable {
    public var radarIntroSuppressed = false
    public var radarInvisible = false
    public var notificationsEnabled = true
    public var notificationsHideContent = true
    public var conversationShortcuts = true
    public var mutedChats = Set<String>()
    public var typingSignal = true
    public var transportsLocked = false
    public var torEnabled = true
    public var stadeyVisible = true

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) throws {
            value = try values.decodeIfPresent(Value.self, forKey: key) ?? value
        }
        try read(.radarIntroSuppressed, into: &radarIntroSuppressed)
        try read(.radarInvisible, into: &radarInvisible)
        try read(.notificationsEnabled, into: &notificationsEnabled)
        try read(.notificationsHideContent, into: &notificationsHideContent)
        try read(.conversationShortcuts, into: &conversationShortcuts)
        try read(.mutedChats, into: &mutedChats)
        try read(.typingSignal, into: &typingSignal)
        try read(.transportsLocked, into: &transportsLocked)
        try read(.torEnabled, into: &torEnabled)
        try read(.stadeyVisible, into: &stadeyVisible)
    }
}

public enum ChatKey {
    public static func contact(_ stadeID: String) -> String { stadeID }
    public static func group(_ id: String) -> String { "grp_" + id }
    public static func stadium(_ id: String) -> String { "std_" + id }
}

public enum KeypadOrder {
    public static let standard = (1...9).map(String.init) + ["0"]

    public static func digits(scrambled: Bool) -> [String] { scrambled ? standard.shuffled() : standard }
}
