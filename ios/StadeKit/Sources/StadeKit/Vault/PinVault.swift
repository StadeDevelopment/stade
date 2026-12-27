import Foundation
import StadeCrypto
import StadeStorage

public enum PinPolicy {
    public static let minimumLength = 6
    public static let maximumLength = 16

    public static func accepts(_ pin: String) -> Bool {
        (minimumLength...maximumLength).contains(pin.utf8.count) && pin.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }
}

public enum VaultFailure: Error, Equatable, Sendable {
    case alreadyInitialized
    case invalidPin
    case unreadable
    case locked
    case pinsMustDiffer
}

public enum UnlockOutcome: Equatable, Sendable {
    case success
    case wrong
    case lockedOut(untilMillis: Int64)
    case duress
}

final class PinVault {
    private static let lockoutThreshold = 3

    enum Attempt {
        case success(SecretBytes)
        case wrong
        case lockedOut(Int64)
        case duress
    }

    static let fileName = "stade.vault"
    private static let version = 1
    private static let verifier = Data("STADE-VERIFY-01\0".utf8)
    private static let duressVerifier = Data("STADE-DURESS-01\0".utf8)
    private static let dataKeyLength = 32
    static let production = Argon2Parameters(memoryKib: 19_456, iterations: 2, parallelism: 1)

    private struct Stretching: Codable {
        var salt: Data
        var memoryKib: Int
        var iterations: Int
        var parallelism: Int

        var isAcceptable: Bool {
            salt.count == 16 && (8...(19_456 * 4)).contains(memoryKib) && (1...16).contains(iterations) && (1...8).contains(parallelism)
        }
    }

    private struct Duress: Codable {
        var stretching: Stretching
        var verifier: Data
    }

    private struct Metadata: Codable {
        var version: Int
        var stretching: Stretching
        var verifier: Data
        var wrappedKey: Data
        var failedAttempts = 0
        var lockedUntil: Int64 = 0
        var duress: Duress?
    }

    private let directory: ProtectedDirectory
    private let deviceSecret: any DeviceSecretStore
    private let parameters: Argon2Parameters
    private let now: @Sendable () -> Int64

    init(
        directory: ProtectedDirectory,
        deviceSecret: any DeviceSecretStore,
        parameters: Argon2Parameters,
        now: @escaping @Sendable () -> Int64
    ) {
        self.directory = directory
        self.deviceSecret = deviceSecret
        self.parameters = parameters
        self.now = now
    }

    private var file: URL { directory.file(Self.fileName) }

    var isInitialized: Bool { FileManager.default.fileExists(atPath: file.path) }
    var isReadable: Bool { (try? read()) != nil && ((try? deviceSecret.read()) ?? nil) != nil }
    var lockedUntil: Int64 { (try? read())?.lockedUntil ?? 0 }
    var hasDuressPin: Bool { (try? read())?.duress != nil }

    func prepare() throws -> SecretBytes {
        guard !isInitialized else { throw VaultFailure.alreadyInitialized }
        var secret = try CoreCrypto.randomBytes(Self.dataKeyLength)
        try deviceSecret.write(SecretBytes(consuming: &secret))
        var key = try CoreCrypto.randomBytes(Self.dataKeyLength)
        return SecretBytes(consuming: &key)
    }

    func commit(_ dataKey: SecretBytes, pin: String) throws {
        guard PinPolicy.accepts(pin) else { throw VaultFailure.invalidPin }
        let duress = isInitialized ? try read().duress : nil
        if let duress, try matches(pin, duress) { throw VaultFailure.pinsMustDiffer }
        try write(wrap(dataKey, pin: pin, keeping: duress))
    }

    func setDuressPin(_ pin: String) throws {
        guard PinPolicy.accepts(pin) else { throw VaultFailure.invalidPin }
        var metadata = try read()
        let own = try derive(pin, metadata.stretching)
        guard open(metadata.verifier, own, "verifier") == nil else { throw VaultFailure.pinsMustDiffer }
        let stretching = try freshStretching()
        metadata.duress = Duress(
            stretching: stretching, verifier: try seal(Self.duressVerifier, derive(pin, stretching), "duress-verifier")
        )
        try write(metadata)
    }

    func clearDuressPin() throws {
        var metadata = try read()
        metadata.duress = nil
        try write(metadata)
    }

    var attemptsBeforeLockout: Int { (try? read()).map { max(0, Self.lockoutThreshold - $0.failedAttempts) } ?? 0 }

