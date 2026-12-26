package dev.stade.monero

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

class MoneroPaymentTextTest {
    private val address = "4" + "A".repeat(94)

    @Test
    fun textOutsideAsciiIsPercentEncoded() {
        val uri = MoneroPaymentRequest(address, "1.5", "çay ödemesi", "Şükrü").paymentUri
        assertEquals(
            "monero:$address?tx_amount=1.5&recipient_name=%C5%9E%C3%BCkr%C3%BC&tx_description=%C3%A7ay%20%C3%B6demesi", uri
        )
    }

    @Test
    fun everyTextSurvivesTheRoundTrip() {
        for (text in listOf("plain-text_1.~", "çay & kahve = 100%", "سلام", "안녕", "🎉 party", "a+b", "ªµº")) {
            val sent = MoneroPaymentRequest(address, null, text, text)
            assertEquals(sent, assertNotNull(extractMoneroPayment(sent.paymentUri)), text)
        }
    }

    @Test
    fun unencodedTextFromAnotherWalletIsRead() {
        val read = assertNotNull(extractMoneroPayment("monero:$address?tx_description=çay🎉%zz+x&recipient_name=%2"))
        assertEquals("çay🎉%zz x", read.description)
        assertEquals("%2", read.recipientName)
    }

    @Test
    fun aSignIsNotAHexDigit() {
        assertEquals("%+1", assertNotNull(extractMoneroPayment("monero:$address?tx_description=%%2B1")).description)
        assertEquals("% 1", assertNotNull(extractMoneroPayment("monero:$address?tx_description=%+1")).description)
    }
}
