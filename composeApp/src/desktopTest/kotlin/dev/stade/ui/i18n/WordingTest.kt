package dev.stade.ui.i18n

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WordingTest {
    private fun texts(language: String) = File("src/commonMain/kotlin/dev/stade/ui/i18n/${language}Strings.kt").readLines()

    @Test
    fun turkishSpeaksInformally() {
        val formal = Regex(
            "(?<![\\\${(])\\bsiz(in|i|e|den|de)?\\b(?!:)|(ınız|iniz|unuz|ünüz)([aeıiuü]|[dt][ae]n?|l[ae]|[ıiuü]n)?(?![a-zçğıöşü])|" +
                "\\b(deneyin|bekleyin|seçin|girin|edin|kurun|tutun|getirin|yapıştırın|kaydırın|alın|kullanın|doğrulayın|belirleyin|ekleyin|isteyin)\\b|" +
                "(sınız|siniz|sunuz|sünüz)(?![a-zçğıöşü])",
            RegexOption.IGNORE_CASE
        )
        val several = listOf("stadeyFaqAddFriendsAnswer", "profileStatusDnd", "addContactTipBody", "deleteSelectedContactsBody")
        val found = texts("Turkish").filter { line -> formal.containsMatchIn(line) && several.none { it in line } }
        assertEquals(emptyList(), found)
    }

    @Test
    fun turkishCallsThePinByItsName() {
        val password = Regex("\\bşifre(m|n|ler|y|si|$|[^a-zçğıöşü])", RegexOption.IGNORE_CASE)
        val found = texts("Turkish").filter { password.containsMatchIn(it) && "Mesaj şifresi" !in it }
        assertEquals(emptyList(), found)
        assertFalse(texts("Turkish").any { "tehdit" in it.lowercase() || "acil durum" in it.lowercase() })
    }

    @Test
    fun theDuressPinErasesTheDataAndNotTheApp() {
        assertTrue("uygulama verilerini silen ayrı bir tehlike PIN'i" in TurkishStrings.stadeyFaqLockdownAnswer)
        assertTrue("erases the app's data" in EnglishStrings.stadeyFaqLockdownAnswer)
        assertTrue("يمحو بيانات التطبيق" in ArabicStrings.stadeyFaqLockdownAnswer)
        assertTrue("داده‌های برنامه را پاک می‌کند" in PersianStrings.stadeyFaqLockdownAnswer)
        assertTrue("앱 데이터를 모두 지우는" in KoreanStrings.stadeyFaqLockdownAnswer)
        assertFalse(texts("Persian").any { "از روی Tor" in it || "برون‌بری" in it })
    }
}
