package dev.stade.link

import dev.stade.AppContainer

data class LinkPreview(val url: String, val title: String, val description: String)

data class LinkSpan(val start: Int, val end: Int, val url: String)

private val URL_REGEX = Regex("""(?:https?://|www\.)[^\s<>"]+""", RegexOption.IGNORE_CASE)

private const val TRAILING_TRIM = ".,;:!?’'\""

fun extractFirstUrl(text: String): String? = findLinks(text).firstOrNull()?.url

fun findLinks(text: String): List<LinkSpan> {
    if (text.isEmpty()) return emptyList()
    val out = mutableListOf<LinkSpan>()
    for (match in URL_REGEX.findAll(text)) {
        val start = match.range.first
        val end = trimmedEnd(text, start, match.range.last + 1)
        if (end - start < 4) continue
        val raw = text.substring(start, end)
        val normalized = if (raw.startsWith("www.", ignoreCase = true)) "https://$raw" else raw
        out += LinkSpan(start, end, normalized)
    }
    return out
}

private fun trimmedEnd(text: String, start: Int, limit: Int): Int {
    var openRound = 0
    var openSquare = 0
    for (index in start until limit) when (text[index]) {
        '(' -> openRound++
        ')' -> openRound--
        '[' -> openSquare++
        ']' -> openSquare--
    }
    var end = limit
    while (end > start) {
        when (text[end - 1]) {
            ')' -> if (openRound < 0) openRound++ else return end
            ']' -> if (openSquare < 0) openSquare++ else return end
            !in TRAILING_TRIM -> return end
        }
        end--
    }
    return end
}

expect suspend fun fetchLinkPreview(url: String, container: AppContainer): LinkPreview?
