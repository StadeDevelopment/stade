package dev.stade.transport

import dev.stade.transport.tor.TorPortRole

object LoopbackTestPorts {
    const val HOST = "127.0.0.1"
    const val CONNECTABLE = 47311
    const val BIND_ONLY = 47312

    fun tor(role: TorPortRole): Int = when (role) {
        TorPortRole.CONTROL -> CONNECTABLE
        TorPortRole.SOCKS, TorPortRole.ONION_TARGET -> BIND_ONLY
    }
}
