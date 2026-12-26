package dev.stade.chat

import dev.stade.db.StadeDb
import dev.stade.message.DraftScope
import dev.stade.message.clearDraft

fun StadeDb.forgetChat(contactId: String) {
    stadeDbQueries.deleteReactionsForContact(contactId)
    stadeDbQueries.deleteVanishSessionsForContact(contactId)
    clearDraft(this, DraftScope.DIRECT, contactId)
    ChatWallpapers(this).set(contactId, null)
    PinnedMessages(this).unpinAll(contactId)
    val ownerId = stadeDbQueries.selectContact(contactId).executeAsOneOrNull()?.ownerId ?: return
    PinnedChats(this).setPinned(ownerId, contactId, false)
    ArchivedChats(this).setArchived(ownerId, contactId, false)
    StarredMessages(this).unstarChat(ownerId, StarScope.DIRECT, contactId)
}
