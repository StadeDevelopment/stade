package dev.stade.message

import kotlinx.datetime.Clock

internal fun receivedTimestamp(sent: Long): Long =
    sent.coerceIn(0L, Clock.System.now().toEpochMilliseconds().coerceAtLeast(0L))
