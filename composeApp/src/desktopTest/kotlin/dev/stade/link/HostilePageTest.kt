package dev.stade.link

import kotlin.concurrent.thread
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

class HostilePageTest {
    private val titleTag = Regex("""<title[^>]*>([^<]*)</title>""", RegexOption.IGNORE_CASE)
    private val ogTitle = Regex("""<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']*)["']""", RegexOption.IGNORE_CASE)
    private val ogDescription = Regex("""<meta[^>]+property=["']og:description["'][^>]+content=["']([^"']*)["']""", RegexOption.IGNORE_CASE)
    private val address = Regex("""(?:https?://|www\.)[^\s<>"]+""", RegexOption.IGNORE_CASE)

    private fun expectedPreview(html: String): LinkPreview? {
        val title = (ogTitle.find(html)?.groupValues?.get(1) ?: titleTag.find(html)?.groupValues?.get(1))?.trim()?.take(200)
        if (title.isNullOrEmpty()) return null
        return LinkPreview("u", title, ogDescription.find(html)?.groupValues?.get(1)?.trim()?.take(300) ?: "")
    }

    private fun expectedTrim(text: String, start: Int, index: Int): Boolean {
        val before = text.substring(start, index)
        return when (val c = text[index]) {
            ')' -> before.count { it == '(' } <= before.count { it == ')' }
            ']' -> before.count { it == '[' } <= before.count { it == ']' }
            else -> c in ".,;:!?’'\""
        }
    }

    private fun expectedLinks(text: String): List<LinkSpan> = address.findAll(text).mapNotNull { match ->
        val start = match.range.first
        var end = match.range.last + 1
        while (end > start && expectedTrim(text, start, end - 1)) end--
        val raw = text.substring(start, end)
        if (raw.length < 4) null
        else LinkSpan(start, end, if (raw.startsWith("www.", ignoreCase = true)) "https://$raw" else raw)
    }.toList()

    private fun <T : Any> quickly(name: String, work: () -> T?): T? {
        var result: Result<T?>? = null
        val worker = thread(isDaemon = true) { result = runCatching(work) }
        worker.join(8_000)
        return assertNotNull(result, "$name did not finish").getOrThrow()
    }

    private fun random(random: Random, parts: List<String>, limit: Int): String =
        (0 until random.nextInt(limit)).joinToString("") { parts[random.nextInt(parts.size)] }

    @Test
    fun hostilePagesAreReadQuickly() {
        val size = 512 * 1024
        val pages = listOf(
            "<title", "<title>", "<meta ", "<meta property=\"og:title\" ", "property=\"og:title\" ", "content=\"",
            "<meta property='og:description' content=", " content='x property='og:title'"
        ).flatMap { part -> listOf("", "<meta ", "<title>ok</title><meta ").map { it + part.repeat(size / part.length) } }
        pages.forEach { page -> quickly(page.take(40)) { parsePreview("u", page) } }
    }

    @Test
    fun hostileMessagesAreReadQuickly() {
        for (tail in listOf(")", "]", ")]", ").", "(", "()")) {
            val text = "https://a.example/" + tail.repeat(400_000 / tail.length)
            assertEquals(1, quickly(tail) { findLinks(text) }?.size)
        }
    }

    @Test
    fun ordinaryPagesGiveTheSamePreview() {
        val pages = listOf(
            "<html><head><title>Plain</title></head></html>",
            "<title data-x=1>\n Spaced \n</title>",
            "<TITLE>Loud</TITLE><META PROPERTY='og:title' CONTENT='Named'>",
            """<meta property="og:title" content="One"><meta property="og:description" content="Two words">""",
            """<meta content="Before" property="og:title"><title>Fallback</title>""",
            """<meta name="x" property="og:title" data-content="a" content="b" /><title>t</title>""",
            """<meta property="og:title" content="it's"><title>t</title>""",
            "<title>broken<b></title><title>second</title>",
            "<title>${"long ".repeat(100)}</title>",
            "<meta property=\"og:title\" content=\"over > the\nedge\">", ""
        )
        pages.forEach { assertEquals(expectedPreview(it), parsePreview("u", it), it) }
    }

    @Test
    fun randomPagesGiveTheSamePreview() {
        val random = Random(2710)
        val parts = listOf(
            "<title", "</title>", "<title>", "<meta", "<META ", ">", " ", "\n", "\"", "'", "=", "property=", "content=",
            "property=\"og:title\"", "PROPERTY='og:title'", "property=\"og:description\"", "content=\"", "content='one'",
            "content=\"two\"", "og:title", "og:description", "a", "ş", "<", "<t\u0131tle>", "og:de\u017Fcription", "og:t\u0130tle", "property='og:t\u0131tle'"
        )
        var previews = 0
        repeat(120_000) {
            val page = random(random, parts, 26)
            val expected = expectedPreview(page)
            if (expected != null) previews++
            assertEquals(expected, parsePreview("u", page), page)
        }
        assertEquals(true, previews > 1_000, "only $previews pages had a preview")
    }

    @Test
    fun randomMessagesGiveTheSameLinks() {
        val random = Random(2711)
        val parts = listOf("https://", "HTTP://", "www.", "a", "b.example", "(", ")", "[", "]", ".", ",", "!", "’", "'", "\"", " ", "/", "<", "ı", "🙂")
        repeat(60_000) {
            val text = random(random, parts, 24)
            assertEquals(expectedLinks(text), findLinks(text), text)
        }
    }
}