    func attempt(_ pin: String, detectsDuress: Bool = false) throws -> Attempt {
        var metadata = try read()
        if detectsDuress {
            if let duress = metadata.duress {
                if try matches(pin, duress) { return .duress }
            } else { try derive(pin, metadata.stretching).erase() }
        }
        guard metadata.lockedUntil <= now() else { return .lockedOut(metadata.lockedUntil) }
        metadata.failedAttempts += 1
        metadata.lockedUntil = lockout(after: metadata.failedAttempts)
        try write(metadata)
        let key = try derive(pin, metadata.stretching)
        guard let proof = open(metadata.verifier, key, "verifier"), try proof.withData({ $0 == Self.verifier }) else {
            return metadata.lockedUntil > now() ? .lockedOut(metadata.lockedUntil) : .wrong
        }
        guard let dataKey = open(metadata.wrappedKey, key, "data-key"), dataKey.count == Self.dataKeyLength else {
            throw VaultFailure.unreadable
        }
        metadata.failedAttempts = 0
        metadata.lockedUntil = 0
        try write(metadata)
        return .success(dataKey)
    }

    func forgetFailures() {
        guard var metadata = try? read(), metadata.failedAttempts > 0 || metadata.lockedUntil > 0 else { return }
        metadata.failedAttempts = 0
        metadata.lockedUntil = 0
        try? write(metadata)
    }

    func destroy() -> Bool {
        let secretGone = (try? deviceSecret.delete()) != nil
        guard isInitialized else { return secretGone }
        _ = DurableFile.overwriteWithZeros(file)
        unlink(file.path)
        DurableFile.synchronizeDirectory(directory.url)
        return secretGone && !isInitialized
    }

    private func freshStretching() throws -> Stretching {
        Stretching(
            salt: try CoreCrypto.randomBytes(16), memoryKib: parameters.memoryKib,
            iterations: parameters.iterations, parallelism: parameters.parallelism
        )
    }

    private func wrap(_ dataKey: SecretBytes, pin: String, keeping duress: Duress?) throws -> Metadata {
        let stretching = try freshStretching()
        let key = try derive(pin, stretching)
        return Metadata(
            version: Self.version, stretching: stretching, verifier: try seal(Self.verifier, key, "verifier"),
            wrappedKey: try dataKey.withData { try seal($0, key, "data-key") }, duress: duress
        )
    }

    private func matches(_ pin: String, _ duress: Duress) throws -> Bool {
        guard let proof = open(duress.verifier, try derive(pin, duress.stretching), "duress-verifier") else { return false }
        return try proof.withData { $0 == Self.duressVerifier }
    }

    private func derive(_ pin: String, _ stretching: Stretching) throws -> SecretBytes {
        guard let secret = try deviceSecret.read() else { throw VaultFailure.unreadable }
        var characters = Data(pin.utf8)
        defer { characters.erase() }
        let stretched = try CoreCrypto.argon2id(
            password: characters, salt: stretching.salt,
            parameters: Argon2Parameters(
                memoryKib: stretching.memoryKib, iterations: stretching.iterations, parallelism: stretching.parallelism
            )
        )
        var key = try secret.withData { device in
            try stretched.withData {
                try CoreCrypto.hmacSHA256(
                    key: device, input: .concatenating(Data("dev.stade.vault.kek.ios.v1".utf8), stretching.salt, $0)
                )
            }
        }
        return SecretBytes(consuming: &key)
    }

    private func seal(_ value: Data, _ key: SecretBytes, _ purpose: String) throws -> Data {
        let nonce = try CoreCrypto.randomBytes(12)
        return try key.withData {
            nonce + (try CoreCrypto.sealChaCha20Poly1305(key: $0, nonce: nonce, plaintext: value, associatedData: label(purpose)))
        }
    }

    private func open(_ sealed: Data, _ key: SecretBytes, _ purpose: String) -> SecretBytes? {
        guard sealed.count > 12 else { return nil }
        let opened = try? key.withData {
            CoreCrypto.openChaCha20Poly1305(
                key: $0, nonce: sealed.slice(0, 12), ciphertext: sealed.from(12), associatedData: label(purpose)
            )
        }
        guard var opened = opened ?? nil else { return nil }
        return SecretBytes(consuming: &opened)
    }

    private func label(_ purpose: String) -> Data { Data(("stade.vault.ios.v1|" + purpose).utf8) }

    private func lockout(after attempts: Int) -> Int64 {
        let seconds: Int64 = switch attempts {
        case ..<Self.lockoutThreshold: 0
        case 3: 5
        case 4: 15
        case 5: 30
        case 6: 60
        case 7: 5 * 60
        case 8: 15 * 60
        case 9: 60 * 60
        default: 24 * 60 * 60
        }
        return seconds == 0 ? 0 : now() + seconds * 1000
    }

    private func read() throws -> Metadata {
        guard let contents = try? Data(contentsOf: file),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: contents), metadata.version == Self.version,
              metadata.stretching.isAcceptable, metadata.duress?.stretching.isAcceptable ?? true
        else { throw VaultFailure.unreadable }
        return metadata
    }

    private func write(_ metadata: Metadata) throws {
        let temporary = directory.file("." + Self.fileName + "." + UUID().uuidString)
        try DurableFile.replace(file, with: JSONEncoder().encode(metadata), temporary: temporary)
    }
}
