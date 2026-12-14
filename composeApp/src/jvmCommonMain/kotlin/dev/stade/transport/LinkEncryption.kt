package dev.stade.transport

import dev.stade.crypto.CryptoApi
import dev.stade.crypto.platformCrypto
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

private const val KX_MAGIC: Byte = 0xFE.toByte()
private const val KX_VERSION: Byte = 0x01
private const val KX_PUB_LEN = 32
private const val KX_FRAME_LEN = 2 + KX_PUB_LEN
private const val NEGOTIATE_TIMEOUT_MS = 10_000L
private val LINK_INFO = "stade-link-v1".encodeToByteArray()

internal class LinkEncryption(
    private val crypto: CryptoApi,
    private val sendKey: ByteArray,
    private val recvKey: ByteArray,
    private val binding: ByteArray = byteArrayOf()
) {
    private var sendCounter = 0L
    private var recvCounter = 0L

    fun seal(plaintext: ByteArray): ByteArray =
        crypto.aeadSeal(sendKey, nonce(sendCounter++), plaintext, ByteArray(0))

    fun open(ciphertext: ByteArray): ByteArray? =
        crypto.aeadOpen(recvKey, nonce(recvCounter++), ciphertext, ByteArray(0))

    fun channelBinding(): ByteArray = binding.copyOf()

    private fun nonce(counter: Long): ByteArray {
        val out = ByteArray(12)
        for (i in 0 until 8) {
            out[4 + i] = ((counter ushr (56 - 8 * i)) and 0xff).toByte()
        }
        return out
    }

    companion object {
        fun keyExchangeFrame(publicKey: ByteArray): ByteArray {
            val out = ByteArray(KX_FRAME_LEN)
            out[0] = KX_MAGIC
            out[1] = KX_VERSION
            publicKey.copyInto(out, 2)
            return out
        }

        fun peerKeyFrom(frame: ByteArray): ByteArray? {
            if (frame.size != KX_FRAME_LEN) return null
            if (frame[0] != KX_MAGIC || frame[1] != KX_VERSION) return null
            return frame.copyOfRange(2, KX_FRAME_LEN)
        }

        fun derive(
            crypto: CryptoApi,
            ownPublicKey: ByteArray,
            ownPrivateKey: ByteArray,
            peerPublicKey: ByteArray
        ): LinkEncryption? {
            val shared = runCatching {
                crypto.keyAgreement(ownPrivateKey, peerPublicKey)
            }.getOrNull() ?: return null
            try {
                val order = compareLex(ownPublicKey, peerPublicKey)
                if (order == 0 || shared.size != 32 || shared.all { it == 0.toByte() }) return null
                val ownIsLo = order < 0
                val salt = if (ownIsLo) ownPublicKey + peerPublicKey else peerPublicKey + ownPublicKey
                val keys = crypto.hkdf(shared, salt, LINK_INFO, 64)
                val binding = crypto.hkdf(shared, salt, LINK_INFO + ".channel-binding.v1".encodeToByteArray(), 32)
                try {
                    val lo = keys.copyOfRange(0, 32)
                    val hi = keys.copyOfRange(32, 64)
                    return if (ownIsLo) LinkEncryption(crypto, lo, hi, binding)
                    else LinkEncryption(crypto, hi, lo, binding)
                } finally {
                    keys.fill(0)
                }
            } finally {
                shared.fill(0)
            }
        }

        private fun compareLex(a: ByteArray, b: ByteArray): Int {
            val n = minOf(a.size, b.size)
            for (i in 0 until n) {
                val x = a[i].toInt() and 0xff
                val y = b[i].toInt() and 0xff
                if (x != y) return x - y
            }
            return a.size - b.size
        }
    }
}

internal class EncryptedLinkConnection(
    private val inner: Connection,
    private val crypto: CryptoApi = platformCrypto()
) : LinkBoundConnection {

    override val remoteAddress: String get() = inner.remoteAddress

    override val lastProgressAtMs: Long get() = inner.lastProgressAtMs
    override val inboundFrameStartedAtMs: Long get() = inner.inboundFrameStartedAtMs
    override val inboundFrameProgressAtMs: Long get() = inner.inboundFrameProgressAtMs

    private val negotiateLock = Mutex()
    private val sendLock = Mutex()
    private val receiveLock = Mutex()
    private var link: LinkEncryption? = null
    private var failed = false

    override suspend fun send(frame: ByteArray) = sendLock.withLock {
        val active = negotiate()
        inner.send(active.seal(frame))
    }

    override suspend fun receive(): ByteArray? = receiveLock.withLock {
        val active = negotiate()
        val raw = inner.receive() ?: return@withLock null
        active.open(raw)
    }

    override suspend fun authenticatedLinkBinding(): ByteArray = negotiate().channelBinding()

    override suspend fun close() = inner.close()

    private suspend fun negotiate(): LinkEncryption = negotiateLock.withLock {
        link?.let { return@withLock it }
        if (failed) throw LinkNegotiationFailed()
        try {
            val active = withTimeoutOrNull(NEGOTIATE_TIMEOUT_MS) {
                val ephemeral = crypto.generateAgreementKeyPair()
                try {
                    inner.send(LinkEncryption.keyExchangeFrame(ephemeral.publicKey))
                    val peerKey = inner.receive()?.let(LinkEncryption::peerKeyFrom)
                        ?: throw LinkNegotiationFailed()
                    LinkEncryption.derive(crypto, ephemeral.publicKey, ephemeral.privateKey, peerKey)
                } finally {
                    ephemeral.privateKey.fill(0)
                }
            } ?: throw LinkNegotiationFailed()
            link = active
            active
        } catch (failure: Throwable) {
            failed = true
            withContext(NonCancellable) { runCatching { inner.close() } }
            when (failure) {
                is CancellationException, is LinkNegotiationFailed -> throw failure
                else -> throw LinkNegotiationFailed(failure)
            }
        }
    }
}
