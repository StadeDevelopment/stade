package dev.stade.transport.tor

class TorLease {
    @Volatile var retired = false
        private set

    fun retire() {
        retired = true
    }
}

interface EmbeddedTorRuntime {
    suspend fun claim(lease: TorLease, localPort: Int, bridges: TorBridgeConfig): TorReady =
        ensureReady(localPort, bridges)
    suspend fun ensureReady(localPort: Int, bridges: TorBridgeConfig = TorBridgeConfig()): TorReady
    fun lockDeadline(): Long = 0L
    suspend fun release(lease: TorLease, deadline: Long?) = shutdown()
    suspend fun shutdown()
    suspend fun republishOnion(): Boolean
    fun isAlive(): Boolean
    suspend fun invalidate()
    suspend fun invalidateIfDead(): Boolean {
        if (isAlive()) return false
        invalidate()
        return true
    }
    val statusFlow: kotlinx.coroutines.flow.StateFlow<TorStatus>
}

data class TorReady(
    val socksHost: String,
    val socksPort: Int,
    val onionHostname: String?,
    val onionVirtualPort: Int,
    val onionLocalPort: Int,
    val onionPublished: Boolean = true
)

sealed interface TorStatus {
    data object Idle : TorStatus
    data class Bootstrapping(val percent: Int, val summary: String) : TorStatus
    data class Ready(val onion: String?, val published: Boolean = true) : TorStatus
    data class Failed(val reason: String) : TorStatus
}
