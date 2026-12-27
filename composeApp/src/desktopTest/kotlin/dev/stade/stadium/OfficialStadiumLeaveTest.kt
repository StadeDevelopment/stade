package dev.stade.stadium

import dev.stade.AppContainer
import dev.stade.db.DriverFactory
import dev.stade.security.FileVault
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class OfficialStadiumLeaveTest {
    private val root: File = Files.createTempDirectory("stade-official").toFile()
    private val container = AppContainer(DriverFactory(), FileVault(root).apply { setup("123456") })
    private val owner = runBlocking { container.identities.create("synthetic-local") }
    private val official = container.stadiums.splitInviteLink(OfficialConfig.STADIUM_INVITE_CODE)!!
        .let { container.stadiums.parseStadiumData(it.second)!! }

    @AfterTest
    fun close() {
        runBlocking { container.close() }
        root.deleteRecursively()
    }

    private fun follow(id: String, creator: String): StadiumInfo {
        container.db.stadeDbQueries.insertStadium(id, owner.id, "Synthetic", creator, 0, "token", 1, 1)
        return container.stadiums.getStadium(id)!!
    }

    @Test
    fun leavingTheOfficialStadiumIsRemembered() = runBlocking {
        setOfficialStadiumChoice(container, true)
        val stadium = follow(official.stadiumId, OfficialConfig.creatorStadeId!!)
        assertTrue(stadium.isOfficial)
        container.stadiumChat.leave(owner, stadium)
        assertTrue(officialStadiumChoiceMade(container))
        assertFalse(officialStadiumOptedIn(container))
        joinOfficialStadiumIfNeeded(container, owner)
        assertEquals(null, container.stadiums.getPendingJoinForContact(stadium.creatorStadeId))
    }

    @Test
    fun leavingAnotherStadiumKeepsTheChoice() = runBlocking {
        setOfficialStadiumChoice(container, true)
        container.stadiumChat.leave(owner, follow("other", "synthetic-creator"))
        container.stadiumChat.leave(owner, follow("same-creator", OfficialConfig.creatorStadeId!!))
        assertTrue(officialStadiumOptedIn(container))
    }
}
