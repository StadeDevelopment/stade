package dev.stade.link

private const val QUOTES = "\"'"

internal class PageMarkup(private val page: String) {
    private val lastQuote = page.lastIndexOfAny(QUOTES.toCharArray())

    fun title(): String? {
        var start = find("<title", 0)
        while (start >= 0) {
            val tagEnd = page.indexOf('>', start)
            val textEnd = if (tagEnd < 0) -1 else page.indexOf('<', tagEnd)
            if (textEnd < 0) return null
            if (matches("</title>", textEnd)) return page.substring(tagEnd + 1, textEnd)
            start = find("<title", textEnd)
        }
        return null
    }

    fun meta(property: String): String? {
        var start = find("<meta", 0)
        while (start >= 0) {
            val body = start + "<meta".length
            val end = page.indexOf('>', body).let { if (it < 0) page.length else it }
            content(property, body, end)?.let { return it }
            start = find("<meta", end)
        }
        return null
    }

    private fun content(property: String, body: Int, end: Int): String? {
        var named = -1
        var found = -1
        var sign = page.indexOf('=', body)
        while (sign >= 0 && sign + 1 < end) {
            val quote = sign + 1
            if (page[quote] in QUOTES) {
                if (named < 0) {
                    val name = sign - "property".length
                    val closing = quote + 1 + property.length
                    if (name > body && closing < end && page[closing] in QUOTES &&
                        matches("property", name) && matches(property, quote + 1)
                    ) named = closing + 1
                } else if (sign - "content".length > named && quote < lastQuote && matches("content", sign - "content".length)) {
                    found = quote + 1
                }
            }
            sign = page.indexOf('=', sign + 1)
        }
        if (found < 0) return null
        return page.substring(found, page.indexOfAny(QUOTES.toCharArray(), found))
    }

    private fun find(tag: String, from: Int): Int {
        var at = page.indexOf('<', from)
        while (at >= 0 && !matches(tag, at)) at = page.indexOf('<', at + 1)
        return at
    }

    private fun matches(wanted: String, at: Int): Boolean =
        at + wanted.length <= page.length && wanted.indices.all { folded(page[at + it]) == wanted[it] }

    private fun folded(c: Char): Char = c.uppercaseChar().lowercaseChar()
}
