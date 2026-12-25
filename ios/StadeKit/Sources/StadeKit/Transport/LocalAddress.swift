import Darwin
import Foundation

public struct LocalAddress: Equatable, Sendable {
    public static let defaultPort: UInt16 = 5901
    private static let scheme = "lan://"

    public let host: String
    public let port: UInt16

    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if rest.hasPrefix(Self.scheme) { rest.removeFirst(Self.scheme.count) }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first.map(String.init), Self.isLocal(host) else { return nil }
        var port = Self.defaultPort
        if parts.count == 2 {
            guard parts[1].allSatisfy(\.isASCII), let given = UInt16(parts[1]), given > 0 else { return nil }
            port = given
        }
        self.host = host
        self.port = port
    }

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var text: String { Self.scheme + shortText }
    public var shortText: String { "\(host):\(port)" }

    static func isLocal(_ host: String) -> Bool {
        var address = in_addr()
        guard host.split(separator: ".").count == 4, inet_pton(AF_INET, host, &address) == 1 else { return false }
        let value = UInt32(bigEndian: address.s_addr)
        let ranges: [(network: UInt32, bits: UInt32)] = [
            (0x0a00_0000, 8), (0xac10_0000, 12), (0xc0a8_0000, 16), (0xa9fe_0000, 16), (0x7f00_0000, 8)
        ]
        return ranges.contains { value >> (32 - $0.bits) == $0.network >> (32 - $0.bits) }
    }

    static func ownHosts() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var hosts = [String]()
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge"), entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST
            ) == 0 else { continue }
            let host = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if isLocal(host), !host.hasPrefix("169.254."), !hosts.contains(host) { hosts.append(host) }
        }
        return hosts
    }
}
