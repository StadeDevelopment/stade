import Foundation
import StadeKit

struct BackupFiles: Sendable {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stade-backup", isDirectory: true)

    func newFile(named name: String) throws -> URL {
        clear()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]
        )
        return folder.appendingPathComponent(name).appendingPathExtension(BackupFile.fileExtension)
    }

    func copy(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let target = try newFile(named: "restore")
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    func clear() { try? FileManager.default.removeItem(at: folder) }
}
