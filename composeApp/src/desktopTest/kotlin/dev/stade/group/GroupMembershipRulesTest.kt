package dev.stade.group

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.db.StadeDb
import dev.stade.identity.LocalIdentity
import dev.stade.sync.helloCrypto
import dev.stade.sync.helloPq
import dev.stade.sync.syntheticIdentity
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class GroupMembershipRulesTest {
    private class Shelf(val owner: LocalIdentity) {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
        val db = StadeDb(driver)
        var groups = GroupManager(db, helloCrypto, helloPq)

        fun reopen() {
            groups = GroupManager(db, helloCrypto, helloPq)
        }
    }

    private val creator = Shelf(syntheticIdentity("creator"))
    private val member = Shelf(syntheticIdentity("member"))
    private val guest = syntheticIdentity("guest")
    private val other = syntheticIdentity("other")

    @AfterTest
    fun close() {
        creator.driver.close()
        member.driver.close()
    }

    private fun entry(identity: LocalIdentity, nickname: String = identity.nickname) =
        GroupMemberEntry(identity.id, nickname, identity.publicSigningKey, identity.publicMlDsaKey)

    private fun created(name: String = "synthetic"): GroupInfo =
        creator.groups.createGroup(creator.owner.id, creator.owner.id, name).also {
            creator.groups.setMemberIdentity(it.id, entry(creator.owner))
        }

    private fun roster(groupId: String, vararg people: LocalIdentity): String = assertNotNull(
        creator.groups.encodeRoster(creator.owner, groupId, "synthetic", people.map(::entry))
    )

    private fun receive(body: String, from: LocalIdentity = creator.owner): RosterUpdate? =
        member.groups.handleRoster(member.owner.id, from.id, body)

    private fun await(group: GroupInfo) =
        member.groups.storePendingJoin(creator.owner.id, PendingJoinData(group.id, group.name, "synthetic-token"))

    private fun joinedByAll(): GroupInfo {
        val group = created()
        listOf(member.owner, guest).forEach { creator.groups.setMemberIdentity(group.id, entry(it)) }
        await(group)
        assertNotNull(receive(roster(group.id, creator.owner, member.owner, guest)))
        return group
    }

    private fun ask(groupId: String, token: String, who: LocalIdentity = guest): String? =
        creator.groups.handleJoinRequest(who.id, "$GRP_JOIN_PREFIX$groupId:$token")

    private fun currentToken(groupId: String): String = assertNotNull(creator.groups.getGroup(groupId)).inviteToken

    private fun creatorEpoch(groupId: String): Long = assertNotNull(creator.groups.getGroup(groupId)).membershipEpoch

    private fun memberEpoch(groupId: String): Long = assertNotNull(member.groups.getGroup(groupId)).membershipEpoch

    private fun kickEverywhere(groupId: String, copies: Int) {
        assertNotNull(creator.groups.kickMemberAsCreator(groupId, guest.id))
        repeat(copies) { member.groups.applyKick(groupId, creator.owner.id, guest.id, member.owner.id) }
    }

    @Test
    fun `an invitation from before a removal no longer opens the group`() {
        val group = joinedByAll()
        val before = currentToken(group.id)
        kickEverywhere(group.id, 1)
        assertNull(ask(group.id, before))
        assertFalse(creator.groups.isMember(group.id, guest.id))
        assertNotNull(ask(group.id, currentToken(group.id)))
        assertTrue(creator.groups.isMember(group.id, guest.id))
    }

    @Test
    fun `an old invitation is also closed to anyone it was passed to`() {
        val group = joinedByAll()
        val before = currentToken(group.id)
        kickEverywhere(group.id, 1)
        assertNull(ask(group.id, before, other))
        assertFalse(creator.groups.isMember(group.id, other.id))
    }

    @Test
    fun `only the creator hands out a member list`() {
        val group = joinedByAll()
        val changed = roster(group.id, creator.owner, member.owner, guest)
            .replace("\u0001creator\u0001", "\u0001renamed\u0001")
        assertTrue(changed.contains("renamed"))
        assertNull(receive(changed, from = guest))
        assertEquals("creator", member.groups.memberIdentity(group.id, creator.owner.id)?.nickname)
        assertNotNull(receive(roster(group.id, creator.owner, member.owner, guest)))
    }

    @Test
    fun `a delivery is counted only for people in the group`() {
        val group = created()
        creator.groups.setMemberIdentity(group.id, entry(member.owner))
        creator.groups.saveOutgoing("message", group.id, creator.owner.id, "synthetic", 1L)
        assertFalse(creator.groups.recordDelivery("message", guest.id))
        assertFalse(creator.groups.recordDelivery("message", creator.owner.id))
        assertTrue(creator.groups.recordDelivery("message", member.owner.id))
        assertEquals(1, creator.groups.deliveryCounts(group.id)["message"])
    }

    @Test
    fun `a removal seen twice does not lock out the next member list`() {
        val group = joinedByAll()
        kickEverywhere(group.id, 2)
        assertNotNull(receive(roster(group.id, creator.owner, member.owner)))
        assertFalse(member.groups.isMember(group.id, guest.id))
        assertEquals(creatorEpoch(group.id), memberEpoch(group.id))
    }

    @Test
    fun `the creator stays ahead of members that count every copy of a removal`() {
        val group = joinedByAll()
        val start = memberEpoch(group.id)
        val copies = creator.groups.getMembers(group.id).size - 1
        assertNotNull(creator.groups.kickMemberAsCreator(group.id, guest.id))
        assertTrue(creatorEpoch(group.id) >= start + copies)
    }

    @Test
    fun `a person invited again is seen by the other members`() {
        val group = joinedByAll()
        kickEverywhere(group.id, 1)
        assertNotNull(receive(roster(group.id, creator.owner, member.owner)))
        assertNotNull(ask(group.id, currentToken(group.id)))
        assertNotNull(receive(roster(group.id, creator.owner, member.owner, guest)))
        assertTrue(member.groups.isMember(group.id, guest.id))
        assertEquals(creatorEpoch(group.id), memberEpoch(group.id))
    }

    @Test
    fun `a member list that was overtaken by a newer one changes nothing`() {
        val group = created()
        assertNotNull(ask(group.id, currentToken(group.id), member.owner))
        val early = roster(group.id, creator.owner, member.owner)
        assertNotNull(ask(group.id, currentToken(group.id)))
        val late = roster(group.id, creator.owner, member.owner, guest)
        await(group)
        assertNotNull(receive(late))
        receive(early)
        assertTrue(member.groups.isMember(group.id, guest.id))
        assertEquals(emptySet(), setOf(guest.id) - member.groups.getMembers(group.id).toSet())
    }

    @Test
    fun `an overtaken list from an earlier release does not drop a member`() {
        val group = created()
        val early = roster(group.id, creator.owner, member.owner)
        val late = roster(group.id, creator.owner, member.owner, guest)
        await(group)
        assertNotNull(receive(late))
        receive(early)
        assertTrue(member.groups.isMember(group.id, guest.id))
        receive(late)
        assertTrue(member.groups.isMember(group.id, guest.id))
    }

    @Test
    fun `a list from before a removal stays rejected`() {
        val group = joinedByAll()
        val before = roster(group.id, creator.owner, member.owner, guest)
        kickEverywhere(group.id, 1)
        assertNull(receive(before))
        assertFalse(member.groups.isMember(group.id, guest.id))
    }

    @Test
    fun `a departure reaches members through the next list`() {
        val group = joinedByAll()
        assertNotNull(creator.groups.applyMemberLeft(group.id, guest.id))
        assertNotNull(receive(roster(group.id, creator.owner, member.owner)))
        assertFalse(member.groups.isMember(group.id, guest.id))
    }

    @Test
    fun `a member does not admit people on behalf of the creator`() {
        val group = joinedByAll()
        val token = assertNotNull(member.groups.getGroup(group.id)).inviteToken
        assertNull(member.groups.handleJoinRequest(other.id, "$GRP_JOIN_PREFIX${group.id}:$token"))
        assertFalse(member.groups.isMember(group.id, other.id))
    }

    @Test
    fun `two invitations from one creator are both remembered`() {
        val first = created("first")
        val second = created("second")
        await(first)
        await(second)
        member.reopen()
        assertNotNull(receive(roster(first.id, creator.owner, member.owner)))
        assertNotNull(member.groups.getGroup(first.id))
        member.reopen()
        assertNotNull(receive(roster(second.id, creator.owner, member.owner)))
        assertNotNull(member.groups.getGroup(second.id))
        assertNull(member.groups.getPendingJoinForContact(creator.owner.id))
    }

    @Test
    fun `groups from an earlier release get one new invitation and catch up with their members`() {
        val quiet = created("quiet")
        val group = joinedByAll()
        val queries = creator.db.stadeDbQueries
        queries.wipeKeyValue()
        queries.setGroupMembershipEpoch(2, group.id)
        member.db.stadeDbQueries.setGroupMembershipEpoch(4, group.id)
        val before = currentToken(group.id)
        val untouched = currentToken(quiet.id)
        creator.reopen()
        creator.groups.renewInvitesAfterRemovals(creator.owner.id)
        val after = currentToken(group.id)
        assertFalse(before == after)
        assertEquals(untouched, currentToken(quiet.id))
        assertNotNull(receive(roster(group.id, creator.owner, member.owner)))
        creator.groups.renewInvitesAfterRemovals(creator.owner.id)
        assertEquals(after, currentToken(group.id))
        val copy = assertNotNull(member.groups.getGroup(group.id))
        member.groups.renewInvitesAfterRemovals(member.owner.id)
        assertEquals(copy, member.groups.getGroup(group.id))
    }

    @Test
    fun `a list with an unreasonable epoch changes nothing`() {
        val group = joinedByAll()
        val before = memberEpoch(group.id)
        listOf(MAX_GROUP_EPOCH + 1, Long.MAX_VALUE).forEach { epoch ->
            creator.db.stadeDbQueries.setGroupMembershipEpoch(epoch, group.id)
            assertNull(receive(roster(group.id, creator.owner, member.owner)))
            assertEquals(before, memberEpoch(group.id))
            assertTrue(member.groups.isMember(group.id, guest.id))
        }
        creator.db.stadeDbQueries.setGroupMembershipEpoch(MAX_GROUP_EPOCH, group.id)
        assertNotNull(receive(roster(group.id, creator.owner, member.owner)))
        assertEquals(MAX_GROUP_EPOCH, memberEpoch(group.id))
    }

    @Test
    fun `an epoch never passes its limit`() {
        val group = joinedByAll()
        listOf(MAX_GROUP_EPOCH, Long.MAX_VALUE).forEach { epoch ->
            creator.db.stadeDbQueries.setGroupMembershipEpoch(epoch, group.id)
            member.db.stadeDbQueries.setGroupMembershipEpoch(epoch, group.id)
            creator.groups.setMemberIdentity(group.id, entry(guest))
            member.groups.setMemberIdentity(group.id, entry(guest))
            kickEverywhere(group.id, 1)
            assertEquals(MAX_GROUP_EPOCH, creatorEpoch(group.id))
            assertEquals(MAX_GROUP_EPOCH, memberEpoch(group.id))
        }
        creator.db.stadeDbQueries.wipeKeyValue()
        creator.groups.renewInvitesAfterRemovals(creator.owner.id)
        assertEquals(MAX_GROUP_EPOCH, creatorEpoch(group.id))
    }
}
