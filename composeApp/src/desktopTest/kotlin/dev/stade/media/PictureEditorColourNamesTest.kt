package dev.stade.media

import dev.stade.ui.i18n.AppStrings
import dev.stade.ui.i18n.ArabicStrings
import dev.stade.ui.i18n.EnglishStrings
import dev.stade.ui.i18n.KoreanStrings
import dev.stade.ui.i18n.PersianStrings
import dev.stade.ui.i18n.TurkishStrings
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class PictureEditorColourNamesTest {
    private val keys = listOf("colorRed", "colorYellow", "colorBlue", "colorGreen", "colorWhite", "colorBlack")
    private val languages = mapOf(
        "en" to EnglishStrings, "tr" to TurkishStrings, "ar" to ArabicStrings, "fa" to PersianStrings, "ko" to KoreanStrings
    )

    private fun AppStrings.named(key: String): String? = runCatching {
        javaClass.getMethod("get" + key.replaceFirstChar { it.uppercase() }).invoke(this) as String
    }.getOrNull()

    @Test
    fun everyLanguageNamesEveryColour() {
        languages.forEach { (language, strings) ->
            val names = keys.mapNotNull { strings.named(it) }.filter { it.isNotBlank() }
            assertEquals(keys.size, names.toSet().size, language)
            val table = File("../i18n/$language.json").readText()
            keys.forEach { key -> assertTrue("\"$key\": \"${strings.named(key)}\"" in table, "$language $key") }
        }
    }

    @Test
    fun theEditorSpeaksTheColourAndTheChoice() {
        val editor = File("src/commonMain/kotlin/dev/stade/media/MediaEditor.kt").readText()
        keys.forEach { assertTrue("AppStrings::$it" in editor, it) }
        val swatches = editor.substringAfter("swatches.forEach").substringBefore("undoAction")
        assertTrue("contentDescription = " in swatches)
        assertTrue("selected = " in swatches)
    }
}
