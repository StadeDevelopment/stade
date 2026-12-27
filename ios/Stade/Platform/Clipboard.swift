import UIKit
import UniformTypeIdentifiers

@MainActor
final class Clipboard {
    static let shared = Clipboard(.general)

    private let board: UIPasteboard
    private var ownChange: Int?

    init(_ board: UIPasteboard) { self.board = board }

    func copy(_ text: String, expiresAfter seconds: TimeInterval) {
        copy(text, type: UTType.utf8PlainText.identifier, expiresAfter: seconds)
    }

    func copy(_ value: Any, type: String, expiresAfter seconds: TimeInterval) {
        board.setItems([[type: value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(seconds)])
        ownChange = board.changeCount
    }

    func forget() {
        defer { ownChange = nil }
        guard let ownChange, board.changeCount == ownChange else { return }
        board.items = []
    }
}
