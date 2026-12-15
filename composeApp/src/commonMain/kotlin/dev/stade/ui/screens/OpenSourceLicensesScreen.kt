package dev.stade.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import dev.stade.licenses.OpenSourceComponent
import dev.stade.licenses.OpenSourceInventory
import dev.stade.licenses.OpenSourceLicenses
import dev.stade.ui.components.PlatformVerticalScrollbar
import dev.stade.ui.i18n.LocalStrings

private sealed interface LicenseInventoryState {
    data object Loading : LicenseInventoryState
    data object Unavailable : LicenseInventoryState
    data class Ready(val inventory: OpenSourceInventory) : LicenseInventoryState
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OpenSourceLicensesScreen(onBack: () -> Unit) {
    val strings = LocalStrings.current
    val listState = rememberLazyListState()
    var state by remember { mutableStateOf<LicenseInventoryState>(LicenseInventoryState.Loading) }
    val expanded = remember { mutableStateMapOf<String, Boolean>() }
    LaunchedEffect(Unit) {
        state = runCatching { OpenSourceLicenses.loadInventory() }
            .fold({ LicenseInventoryState.Ready(it) }, { LicenseInventoryState.Unavailable })
    }

    Scaffold(
        topBar = {
            TopAppBar(
                modifier = Modifier.background(MaterialTheme.colorScheme.primaryContainer),
                title = { Text(strings.openSourceLicenses) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = strings.back)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = Color.Transparent,
                    titleContentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                    navigationIconContentColor = MaterialTheme.colorScheme.onPrimaryContainer
                )
            )
        }
    ) { padding ->
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                state = listState,
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 32.dp)
            ) {
                when (val current = state) {
                    LicenseInventoryState.Loading -> item { LicenseNote(strings.loading) }
                    LicenseInventoryState.Unavailable -> item { LicenseNote(strings.openSourceLicensesUnavailable) }
                    is LicenseInventoryState.Ready -> {
                        item { LicenseNote(strings.openSourceLicensesIntro) }
                        items(current.inventory.entries, key = { it.coordinate }) { entry ->
                            val open = expanded[entry.coordinate] == true
                            LicenseRow(entry, open, onToggle = { expanded[entry.coordinate] = !open })
                        }
                    }
                }
            }
            PlatformVerticalScrollbar(
                state = listState,
                modifier = Modifier.align(Alignment.CenterEnd).fillMaxHeight()
            )
        }
    }
}

@Composable
private fun LicenseNote(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = 12.dp, vertical = 12.dp)
    )
}

@Composable
private fun LicenseRow(entry: OpenSourceComponent, open: Boolean, onToggle: () -> Unit) {
    val strings = LocalStrings.current
    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 2.dp)
            .clip(shape)
            .background(MaterialTheme.colorScheme.surfaceContainerHigh, shape)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clickable(onClick = onToggle)
                .semantics {
                    stateDescription = if (open) strings.openSourceLicensesExpanded else strings.openSourceLicensesCollapsed
                }
                .padding(horizontal = 16.dp, vertical = 14.dp)
        ) {
            Text(entry.name, style = MaterialTheme.typography.bodyLarge)
            Text(
                entry.license,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        if (open) {
            LicenseDetails(entry)
        }
    }
}

@Composable
private fun LicenseDetails(entry: OpenSourceComponent) {
    val strings = LocalStrings.current
    val texts = remember(entry.coordinate) { mutableStateMapOf<String, String?>() }
    LaunchedEffect(entry.coordinate) {
        entry.texts.forEach { digest ->
            texts[digest] = runCatching { OpenSourceLicenses.loadText(digest) }.getOrNull()
        }
    }
    SelectionContainer {
        Column(modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
            Text(entry.coordinate, style = MaterialTheme.typography.labelMedium)
            entry.attribution?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            entry.source?.let { Text("${strings.openSourceLicensesSource}: $it", style = MaterialTheme.typography.bodySmall) }
            entry.texts.forEach { digest ->
                Text(
                    text = strings.openSourceLicensesText,
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.padding(top = 12.dp).semantics { heading() }
                )
                Text(
                    text = texts[digest] ?: if (digest in texts) strings.openSourceLicensesUnavailable else strings.loading,
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}
