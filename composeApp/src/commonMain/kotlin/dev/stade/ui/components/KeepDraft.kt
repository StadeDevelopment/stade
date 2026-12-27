package dev.stade.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import dev.stade.AppContainer
import dev.stade.message.DraftScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.withContext

@Composable
fun KeepDraft(container: AppContainer, scope: DraftScope, id: String, text: () -> String, restore: (String) -> Unit) {
    val draft = remember(container, scope, id) { container.drafts.open(scope, id, text) }
    LaunchedEffect(draft) {
        val saved = withContext(Dispatchers.Default) { draft.load() }
        if (saved.isNotEmpty() && text().isEmpty()) restore(saved)
        draft.loaded()
    }
    LaunchedEffect(draft) {
        snapshotFlow(text).collectLatest {
            delay(500)
            withContext(Dispatchers.Default) { draft.save() }
        }
    }
    DisposableEffect(draft) {
        onDispose { draft.close() }
    }
}
