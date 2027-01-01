package dev.stade.security

import org.bouncycastle.crypto.generators.Argon2BytesGenerator
import org.bouncycastle.crypto.params.Argon2Parameters
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

fun interface VaultKeyBinding {
    fun bind(input: ByteArray, provision: Boolean): ByteArray
    fun wipe() = Unit
}

class FileVault(
    private val rootDir: File,
    private val keyBinding: VaultKeyBinding? = null,
    private val requireDeviceBindingForNewPins: Boolean = false
) : Vault {

    private val writeKdfKind: Int
        get() = if (keyBinding == null) KDF_ARGON2ID else KDF_DEVICE_BOUND

    private val metaFile: File = File(rootDir, "stade.vault")
    private val encryptedDb: File = File(rootDir, "stade.db.enc")
    private val plaintextDb: File = File(rootDir, "stade.db")
    private val sessionFile: File = File(rootDir, "stade.session")
    private val wipeMarker: File = File(rootDir, "stade.wiping")
    private val doomedMeta: File = File(rootDir, "stade.vault.erased")

    private val dbSidecarFiles: List<File>
        get() = DB_SIDECAR_SUFFIXES.map { File(rootDir, plaintextDb.name + it) }

    private val rng = SecureRandom()
    private val flushLock = Any()

    @Volatile private var unlocked: Boolean = false
    @Volatile private var dek: ByteArray? = null
    @Volatile private var cached: Meta? = null
    @Volatile private var duressMatchesMain: Boolean = false
    @Volatile private var duressPinRemoved: Boolean = false
    @Volatile private var wipeResumed: Boolean = false

    init {
        if (!rootDir.exists()) rootDir.mkdirs()
        restrictToOwner(rootDir, directory = true)
        if (wipeMarker.exists()) resumeWipe()
    }

    private data class Meta(
        val salt: ByteArray,
        val iterations: Int,
        val verifierNonce: ByteArray,
        val verifierCipher: ByteArray,
        val dekNonce: ByteArray,
        val dekCipher: ByteArray,
        var failedAttempts: Int,
        var lockoutUntilMillis: Long,
        var scrambleKeypad: Boolean,
        var sessionTimeoutSeconds: Int,
        var screenshotBlocking: Boolean = true,
        var hasDuress: Boolean = false,
        var duressSalt: ByteArray = ByteArray(SALT_LEN),
        var duressIterations: Int = 0,
        var duressVerifierNonce: ByteArray = ByteArray(NONCE_LEN),
        var duressVerifierCipher: ByteArray = ByteArray(VERIFIER_CT_LEN),
        val kdfKind: Int = KDF_PBKDF2,
        val kdfMemoryKib: Int = 0,
        val kdfParallelism: Int = 0,
        var duressKdfKind: Int = KDF_PBKDF2,
        var duressKdfMemoryKib: Int = 0,
        var duressKdfParallelism: Int = 0,
        var cleanShutdown: Boolean = false
    )

    override fun isInitialized(): Boolean = metaFile.exists() && metaFile.length() >= MIN_META_SIZE_LEGACY

    override fun isUnlocked(): Boolean = unlocked

    override fun metaPath(): String = metaFile.absolutePath

    override fun databasePath(): String = plaintextDb.absolutePath

    override fun databaseKey(): String? = dek?.let { toHex(it) }

    override fun hasLegacyEncryptedDatabase(): Boolean =
        encryptedDb.exists() && !plaintextDb.exists()

    private fun toHex(bytes: ByteArray): String {
        val out = StringBuilder(bytes.size * 2)
        bytes.forEach { b ->
            val v = b.toInt() and 0xff
            out.append("0123456789abcdef"[v ushr 4])
            out.append("0123456789abcdef"[v and 0x0f])
        }
        return out.toString()
    }

    override fun nowMillis(): Long = System.currentTimeMillis()

    override fun isPinProvisioningAvailable(): Boolean = !requireDeviceBindingForNewPins || keyBinding != null

    override fun setup(password: String) {
        check(isPinProvisioningAvailable()) { "Secure platform storage is unavailable" }
        require(password.isNotEmpty()) { "password" }
        wipeMarker.delete()
        if (!metaFile.exists() && plaintextDb.exists() && !isValidSqliteFile(plaintextDb)) discardPlaintextDb()
        val salt = ByteArray(SALT_LEN).also { rng.nextBytes(it) }
        val iters = ARGON_TIME_COST
        val kek = deriveWith(password, salt, writeKdfKind, iters, ARGON_MEMORY_KIB, ARGON_PARALLELISM, provision = true)
        val newDek = ByteArray(DEK_LEN).also { rng.nextBytes(it) }
        val verifierNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
        val dekNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
        val verifierCt = gcmEncrypt(kek, verifierNonce, VERIFIER_PLAIN)
        val dekCt = gcmEncrypt(kek, dekNonce, newDek)
        val meta = Meta(
            salt = salt,
            iterations = iters,
            verifierNonce = verifierNonce,
            verifierCipher = verifierCt,
            dekNonce = dekNonce,
            dekCipher = dekCt,
            failedAttempts = 0,
            lockoutUntilMillis = 0L,
            scrambleKeypad = false,
            sessionTimeoutSeconds = SessionTimeout.IMMEDIATE,
            kdfKind = writeKdfKind,
            kdfMemoryKib = ARGON_MEMORY_KIB,
            kdfParallelism = ARGON_PARALLELISM
        )
        writeMeta(meta)
        cached = meta
        dek = newDek
        unlocked = true
        if (plaintextDb.exists()) restrictToOwner(plaintextDb, directory = false)
        if (encryptedDb.exists()) runCatching { secureDelete(encryptedDb) }
        zero(kek)
    }

    override fun unlock(password: String): UnlockOutcome {
        if (!isInitialized()) return UnlockOutcome.NotInitialized
        val meta = readMeta() ?: return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultMetaUnreadable)
        val closedCleanly = meta.cleanShutdown
        val now = nowMillis()
        if (meta.lockoutUntilMillis > now) {
            return UnlockOutcome.LockedOut(meta.lockoutUntilMillis)
        }
        val kek = try {
            deriveWith(password, meta.salt, meta.kdfKind, meta.iterations, meta.kdfMemoryKib, meta.kdfParallelism)
        } catch (t: Throwable) {
            return UnlockOutcome.Error(t.message ?: dev.stade.ui.i18n.I18n.current.vaultKeyDerivationFailed)
        }
        val verifierOk = runCatching {
            val pt = gcmDecrypt(kek, meta.verifierNonce, meta.verifierCipher)
            java.security.MessageDigest.isEqual(pt, VERIFIER_PLAIN)
        }.getOrDefault(false)
        if (!verifierOk) {
            zero(kek)
            meta.failedAttempts += 1
            applyLockoutFor(meta)
            writeMeta(meta)
            cached = meta
            val remaining = (LOCKOUT_THRESHOLD - meta.failedAttempts).coerceAtLeast(0)
            return if (meta.lockoutUntilMillis > nowMillis()) {
                UnlockOutcome.LockedOut(meta.lockoutUntilMillis)
            } else {
                UnlockOutcome.Wrong(remaining)
            }
        }
        val decryptedDek = runCatching {
            gcmDecrypt(kek, meta.dekNonce, meta.dekCipher)
        }.getOrElse {
            zero(kek)
            return UnlockOutcome.Error(it.message ?: dev.stade.ui.i18n.I18n.current.vaultDekDecryptFailed)
        }
        zero(kek)
        meta.failedAttempts = 0
        meta.lockoutUntilMillis = 0L
        val needsKdfUpgrade = meta.kdfKind != writeKdfKind ||
            meta.kdfMemoryKib != ARGON_MEMORY_KIB ||
            meta.iterations != ARGON_TIME_COST ||
            meta.kdfParallelism != ARGON_PARALLELISM
        val finalMeta: Meta = if (needsKdfUpgrade) {
            runCatching {
                val newSalt = ByteArray(SALT_LEN).also { rng.nextBytes(it) }
                val newKek = deriveWith(password, newSalt, writeKdfKind, ARGON_TIME_COST, ARGON_MEMORY_KIB,
                    ARGON_PARALLELISM, provision = meta.kdfKind != KDF_DEVICE_BOUND && meta.duressKdfKind != KDF_DEVICE_BOUND)
                val newVerifierNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
                val newDekNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
                val newVerifierCt = gcmEncrypt(newKek, newVerifierNonce, VERIFIER_PLAIN)
                val newDekCt = gcmEncrypt(newKek, newDekNonce, decryptedDek)
                zero(newKek)
                meta.copy(
                    salt = newSalt,
                    iterations = ARGON_TIME_COST,
                    verifierNonce = newVerifierNonce,
                    verifierCipher = newVerifierCt,
                    dekNonce = newDekNonce,
                    dekCipher = newDekCt,
                    kdfKind = writeKdfKind,
                    kdfMemoryKib = ARGON_MEMORY_KIB,
                    kdfParallelism = ARGON_PARALLELISM
                )
            }.getOrElse {
                zero(decryptedDek)
                return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultKeyDerivationFailed)
            }
        } else meta
        finalMeta.cleanShutdown = false
        val dropDuress = duressMatchesMain && finalMeta.hasDuress
        if (dropDuress) finalMeta.dropDuress()
        try {
            writeMeta(finalMeta)
        } catch (_: Exception) {
            zero(decryptedDek)
            return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultKeyDerivationFailed)
        }
        cached = finalMeta
        duressMatchesMain = false
        if (dropDuress) duressPinRemoved = true
        if (encryptedDb.exists() && !plaintextDb.exists()) {
            zero(decryptedDek)
            return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultLegacyDatabase)
        }
        if (plaintextDb.exists() && isValidSqliteFile(plaintextDb)) {
            zero(decryptedDek)
            return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultLegacyDatabase)
        }
        if (plaintextDb.exists()) restrictToOwner(plaintextDb, directory = false)
        dek = decryptedDek
        unlocked = true
        syncSessionFile()
        return UnlockOutcome.Success
    }

    override fun verifyPassword(candidate: String): UnlockOutcome {
        if (!isInitialized()) return UnlockOutcome.NotInitialized
        val meta = readMeta() ?: return UnlockOutcome.Error(dev.stade.ui.i18n.I18n.current.vaultMetaUnreadable)
        if (meta.lockoutUntilMillis > nowMillis()) return UnlockOutcome.LockedOut(meta.lockoutUntilMillis)
        val kek = try {
            deriveWith(candidate, meta.salt, meta.kdfKind, meta.iterations, meta.kdfMemoryKib, meta.kdfParallelism)
        } catch (t: Throwable) {
            return UnlockOutcome.Error(t.message ?: dev.stade.ui.i18n.I18n.current.vaultKeyDerivationFailed)
        }
        val verifierOk = runCatching {
            val pt = gcmDecrypt(kek, meta.verifierNonce, meta.verifierCipher)
            java.security.MessageDigest.isEqual(pt, VERIFIER_PLAIN)
        }.getOrDefault(false)
        zero(kek)
        if (!verifierOk) {
            meta.failedAttempts += 1
            applyLockoutFor(meta)
            writeMeta(meta)
            cached = meta
            val remaining = (LOCKOUT_THRESHOLD - meta.failedAttempts).coerceAtLeast(0)
            return if (meta.lockoutUntilMillis > nowMillis()) {
                UnlockOutcome.LockedOut(meta.lockoutUntilMillis)
            } else {
                UnlockOutcome.Wrong(remaining)
            }
        }
        if (meta.failedAttempts != 0 || meta.lockoutUntilMillis != 0L) {
            meta.failedAttempts = 0
            meta.lockoutUntilMillis = 0L
            writeMeta(meta)
            cached = meta
        }
        return UnlockOutcome.Success
    }

    override fun tryAutoUnlock(): Boolean {
        if (unlocked) return true
        if (sessionFile.exists()) runCatching { secureDelete(sessionFile) }
        return false
    }

    override fun changePassword(currentPassword: String, newPassword: String): Boolean {
        if (!isPinProvisioningAvailable() || !isInitialized()) return false
        val meta = readMeta() ?: return false
        val kek = deriveWith(
            currentPassword, meta.salt, meta.kdfKind, meta.iterations, meta.kdfMemoryKib, meta.kdfParallelism
        )
        val verifierOk = runCatching {
            val pt = gcmDecrypt(kek, meta.verifierNonce, meta.verifierCipher)
            java.security.MessageDigest.isEqual(pt, VERIFIER_PLAIN)
        }.getOrDefault(false)
        if (!verifierOk) {
            zero(kek)
            return false
        }
        val currentDek = runCatching {
            gcmDecrypt(kek, meta.dekNonce, meta.dekCipher)
        }.getOrElse {
            zero(kek)
            return false
        }
        zero(kek)
        val leavesArmedPin = try {
            if (matchesDuress(meta, newPassword)) {
                zero(currentDek)
                return false
            }
            matchesDuress(meta, currentPassword)
        } catch (_: Exception) {
            zero(currentDek)
            return false
        }
        val newSalt = ByteArray(SALT_LEN).also { rng.nextBytes(it) }
        val newKek = try {
            deriveWith(newPassword, newSalt, writeKdfKind, ARGON_TIME_COST, ARGON_MEMORY_KIB,
                ARGON_PARALLELISM, provision = meta.kdfKind != KDF_DEVICE_BOUND && meta.duressKdfKind != KDF_DEVICE_BOUND)
        } catch (_: Exception) {
            zero(currentDek)
            return false
        }
        val newVerifierNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
        val newDekNonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
        val newVerifierCt = gcmEncrypt(newKek, newVerifierNonce, VERIFIER_PLAIN)
        val newDekCt = gcmEncrypt(newKek, newDekNonce, currentDek)
        zero(newKek)
        val updated = meta.copy(
            salt = newSalt,
            iterations = ARGON_TIME_COST,
            kdfKind = writeKdfKind,
            kdfMemoryKib = ARGON_MEMORY_KIB,
            kdfParallelism = ARGON_PARALLELISM,
            verifierNonce = newVerifierNonce,
            verifierCipher = newVerifierCt,
            dekNonce = newDekNonce,
            dekCipher = newDekCt,
            failedAttempts = 0,
            lockoutUntilMillis = 0L,
            cleanShutdown = false
        )
        if (leavesArmedPin) updated.dropDuress()
        writeMeta(updated)
        cached = updated
        duressMatchesMain = false
        if (leavesArmedPin) duressPinRemoved = true
        dek?.let(::zero)
        dek = currentDek
        unlocked = true
        return true
    }

    override fun hasDuressPin(): Boolean = (cached ?: readMeta())?.hasDuress ?: false

    override fun setDuressPin(pin: String) {
        check(isPinProvisioningAvailable()) { "Secure platform storage is unavailable" }
        require(pin.isNotEmpty()) { "pin" }
        val meta = readMeta() ?: return
        if (matchesMain(meta, pin)) throw DuressPinMatchesMainPinException()
        val salt = ByteArray(SALT_LEN).also { rng.nextBytes(it) }
        val kek = deriveWith(pin, salt, writeKdfKind, ARGON_TIME_COST, ARGON_MEMORY_KIB, ARGON_PARALLELISM,
            provision = meta.kdfKind != KDF_DEVICE_BOUND && meta.duressKdfKind != KDF_DEVICE_BOUND)
        val nonce = ByteArray(NONCE_LEN).also { rng.nextBytes(it) }
        val ct = gcmEncrypt(kek, nonce, DURESS_VERIFIER_PLAIN)
        zero(kek)
        meta.hasDuress = true
        meta.duressSalt = salt
        meta.duressIterations = ARGON_TIME_COST
        meta.duressKdfKind = writeKdfKind
        meta.duressKdfMemoryKib = ARGON_MEMORY_KIB
        meta.duressKdfParallelism = ARGON_PARALLELISM
        meta.duressVerifierNonce = nonce
        meta.duressVerifierCipher = ct
        writeMeta(meta)
        cached = meta
        duressMatchesMain = false
        duressPinRemoved = false
    }

    override fun isDuressPin(candidate: String): Boolean {
        val meta = cached ?: readMeta() ?: return false
        if (!meta.hasDuress) {
            runCatching { matchesMain(meta, candidate) }
            return false
        }
        if (!runCatching { matchesDuress(meta, candidate) }.getOrDefault(false)) return false
        if (!runCatching { matchesMain(meta, candidate) }.getOrDefault(false)) return true
        duressMatchesMain = true
        return false
    }

    override fun consumeRemovedDuressPin(): Boolean = duressPinRemoved.also { duressPinRemoved = false }

    private fun matchesMain(meta: Meta, candidate: String): Boolean = opens(
        deriveWith(candidate, meta.salt, meta.kdfKind, meta.iterations, meta.kdfMemoryKib, meta.kdfParallelism),
        meta.verifierNonce, meta.verifierCipher, VERIFIER_PLAIN
    )

    private fun matchesDuress(meta: Meta, candidate: String): Boolean = meta.hasDuress && opens(
        deriveWith(
            candidate, meta.duressSalt, meta.duressKdfKind,
            meta.duressIterations, meta.duressKdfMemoryKib, meta.duressKdfParallelism
        ),
        meta.duressVerifierNonce, meta.duressVerifierCipher, DURESS_VERIFIER_PLAIN
    )

    private fun opens(kek: ByteArray, nonce: ByteArray, cipher: ByteArray, expected: ByteArray): Boolean {
        val matches = runCatching {
            java.security.MessageDigest.isEqual(gcmDecrypt(kek, nonce, cipher), expected)
        }.getOrDefault(false)
        zero(kek)
        return matches
    }

    override fun clearDuressPin() {
        val meta = readMeta() ?: return
        meta.dropDuress()
        writeMeta(meta)
        cached = meta
        duressMatchesMain = false
    }

    private fun Meta.dropDuress() {
        hasDuress = false
        duressSalt = ByteArray(SALT_LEN)
        duressIterations = 0
        duressVerifierNonce = ByteArray(NONCE_LEN)
        duressVerifierCipher = ByteArray(VERIFIER_CT_LEN)
        duressKdfKind = KDF_PBKDF2
        duressKdfMemoryKib = 0
        duressKdfParallelism = 0
    }

    override fun <T> withFlushLock(block: () -> T): T = synchronized(flushLock) { block() }

    override fun flushAndKeep() {
        synchronized(flushLock) {
            if (plaintextDb.exists()) restrictToOwner(plaintextDb, directory = false)
        }
    }

    override fun clearSessionKeys() {
        synchronized(flushLock) {
            val current = dek
            if (current != null) {
                zero(current)
                dek = null
            }
            unlocked = false
        }
    }

    override fun flushAndClose() {
        synchronized(flushLock) {
            clearSessionKeys()
            deleteDbSidecars()
            markCleanShutdown()
        }
    }

    private fun markCleanShutdown() {
        val meta = cached ?: readMeta() ?: return
        if (meta.cleanShutdown) return
        meta.cleanShutdown = true
        runCatching { writeMeta(meta) }
        cached = meta
    }

    private fun discardPlaintextDb() {
        runCatching { if (plaintextDb.exists()) secureDelete(plaintextDb) }
        deleteDbSidecars()
    }

    private fun deleteDbSidecars() {
        dbSidecarFiles.forEach { f -> runCatching { if (f.exists()) secureDelete(f) } }
    }

    private fun restrictToOwner(target: File, directory: Boolean) {
        runCatching {
            val perms = java.nio.file.attribute.PosixFilePermissions.fromString(
                if (directory) "rwx------" else "rw-------"
            )
            java.nio.file.Files.setPosixFilePermissions(target.toPath(), perms)
        }
    }

    override fun wipeInterrupted(): Boolean = wipeResumed

    private fun metaFingerprint(): String? =
        if (!metaFile.exists()) null
        else toHex(java.security.MessageDigest.getInstance("SHA-256").digest(metaFile.readBytes()))

    private fun markWipeStarted() {
        val fingerprint = metaFingerprint() ?: return
        val draft = File(rootDir, wipeMarker.name + ".new")
        java.io.FileOutputStream(draft).use { out ->
            out.write(fingerprint.encodeToByteArray())
            out.fd.sync()
        }
        if (!draft.renameTo(wipeMarker)) {
            wipeMarker.delete()
            draft.renameTo(wipeMarker)
        }
    }

    private fun resumeWipe() {
        val current = runCatching { metaFingerprint() }.getOrDefault("")
        if (current != null && current != runCatching { wipeMarker.readText() }.getOrNull()) {
            wipeMarker.delete()
            return
        }
        wipeResumed = true
        eraseKeys()
        eraseData()
    }

    override fun destroyKeys() {
        runCatching { markWipeStarted() }
        eraseKeys()
    }

    private fun eraseKeys() {
        clearSessionKeys()
        cached = null
        duressMatchesMain = false
        duressPinRemoved = false
        runCatching { metaFile.renameTo(doomedMeta) }
        runCatching { if (metaFile.exists()) secureDelete(metaFile) }
        runCatching { if (doomedMeta.exists()) secureDelete(doomedMeta) }
        runCatching { keyBinding?.wipe() }
    }

    override fun wipe() {
        destroyKeys()
        eraseData()
        wipeMarker.delete()
        wipeResumed = false
    }

    private fun eraseData() {
        runCatching { if (plaintextDb.exists()) secureDelete(plaintextDb) }
        deleteDbSidecars()
        runCatching { if (encryptedDb.exists()) secureDelete(encryptedDb) }
        runCatching { if (sessionFile.exists()) secureDelete(sessionFile) }
        runCatching { clearTorIdentity() }
    }

    override fun isScrambleKeypadEnabled(): Boolean = (cached ?: readMeta())?.scrambleKeypad ?: false

    override fun setScrambleKeypadEnabled(enabled: Boolean) {
        val meta = readMeta() ?: return
        meta.scrambleKeypad = enabled
        writeMeta(meta)
        cached = meta
    }

    override fun sessionTimeoutSeconds(): Int =
        (cached ?: readMeta())?.sessionTimeoutSeconds ?: SessionTimeout.IMMEDIATE

    override fun setSessionTimeoutSeconds(value: Int) {
        val meta = readMeta() ?: return
        meta.sessionTimeoutSeconds = value
        writeMeta(meta)
        cached = meta
        syncSessionFile()
    }

    override fun isScreenshotBlockingEnabled(): Boolean =
        (cached ?: readMeta())?.screenshotBlocking ?: true

    override fun setScreenshotBlockingEnabled(enabled: Boolean) {
        val meta = readMeta() ?: return
        meta.screenshotBlocking = enabled
        writeMeta(meta)
        cached = meta
    }

    override fun failedAttempts(): Int = (cached ?: readMeta())?.failedAttempts ?: 0

    override fun lockoutUntilMillis(): Long = (cached ?: readMeta())?.lockoutUntilMillis ?: 0L

    private fun applyLockoutFor(meta: Meta) {
        val attempts = meta.failedAttempts
        val delaySeconds: Long = when {
            attempts < 3 -> 0L
            attempts == 3 -> 5L
            attempts == 4 -> 15L
            attempts == 5 -> 30L
            attempts == 6 -> 60L
            attempts == 7 -> 5L * 60L
            attempts == 8 -> 15L * 60L
            attempts == 9 -> 60L * 60L
            else -> 24L * 60L * 60L
        }
        meta.lockoutUntilMillis = if (delaySeconds <= 0L) 0L else nowMillis() + delaySeconds * 1000L
    }

    private fun deriveKey(password: String, salt: ByteArray, iterations: Int): ByteArray {
        val spec = PBEKeySpec(password.toCharArray(), salt, iterations, KEY_BITS)
        val factory = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
        val encoded = factory.generateSecret(spec).encoded
        spec.clearPassword()
        return encoded
    }

    private fun deriveArgon2(
        password: String,
        salt: ByteArray,
        iterations: Int,
        memoryKib: Int,
        parallelism: Int
    ): ByteArray {
        val params = Argon2Parameters.Builder(Argon2Parameters.ARGON2_id)
            .withVersion(Argon2Parameters.ARGON2_VERSION_13)
            .withSalt(salt)
            .withIterations(iterations)
            .withMemoryAsKB(memoryKib)
            .withParallelism(parallelism)
            .build()
        val generator = Argon2BytesGenerator().apply { init(params) }
        val out = ByteArray(KEY_BITS / 8)
        generator.generateBytes(password.toCharArray(), out)
        return out
    }

    private fun deriveWith(
        password: String,
        salt: ByteArray,
        kind: Int,
        iterations: Int,
        memoryKib: Int,
        parallelism: Int,
        provision: Boolean = false
    ): ByteArray = when (kind) {
        KDF_PBKDF2 -> deriveKey(password, salt, iterations.coerceIn(1, MAX_ACCEPTED_PBKDF2_ITERS))
        KDF_ARGON2ID, KDF_DEVICE_BOUND -> {
            val argon = deriveArgon2(
                password,
                salt,
                iterations.coerceIn(1, MAX_ACCEPTED_ARGON_TIME_COST),
                memoryKib.coerceIn(8, MAX_ACCEPTED_ARGON_MEMORY_KIB),
                parallelism.coerceIn(1, MAX_ACCEPTED_ARGON_PARALLELISM)
            )
            if (kind == KDF_ARGON2ID) {
                argon
            } else {
                val input = DEVICE_KEK_DOMAIN + salt + argon
                try {
                    val binding = checkNotNull(keyBinding) { "Device vault key unavailable" }
                    binding.bind(input, provision).also { require(it.size == KEY_BITS / 8) }
                } finally {
                    zero(argon)
                    zero(input)
                }
            }
        }
        else -> error("Unsupported vault derivation")
    }

    private fun gcmEncrypt(key: ByteArray, nonce: ByteArray, plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        return cipher.doFinal(plaintext)
    }

    private fun gcmDecrypt(key: ByteArray, nonce: ByteArray, ciphertext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        return cipher.doFinal(ciphertext)
    }



    override fun preparePortableBackup(pin: String): PortableVaultBackup? = synchronized(flushLock) {
        val source = metaFile.readBytes()
        val meta = checkNotNull(decodeMeta(source))
        if (meta.kdfKind != KDF_DEVICE_BOUND && meta.duressKdfKind != KDF_DEVICE_BOUND) return@synchronized null
        check(meta.duressKdfKind != KDF_DEVICE_BOUND) { "Remove the device-bound duress PIN before creating a portable backup" }
        val current = checkNotNull(dek)
        val bound = deriveWith(pin, meta.salt, meta.kdfKind, meta.iterations, meta.kdfMemoryKib, meta.kdfParallelism)
        try {
            val opened = gcmDecrypt(bound, meta.dekNonce, meta.dekCipher)
            try {
                check(java.security.MessageDigest.isEqual(current, opened))
            } finally {
                zero(opened)
            }
        } finally {
            zero(bound)
        }
        val salt = ByteArray(SALT_LEN).also(rng::nextBytes)
        val verifierNonce = ByteArray(NONCE_LEN).also(rng::nextBytes)
        val dekNonce = ByteArray(NONCE_LEN).also(rng::nextBytes)
        val portable = deriveArgon2(pin, salt, ARGON_TIME_COST, ARGON_MEMORY_KIB, ARGON_PARALLELISM)
        try {
            val metadata = encodeMeta(meta.copy(
                salt = salt, iterations = ARGON_TIME_COST,
                verifierNonce = verifierNonce, verifierCipher = gcmEncrypt(portable, verifierNonce, VERIFIER_PLAIN),
                dekNonce = dekNonce, dekCipher = gcmEncrypt(portable, dekNonce, current),
                kdfKind = KDF_ARGON2ID, kdfMemoryKib = ARGON_MEMORY_KIB, kdfParallelism = ARGON_PARALLELISM,
                failedAttempts = 0, lockoutUntilMillis = 0L, cleanShutdown = true
            ))
            PortableVaultBackup(metadata, java.security.MessageDigest.getInstance("SHA-256").digest(source))
        } finally {
            zero(portable)
        }
    }

    private fun readMeta(): Meta? {
        if (!metaFile.exists()) return null
        val bytes = runCatching { metaFile.readBytes() }.getOrNull() ?: return null
        return decodeMeta(bytes)
    }

    private fun decodeMeta(bytes: ByteArray): Meta? {
        if (bytes.size < MIN_META_SIZE_LEGACY) return null
        val buf = ByteBuffer.wrap(bytes)
        val magic = ByteArray(4).also { buf.get(it) }
        if (!magic.contentEquals(META_MAGIC)) return null
        val version = buf.get()
        if (version != META_VERSION_BOUND && version != META_VERSION && version != META_VERSION_LEGACY) return null
        if (version == META_VERSION_BOUND && bytes.size != FULL_META_SIZE) return null
        val salt = ByteArray(SALT_LEN).also { buf.get(it) }
        val iterations = buf.int
        val verifierNonce = ByteArray(NONCE_LEN).also { buf.get(it) }
        val verifierCipher = ByteArray(VERIFIER_CT_LEN).also { buf.get(it) }
        val dekNonce = ByteArray(NONCE_LEN).also { buf.get(it) }
        val dekCipher = ByteArray(DEK_CT_LEN).also { buf.get(it) }
        val failed = buf.int
        val lockoutUntil = buf.long
        val scramble = buf.get() != 0.toByte()
        val timeout = buf.int
        val screenshot = if (buf.hasRemaining()) buf.get() != 0.toByte() else true
        val hasDuress: Boolean
        val duressSalt: ByteArray
        val duressIterations: Int
        val duressVerifierNonce: ByteArray
        val duressVerifierCipher: ByteArray
        if (buf.remaining() >= DURESS_SUFFIX_LEN) {
            hasDuress = buf.get() != 0.toByte()
            duressSalt = ByteArray(SALT_LEN).also { buf.get(it) }
            duressIterations = buf.int
            duressVerifierNonce = ByteArray(NONCE_LEN).also { buf.get(it) }
            duressVerifierCipher = ByteArray(VERIFIER_CT_LEN).also { buf.get(it) }
        } else {
            hasDuress = false
            duressSalt = ByteArray(SALT_LEN)
            duressIterations = 0
            duressVerifierNonce = ByteArray(NONCE_LEN)
            duressVerifierCipher = ByteArray(VERIFIER_CT_LEN)
        }
        val kdfKind: Int
        val kdfMemoryKib: Int
        val kdfParallelism: Int
        val duressKdfKind: Int
        val duressKdfMemoryKib: Int
        val duressKdfParallelism: Int
        if (buf.remaining() >= KDF_SUFFIX_LEN) {
            kdfKind = buf.get().toInt()
            kdfMemoryKib = buf.int
            kdfParallelism = buf.int
            duressKdfKind = buf.get().toInt()
            duressKdfMemoryKib = buf.int
            duressKdfParallelism = buf.int
        } else {
            kdfKind = KDF_PBKDF2
            kdfMemoryKib = 0
            kdfParallelism = 0
            duressKdfKind = KDF_PBKDF2
            duressKdfMemoryKib = 0
            duressKdfParallelism = 0
        }
        val hasBinding = kdfKind == KDF_DEVICE_BOUND || duressKdfKind == KDF_DEVICE_BOUND
        if ((version == META_VERSION_BOUND) != hasBinding) return null
        val cleanShutdown = buf.remaining() >= STATE_SUFFIX_LEN && buf.get() != 0.toByte()
        return Meta(
            salt = salt,
            iterations = iterations,
            verifierNonce = verifierNonce,
            verifierCipher = verifierCipher,
            dekNonce = dekNonce,
            dekCipher = dekCipher,
            failedAttempts = failed,
            lockoutUntilMillis = lockoutUntil,
            scrambleKeypad = scramble,
            sessionTimeoutSeconds = timeout,
            screenshotBlocking = screenshot,
            hasDuress = hasDuress,
            duressSalt = duressSalt,
            duressIterations = duressIterations,
            duressVerifierNonce = duressVerifierNonce,
            duressVerifierCipher = duressVerifierCipher,
            kdfKind = kdfKind,
            kdfMemoryKib = kdfMemoryKib,
            kdfParallelism = kdfParallelism,
            duressKdfKind = duressKdfKind,
            duressKdfMemoryKib = duressKdfMemoryKib,
            duressKdfParallelism = duressKdfParallelism,
            cleanShutdown = cleanShutdown
        )
    }

    private fun encodeMeta(meta: Meta): ByteArray {
        val out = ByteArray(FULL_META_SIZE)
        val buf = ByteBuffer.wrap(out)
        buf.put(META_MAGIC)
        val hasBinding = meta.kdfKind == KDF_DEVICE_BOUND || meta.duressKdfKind == KDF_DEVICE_BOUND
        buf.put(if (hasBinding) META_VERSION_BOUND else META_VERSION)
        buf.put(meta.salt)
        buf.putInt(meta.iterations)
        buf.put(meta.verifierNonce)
        buf.put(meta.verifierCipher)
        buf.put(meta.dekNonce)
        buf.put(meta.dekCipher)
        buf.putInt(meta.failedAttempts)
        buf.putLong(meta.lockoutUntilMillis)
        buf.put(if (meta.scrambleKeypad) 1.toByte() else 0.toByte())
        buf.putInt(meta.sessionTimeoutSeconds)
        buf.put(if (meta.screenshotBlocking) 1.toByte() else 0.toByte())
        buf.put(if (meta.hasDuress) 1.toByte() else 0.toByte())
        buf.put(meta.duressSalt)
        buf.putInt(meta.duressIterations)
        buf.put(meta.duressVerifierNonce)
        buf.put(meta.duressVerifierCipher)
        buf.put(meta.kdfKind.toByte())
        buf.putInt(meta.kdfMemoryKib)
        buf.putInt(meta.kdfParallelism)
        buf.put(meta.duressKdfKind.toByte())
        buf.putInt(meta.duressKdfMemoryKib)
        buf.putInt(meta.duressKdfParallelism)
        buf.put(if (meta.cleanShutdown) 1.toByte() else 0.toByte())
        return out
    }

    @Synchronized
    private fun writeMeta(meta: Meta) {
        val out = encodeMeta(meta)
        val temp = Files.createTempFile(rootDir.toPath(), ".stade-vault-", ".tmp")
        try {
            RandomAccessFile(temp.toFile(), "rw").use { handle ->
                handle.write(out)
                handle.fd.sync()
            }
            Files.move(temp, metaFile.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temp)
        }
    }

    private fun zero(b: ByteArray) {
        for (i in b.indices) b[i] = 0
    }

    private fun syncSessionFile() {
        if (sessionFile.exists()) runCatching { secureDelete(sessionFile) }
    }

    private fun isValidSqliteFile(f: File): Boolean {
        val length = f.length()
        if (length < SQLITE_HEADER_LEN) return false
        return try {
            val header = ByteArray(SQLITE_HEADER_LEN)
            f.inputStream().use { input ->
                var read = 0
                while (read < header.size) {
                    val n = input.read(header, read, header.size - read)
                    if (n < 0) return false
                    read += n
                }
            }
            if (!header.copyOfRange(0, SQLITE_MAGIC.size).contentEquals(SQLITE_MAGIC)) return false
            val encoded = ((header[16].toInt() and 0xff) shl 8) or (header[17].toInt() and 0xff)
            val pageSize = if (encoded == 1) 65_536 else encoded
            if (pageSize < 512 || pageSize > 65_536) return false
            if (pageSize and (pageSize - 1) != 0) return false
            length % pageSize == 0L
        } catch (_: Throwable) {
            false
        }
    }

    private fun secureDelete(f: File) {
        if (!f.exists()) return
        var overwriteFailure: Throwable? = null
        try {
            if (f.length() > 0) {
                RandomAccessFile(f, "rw").use { raf ->
                    val len = raf.length()
                    val zeros = ByteArray(4096)
                    var remaining = len
                    raf.seek(0)
                    while (remaining > 0) {
                        val n = minOf(remaining, zeros.size.toLong()).toInt()
                        raf.write(zeros, 0, n)
                        remaining -= n
                    }
                    raf.fd.sync()
                }
            }
        } catch (error: Throwable) {
            overwriteFailure = error
        }
        if (!f.delete() && f.exists()) {
            throw java.io.IOException("Unable to remove ${f.absolutePath}", overwriteFailure)
        }
    }

    companion object {
        private val META_MAGIC = byteArrayOf('S'.code.toByte(), 'T'.code.toByte(), 'D'.code.toByte(), 'V'.code.toByte())
        private val DEVICE_KEK_DOMAIN = "dev.stade.vault.kek.android.v3".encodeToByteArray()
        private const val META_VERSION_BOUND: Byte = 0x03
        private const val META_VERSION: Byte = 0x02
        private const val META_VERSION_LEGACY: Byte = 0x01
        private val DB_MAGIC = byteArrayOf('S'.code.toByte(), 'T'.code.toByte(), 'D'.code.toByte(), 'D'.code.toByte())
        private const val DB_VERSION: Byte = 0x01
        private const val DB_HEADER_LEN: Int = 4 + 1 + 12
        private const val SALT_LEN = 16
        private const val NONCE_LEN = 12
        private const val DEK_LEN = 32
        private const val DEK_CT_LEN = DEK_LEN + 16
        private const val VERIFIER_CT_LEN = 16 + 16
        private const val KEY_BITS = 256
        private const val TAG_BITS = 128
        private const val KDF_ITERS = 210_000
        private const val KDF_PBKDF2 = 0
        private const val KDF_ARGON2ID = 1
        private const val KDF_DEVICE_BOUND = 2
        private const val ARGON_MEMORY_KIB = 19_456
        private const val ARGON_TIME_COST = 2
        private const val ARGON_PARALLELISM = 1
        private const val KDF_SUFFIX_LEN = (1 + 4 + 4) * 2
        private const val STATE_SUFFIX_LEN = 1
        private const val MAX_ACCEPTED_ARGON_TIME_COST = 16
        private const val MAX_ACCEPTED_ARGON_MEMORY_KIB = ARGON_MEMORY_KIB * 4
        private const val MAX_ACCEPTED_ARGON_PARALLELISM = 8
        private const val MAX_ACCEPTED_PBKDF2_ITERS = 2_000_000
        private val DB_SIDECAR_SUFFIXES = listOf("-wal", "-shm", "-journal")
        private const val SQLITE_HEADER_LEN = 100
        private val SQLITE_MAGIC = "SQLite format 3".encodeToByteArray() + byteArrayOf(0)
        private const val LOCKOUT_THRESHOLD = 5
        private const val DURESS_SUFFIX_LEN = 1 + SALT_LEN + 4 + NONCE_LEN + VERIFIER_CT_LEN
        private const val MIN_META_SIZE_PRE_DURESS =
            4 + 1 + SALT_LEN + 4 + NONCE_LEN + VERIFIER_CT_LEN + NONCE_LEN + DEK_CT_LEN + 4 + 8 + 1 + 4 + 1
        private const val MIN_META_SIZE = MIN_META_SIZE_PRE_DURESS + DURESS_SUFFIX_LEN
        private const val FULL_META_SIZE = MIN_META_SIZE + KDF_SUFFIX_LEN + STATE_SUFFIX_LEN
        private const val MIN_META_SIZE_LEGACY = MIN_META_SIZE_PRE_DURESS - 1
        private val VERIFIER_PLAIN = byteArrayOf(
            'S'.code.toByte(), 'T'.code.toByte(), 'A'.code.toByte(), 'D'.code.toByte(),
            'E'.code.toByte(), '-'.code.toByte(), 'V'.code.toByte(), 'E'.code.toByte(),
            'R'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte(), 'Y'.code.toByte(),
            '-'.code.toByte(), '0'.code.toByte(), '1'.code.toByte(), 0
        )
        private val DURESS_VERIFIER_PLAIN = byteArrayOf(
            'S'.code.toByte(), 'T'.code.toByte(), 'A'.code.toByte(), 'D'.code.toByte(),
            'E'.code.toByte(), '-'.code.toByte(), 'D'.code.toByte(), 'U'.code.toByte(),
            'R'.code.toByte(), 'E'.code.toByte(), 'S'.code.toByte(), 'S'.code.toByte(),
            '-'.code.toByte(), '0'.code.toByte(), '1'.code.toByte(), 0
        )
    }
}

