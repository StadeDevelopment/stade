import AVFoundation
import Foundation

public enum MediaFiles {
    private final class Exports: @unchecked Sendable {
        private let lock = NSLock()
        private var running = [UUID: AVAssetExportSession]()
        private var generation = 0

        var current: Int { lock.withLock { generation } }

        func add(_ session: AVAssetExportSession, from generation: Int) -> UUID? {
            lock.withLock {
                guard generation == self.generation else { return nil }
                let id = UUID()
                running[id] = session
                return id
            }
        }

        func remove(_ id: UUID) { lock.withLock { running[id] = nil } }

        func cancel() {
            let stopped = lock.withLock {
                generation += 1
                defer { running = [:] }
                return Array(running.values)
            }
            for session in stopped { session.cancelExport() }
        }
    }

    private static let exports = Exports()
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stade-media", isDirectory: true)
    static var generation: Int { exports.current }

    public static func newFile(extension name: String) throws -> URL {
        var attributes = [FileAttributeKey: Any]()
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(name)
    }

    public static func clear() {
        exports.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    static func run(_ session: AVAssetExportSession, from generation: Int) async throws {
        guard let id = exports.add(session, from: generation) else { throw CancellationError() }
        await session.export()
        exports.remove(id)
        guard generation == exports.current else { throw CancellationError() }
    }
}
