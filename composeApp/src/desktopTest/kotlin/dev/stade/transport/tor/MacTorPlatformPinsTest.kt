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
                "tor/tor" to "9dd37b9f85200941c73596a21849153a99a2988f90749a00abd4ee2200791da0",
                "tor/libevent-2.1.7.dylib" to "22b2ad04d27a77ddff3f798ffcbb20e3e448cc17dffeeec6094353ab693685fd",
                "tor/pluggable_transports/lyrebird" to "bd6ef852268703edda2b0993cb155a8bcec6386d90a6bbf3c4dece6915405204"
            ),
            pins.associate { it.relativePath to it.sha256 }
        )
        assertEquals(setOf(MacTorSigning.KEEP_EXISTING_SIGNATURE), pins.map { it.signing }.toSet())
    }

    @Test
    fun appleSiliconPinsAreUnchanged() {
        val pins = assertNotNull(MacTorPins.forBundle("macos-aarch64", "15.0.26"))
        assertEquals(
            mapOf(
                "tor/tor" to ("4dff5c07436c790db0f9ad1ad592db969afc4c638d5400d4d6b1e4ff5589ca46" to MacTorSigning.KEEP_EXISTING_SIGNATURE),
                "tor/libevent-2.1.7.dylib" to ("1f460c70961abd268efe33334b71804c895ae2f52df1a6b58bf63dea86332f54" to MacTorSigning.KEEP_EXISTING_SIGNATURE),
                "tor/pluggable_transports/lyrebird" to ("dcf82524074e593f4d993c4f3df35c4f2bdde2603eeec6e740746c573622bf42" to MacTorSigning.KEEP_EXISTING_SIGNATURE)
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
