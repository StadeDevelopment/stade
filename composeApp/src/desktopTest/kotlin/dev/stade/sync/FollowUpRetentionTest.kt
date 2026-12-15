package dev.stade.sync

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.contact.ContactManager
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.group.GroupManager
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals

class FollowUpRetentionTest {
    private val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
    private val db = StadeDb(driver)
    private val contacts = ContactManager(db, platformCrypto())
    private val groups = GroupManager(db, platformCrypto(), platformPq())

    @AfterTest
    fun close() = driver.close()

    private fun record(id: String, source: String, target: String, groupId: String?, envelope: String = "env-$id") {
        driver.execute(
            null,
            "INSERT INTO PendingFollowUp(id, ownerId, kind, sourceContactId, envelopeId, targetContactId, groupId, messageId, " +
                "timestamp, body, createdAt) VALUES (?, 'owner', 'relay', ?, ?, ?, ?, ?, 1, x'73796e746865746963', 1)",
            6
        ) {
            bindString(0, id)
            bindString(1, source)
            bindString(2, envelope)
            bindString(3, target)
            bindString(4, groupId)
            bindString(5, "out-$id")
        }
    }

    private fun remaining(): List<String> =
        driver.executeQuery(null, "SELECT id FROM PendingFollowUp ORDER BY id", { cursor ->
            val ids = mutableListOf<String>()
            while (cursor.next().value) ids += cursor.getString(0)!!
            QueryResult.Value(ids.toList())
        }, 0).value

    @Test
    fun purgingAContactDropsWorkFromAndToIt() {
        record("a", "peer", "other", null)
        record("b", "other", "peer", null)
        record("c", "other", "third", null)
        contacts.purge("peer")
        assertEquals(listOf("c"), remaining())
    }

    @Test
    fun hidingOrDeletingAContactDropsItsWork() {
        record("a", "peer", "other", null)
        record("b", "third", "gone", null)
        record("c", "other", "third", null)
        contacts.removeFromView("peer")
        contacts.delete("gone")
        assertEquals(listOf("c"), remaining())
    }

    @Test
    fun deletingOrLeavingAGroupDropsItsWork() {
        val first = groups.createGroup("owner", "owner", "first")
        val second = groups.createGroup("owner", "owner", "second")
        record("a", "peer", "other", first.id)
        record("b", "peer", "other", second.id)
        record("c", "peer", "other", null)
        groups.deleteGroup(first.id)
        groups.leaveGroupLocally(second.id)
        assertEquals(listOf("c"), remaining())
    }

    @Test
    fun removingAMemberDropsOnlyTheirGroupWork() {
        val group = groups.createGroup("owner", "owner", "synthetic")
        groups.addMember(group.id, "peer")
        groups.addMember(group.id, "other")
        groups.addMember(group.id, "third")
        record("a", "other", "peer", group.id)
        record("b", "peer", "other", group.id)
        record("c", "peer", "third", group.id)
        record("d", "third", "peer", null)
        groups.removeMember(group.id, "peer")
        groups.kickMemberAsCreator(group.id, "third")
        assertEquals(listOf("b", "d"), remaining())
    }

    @Test
    fun deletingGroupMessagesDropsTheirRelays() {
        val group = groups.createGroup("owner", "owner", "synthetic")
        record("a", "peer", "other", group.id, envelope = "gm-1")
        record("b", "peer", "third", group.id, envelope = "gm-1")
        record("c", "peer", "other", group.id, envelope = "gm-2")
        groups.deleteGroupMessages(listOf("gm-1"))
        assertEquals(listOf("c"), remaining())
    }
}
