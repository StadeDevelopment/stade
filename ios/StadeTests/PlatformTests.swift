import Foundation
import StadeSecurity
import StadeStorage
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Simulator Keychain and files", .serialized)
struct PlatformTests {
    @Test func theKeychainKeepsPurposesApart() throws {
        let first = KeychainStore(namespace: AppModel.keychain, purpose: "test-one")
        let second = KeychainStore(namespace: AppModel.keychain, purpose: "test-two")
        defer {
            try? first.delete(account: "a")
            try? second.delete(account: "a")
        }
        try first.write(Data([1, 2, 3]), account: "a", protection: .whileUnlocked)
        #expect(try first.read(account: "a") == Data([1, 2, 3]))
        #expect(try second.read(account: "a") == nil)
        try first.write(Data([4]), account: "a", protection: .whileUnlocked)
        #expect(try first.read(account: "a") == Data([4]))
        try first.delete(account: "a")
        #expect(try !first.contains(account: "a"))
    }

    @Test func anotherProductsAccessGroupIsRefused() {
        #expect(throws: KeychainFailure.invalidNamespace) {
            try KeychainNamespace(product: "dev.stade.stade.ios.dev", accessGroup: "ABCDE12345.dev.stade.beemio.ios.dev")
        }
        let group = Bundle.main.object(forInfoDictionaryKey: "StadeKeychainGroup") as? String
        #expect(group?.hasSuffix("dev.stade.stade.ios.dev") == true)
    }

    @Test func storedFilesAreExcludedFromBackup() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = try ProtectedDirectory(url: url)
        #expect(try directory.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let file = directory.file("a")
        try DurableFile.replace(file, with: Data([1]), temporary: directory.file(".a.tmp"))
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test func copiedSecretsStayLocalAndExpire() async throws {
        let pasteboard = UIPasteboard.general
        SensitivePasteboard.copy("synthetic", expiresAfter: 1)
        #expect(pasteboard.hasStrings)
        try await Task.sleep(for: .seconds(2))
        #expect(!pasteboard.hasStrings)
    }
}
