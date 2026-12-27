package dev.stade.message

import dev.stade.db.StadeDb
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull

private const val LOCK_SAVE_WAIT_MS = 500L

class OpenDrafts internal constructor(private val db: StadeDb) {
    private val guard = Any()
    private val open = mutableListOf<Draft>()
    private val sending = mutableListOf<Sending>()
    @Volatile private var discarded = false

    internal class Sending(val scope: DraftScope, val id: String, val text: String)

    inner class Draft internal constructor(
        private val scope: DraftScope,
        private val id: String,
        private val text: () -> String
    ) {
        @Volatile private var loaded = false

        fun load(): String = loadDraft(db, scope, id)

        fun loaded() {
            loaded = true
        }

        fun save() {
            saveTogether(listOf(this))
        }

        fun close() {
            save()
            synchronized(guard) { open.remove(this) }
        }

        internal fun write() {
            if (discarded) return
            val current = text().ifBlank { sendingText(scope, id) }
            if (loaded || current.isNotBlank()) saveDraft(db, scope, id, current)
        }
    }

    fun open(scope: DraftScope, id: String, text: () -> String): Draft =
        Draft(scope, id, text).also { synchronized(guard) { open += it } }

    internal fun sending(scope: DraftScope, id: String, text: String): Sending =
        Sending(scope, id, text).also { synchronized(guard) { sending += it } }

    internal fun settled(text: Sending) {
        synchronized(guard) { sending.remove(text) }
    }

    internal fun discard() {
        discarded = true
    }

    internal fun saveBeforeLock() {
        val drafts = synchronized(guard) { open.toList() }
        if (drafts.isEmpty() || discarded) return
        val saving = CoroutineScope(Dispatchers.IO).launch { saveTogether(drafts) }
        try {
            runBlocking { withTimeoutOrNull(LOCK_SAVE_WAIT_MS) { saving.join() } }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    private fun sendingText(scope: DraftScope, id: String): String = synchronized(guard) {
        sending.lastOrNull { it.scope == scope && it.id == id }?.text.orEmpty()
    }

    private fun saveTogether(drafts: List<Draft>) {
        runCatching {
            db.transaction {
                forgetDraft(db, DraftScope.DIRECT, "")
                drafts.forEach { it.write() }
            }
        }
    }
}
