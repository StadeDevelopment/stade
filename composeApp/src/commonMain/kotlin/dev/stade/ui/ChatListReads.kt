package dev.stade.ui

import dev.stade.AppContainer
import dev.stade.contact.Contact
import dev.stade.group.GroupInfo
import dev.stade.group.GroupMessage
import dev.stade.identity.LocalIdentity
import dev.stade.message.Message
import dev.stade.stadium.StadiumInfo
import dev.stade.stadium.StadiumMessage
import dev.stade.ui.i18n.AppStrings

fun AppContainer.chatListContacts(ownerId: String): List<Contact> = sessionRead(emptyList()) { contacts.contacts(ownerId) }

fun AppContainer.chatListGroups(ownerId: String): List<GroupInfo> = sessionRead(emptyList()) { groups.allGroups(ownerId) }

fun AppContainer.chatListStadiums(ownerId: String): List<StadiumInfo> = sessionRead(emptyList()) { stadiums.allStadiums(ownerId) }

fun AppContainer.chatListPinned(ownerId: String): Map<String, Long> = sessionRead(emptyMap()) { pinnedChats.pinned(ownerId) }

fun AppContainer.chatListArchived(ownerId: String): Set<String> = sessionRead(emptySet()) { archivedChats.archived(ownerId) }

fun AppContainer.chatListAutoUnarchive(): Boolean = sessionRead(false) { archivedChats.autoUnarchiveOnMessage() }

fun AppContainer.contactLastMessages(contactList: List<Contact>): List<Message?> =
    sessionRead(contactList.map { null }) { contactList.map { messages.lastMessage(it.id) } }.ifEmpty { listOf(null) }

fun AppContainer.groupLastMessages(groupList: List<GroupInfo>): List<GroupMessage?> =
    sessionRead(groupList.map { null }) { groupList.map { groups.lastMessage(it.id) } }.ifEmpty { listOf(null) }

fun AppContainer.stadiumLastMessages(stadiumList: List<StadiumInfo>): List<StadiumMessage?> =
    sessionRead(stadiumList.map { null }) { stadiumList.map { stadiums.lastMessage(it.id) } }.ifEmpty { listOf(null) }

fun AppContainer.contactRowLastMessage(contactId: String): Message? = sessionRead(null) { messages.lastMessage(contactId) }

fun AppContainer.contactRowUnread(contactId: String): Long = sessionRead(0L) { messages.unreadCount(contactId) }

fun AppContainer.groupRowLastMessage(groupId: String): GroupMessage? = sessionRead(null) { groups.lastMessage(groupId) }

fun AppContainer.groupRowUnread(groupId: String): Long = sessionRead(0L) { groups.unreadCount(groupId) }

fun AppContainer.groupRowPreview(
    groupId: String,
    message: GroupMessage?,
    owner: LocalIdentity,
    strings: AppStrings
): String? = sessionRead(null) { groupChatPreview(groupId, message, owner, strings) }
