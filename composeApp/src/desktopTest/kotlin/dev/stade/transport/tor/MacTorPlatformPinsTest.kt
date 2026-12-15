package dev.stade.transport.tor

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class MacTorPlatformPinsTest {
    @Test
    fun intelMacsHaveVerifiedPinsForTheBundledRelease() {
        val pins = assertNotNull(MacTorPins.forBundle("macos-x86_64", "15.0.26"))
        assertEquals(
            mapOf(
                "tor/tor" to "e249a521aa5b0ff44a39c1dc4b5707ae8cb109d8a26c637b6acbbf6832bf2f14",
                "tor/libevent-2.1.7.dylib" to "38aea0316e01e1fc52a15941bf523c8bc018ca90655cfa90de568b4a86a82b4b",
                "tor/pluggable_transports/lyrebird" to "14b953cb65813857b1492d64ce48a4e981d7d5bff9bc67fa3a899c33daa20fcf"
            ),
            pins.associate { it.relativePath to it.sha256 }
        )
        assertEquals(setOf(MacTorSigning.ADHOC_SIGN_UNSIGNED), pins.map { it.signing }.toSet())
    }

    @Test
    fun appleSiliconPinsAreUnchanged() {
        val pins = assertNotNull(MacTorPins.forBundle("macos-aarch64", "15.0.26"))
        assertEquals(
            mapOf(
                "tor/tor" to ("7d5a89b6cec99aab47420040ad86dd5fd5174192e71b6c201b0b10170ba57ebb" to MacTorSigning.ADHOC_SIGN_UNSIGNED),
                "tor/libevent-2.1.7.dylib" to ("6dde3faf59255b7cf0cc20d0b3cdf78622266fbf13c534300b8884c76d89b739" to MacTorSigning.ADHOC_SIGN_UNSIGNED),
                "tor/pluggable_transports/lyrebird" to ("94f64abef19dc481f32e41f87ec5f999ad64f04e37ac779121533f1c5b42c9a1" to MacTorSigning.KEEP_EXISTING_SIGNATURE)
            ),
            pins.associate { it.relativePath to (it.sha256 to it.signing) }
        )
    }

    @Test
    fun otherReleasesAndPlatformsStayUnverified() {
        assertNull(MacTorPins.forBundle("macos-x86_64", "15.0.25"))
        assertNull(MacTorPins.forBundle("macos-aarch64", "15.0.27"))
        assertNull(MacTorPins.forBundle("macos-arm64e", "15.0.26"))
    }
}
