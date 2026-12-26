import StadeKit
import StadeUI
import SwiftUI

enum AvatarTone {
    static let pairs: [(UInt32, UInt32)] = [
        (0x1e6091, 0x61a5c2), (0x166b5c, 0x5bc0ab), (0x7a3e9d, 0xb695d8), (0x9c4221, 0xe3956a),
        (0x8e2a4a, 0xd66a8c), (0x1f4f8f, 0x6fa3dd), (0x4d6b1f, 0xa8c46c), (0x7a4d00, 0xd9a24e)
    ]

    static func index(name: String, key: Data) -> Int {
        let values = key.isEmpty ? name.utf16.map(Int32.init) : key.map { Int32(Int8(bitPattern: $0)) }
        return Int(values.reduce(Int32(0)) { ($0 &* 31 &+ $1) & 0x7fff_ffff }) % pairs.count
    }
}

struct Avatar: View {
    @Environment(\.stadePalette) private var palette
    @State private var photo: UIImage?
    let name: String
    let key: Data
    let size: CGFloat
    var picture: Data?
    var icon: StadeIcon?
    var tone: Int?
    var isOfficial = false

    var body: some View {
        let pair = AvatarTone.pairs[tone.map { abs($0 % AvatarTone.pairs.count) } ?? AvatarTone.index(name: name, key: key)]
        Circle()
            .fill(LinearGradient(
                colors: [TonePair(pair.0, pair.0).color, TonePair(pair.1, pair.1).color],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay { if isOfficial { Image(.officialStadium).resizable().scaledToFill() } else if let photo { Image(uiImage: photo).resizable().scaledToFill() } else { mark } }
            .clipShape(Circle())
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if isOfficial {
                    Icon(.verified, size: size * 0.3)
                        .foregroundStyle(TonePair(0x3897f0, 0x3897f0).color)
                        .padding(size * 0.03)
                        .background(palette.surface.color, in: Circle())
                }
            }
            .task(id: picture) { await decode() }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var mark: some View {
        if let icon {
            Icon(icon, size: size * 0.55).foregroundStyle(.white)
        } else {
            Text(name.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() } ?? "?")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private func decode() async {
        guard let picture else { return photo = nil }
        let edge = Int(size * 3)
        let decoded = await Task.detached { MessageImage.decoded(picture, maximumEdge: edge).map { UIImage(cgImage: $0) } }.value
        if !Task.isCancelled { photo = decoded }
    }
}

enum Presence {
    case unknown
    case offline
    case online

    init(isConnected: Bool, wasConnected: Bool) {
        self = isConnected ? .online : wasConnected ? .offline : .unknown
    }
}

struct PresenceDot: View {
    @Environment(\.stadePalette) private var palette
    let presence: Presence
    let size: CGFloat
    let ring: Color

    var body: some View {
        if presence != .unknown {
            Circle()
                .fill(presence == .online ? palette.online : palette.offline)
                .padding(2)
                .background(ring, in: Circle())
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

extension ChatSummary {
    var presence: Presence { Presence(isConnected: isConnected, wasConnected: hasSession) }
}

struct VerifiedMark: View {
    @Environment(\.stadePalette) private var palette
    let size: CGFloat

    var body: some View {
        Icon(.verified, size: size).foregroundStyle(palette.primary.color).accessibilityHidden(true)
    }
}
