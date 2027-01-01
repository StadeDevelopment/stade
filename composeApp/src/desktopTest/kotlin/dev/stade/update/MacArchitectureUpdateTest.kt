package dev.stade.update

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MacArchitectureUpdateTest {
    private fun asset(name: String) = UpdateAsset(name, "https://example.invalid/$name", 1024, null)

    private fun githubOrder(vararg names: String) = names.map(::asset).sortedBy { it.name.lowercase() }

    private fun selectedByRelease2701(assets: List<UpdateAsset>) =
        assets.firstOrNull { it.name.lowercase().endsWith(".dmg") && it.sizeBytes in 1..MAX_UPDATE_ASSET_BYTES }

    private val release = githubOrder(
        "Stade-Intel-27.1.0.dmg", "Stade-Intel-27.1.0.dmg.sig", "Stade-27.1.0.dmg", "Stade-27.1.0.dmg.sig",
        "Stade-27.1.0.exe", "Stade-27.1.0.apk", "stade_27.1.0-1_amd64.deb", "stade-27.1.0-1.x86_64.rpm"
    )

    @Test
    fun anIntelMacGetsTheIntelImageAndItsSignature() {
        for (assets in listOf(release, release.reversed())) {
            val installer = selectAsset(assets, InstallerKind.Dmg, isIntelMac("Mac OS X", "x86_64"))
            assertEquals("Stade-Intel-27.1.0.dmg", installer?.name)
            assertEquals("Stade-Intel-27.1.0.dmg.sig", signatureAssetFor(assets, installer!!)?.name)
        }
    }

    @Test
    fun anAppleSiliconMacKeepsItsImage() {
        for (assets in listOf(release, release.reversed())) {
            val installer = selectAsset(assets, InstallerKind.Dmg, isIntelMac("Mac OS X", "aarch64"))
            assertEquals("Stade-27.1.0.dmg", installer?.name)
        }
    }

    @Test
    fun aMissingArchitectureIsNeverReplacedByTheOther() {
        assertNull(selectAsset(githubOrder("Stade-27.1.0.dmg"), InstallerKind.Dmg, intelMac = true))
        assertNull(selectAsset(githubOrder("Stade-Intel-27.1.0.dmg"), InstallerKind.Dmg, intelMac = false))
    }

    @Test
    fun onlyIntelMacsAreRecognisedAsIntelMacs() {
        assertTrue(isIntelMac("Mac OS X", "x86_64"))
        assertTrue(isIntelMac("Mac OS X", "amd64"))
        assertFalse(isIntelMac("Mac OS X", "aarch64"))
        assertFalse(isIntelMac("Windows 11", "amd64"))
        assertFalse(isIntelMac("Linux", "amd64"))
    }

    @Test
    fun otherPlatformsIgnoreTheMacArchitecture() {
        assertEquals("Stade-27.1.0.exe", selectAsset(release, InstallerKind.Exe, intelMac = false)?.name)
        assertEquals("stade_27.1.0-1_amd64.deb", selectAsset(release, InstallerKind.Deb, intelMac = false)?.name)
    }

    @Test
    fun installedAppleSiliconReleasesKeepSelectingTheirOwnImage() {
        assertEquals("Stade-27.1.0.dmg", selectedByRelease2701(release)?.name)
    }

    @Test
    fun aSuffixedNameWouldHaveReachedInstalledAppleSiliconReleases() {
        val suffixed = githubOrder("Stade-27.1.0.dmg", "Stade-27.1.0-x64.dmg")
        assertEquals("Stade-27.1.0-x64.dmg", selectedByRelease2701(suffixed)?.name)
    }
}
