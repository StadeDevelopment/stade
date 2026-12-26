import StadeKit
import StadeUI
import SwiftUI

private struct ChatStringsKey: EnvironmentKey {
    static let defaultValue = ChatStrings(.english)
}

extension EnvironmentValues {
    var chatStrings: ChatStrings {
        get { self[ChatStringsKey.self] }
        set { self[ChatStringsKey.self] = newValue }
    }
}

enum ChatClock {
    private static func parts(_ time: Int64) -> DateComponents {
        Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(time) / 1000)
        )
    }

    private static func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }

    static func scheduled(_ time: Int64) -> String {
        let at = parts(time)
        let year = at.year == Calendar.current.component(.year, from: .now) ? "" : "." + two((at.year ?? 0) % 100)
        return "\(two(at.day)).\(two(at.month))\(year) \(two(at.hour)):\(two(at.minute))"
    }

    static func exact(_ time: Int64) -> String {
        let at = parts(time)
        return "\(at.year ?? 0)-\(two(at.month))-\(two(at.day))  \(two(at.hour)):\(two(at.minute)):\(two(at.second))"
    }
}

struct ChatIconButton: View {
    let symbol: String
    let title: String
    var size: CGFloat = 18
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(title)
    }
}
