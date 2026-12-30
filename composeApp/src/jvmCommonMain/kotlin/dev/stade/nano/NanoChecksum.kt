package dev.stade.nano

import org.bouncycastle.crypto.digests.Blake2bDigest

internal actual fun nanoChecksum(publicKey: ByteArray): ByteArray {
    val digest = Blake2bDigest(40)
    digest.update(publicKey, 0, publicKey.size)
    return ByteArray(5).also { digest.doFinal(it, 0) }
}
