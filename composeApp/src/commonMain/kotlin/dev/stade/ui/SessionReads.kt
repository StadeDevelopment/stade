package dev.stade.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import dev.stade.AppContainer
import dev.stade.db.SessionValue

@Composable
fun <T> AppContainer.rememberSessionRead(key: Any?, read: AppContainer.() -> T): SessionValue<T>? =
    remember(this, key) { openSessionRead { read() } }

@Composable
fun <T> AppContainer.rememberSessionRead(first: Any?, second: Any?, read: AppContainer.() -> T): SessionValue<T>? =
    remember(this, first, second) { openSessionRead { read() } }
