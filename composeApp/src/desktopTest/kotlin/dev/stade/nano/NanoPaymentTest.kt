package dev.stade.nano

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class NanoPaymentTest {

    private val address = "nano_3t6k35gi95xu6tergt6p69ck76ogmitsa8mnijtpxm9fkcm736xtoncuohr3"

    @Test
    fun aKnownAddressHasAValidChecksum() {
        assertTrue(isValidNanoAddress(address))
        assertTrue(isValidNanoAddress("xrb_" + address.removePrefix("nano_")))
    }

    @Test
    fun aMistypedAddressIsRejected() {
        assertFalse(isValidNanoAddress(address.dropLast(1) + "4"))
        assertFalse(isValidNanoAddress(address.replaceRange(10, 11, "7")))
        assertFalse(isValidNanoAddress(address.dropLast(1)))
        assertFalse(isValidNanoAddress(address.replace("nano_", "nanx_")))
    }

    @Test
    fun aPaymentUriIsParsedWithItsAmountInXno() {
        val payment = extractNanoPayment("please pay nano:$address?amount=1500000000000000000000000000000&label=Lunch thanks")
        assertEquals(address, payment?.address)
        assertEquals("1500000000000000000000000000000", payment?.amountRaw)
        assertEquals("1.5", payment?.amountXno)
        assertEquals("Lunch", payment?.label)
    }

    @Test
    fun punctuationAfterAUriKeepsTheAmount() {
        val amount = "1000000000000000000000000000000"
        for (end in listOf(".", ",", "!", "?", ")", "...", "\".")) {
            val payment = extractNanoPayment("Please send nano:$address?amount=$amount$end")
            assertEquals(amount, payment?.amountRaw, "amount after a URI ending in $end")
            assertEquals("1", payment?.amountXno)
        }
        val labelled = extractNanoPayment("(pay nano:$address?amount=$amount&label=Lunch).")
        assertEquals(amount, labelled?.amountRaw)
        assertEquals("Lunch", labelled?.label)
    }

    @Test
    fun aBareAddressIsFound() {
        val payment = extractNanoPayment("my address is $address.")
        assertEquals(address, payment?.address)
        assertNull(payment?.amountRaw)
        assertEquals("nano:$address", payment?.paymentUri)
    }

    @Test
    fun anAddressWithABadChecksumShowsNoCard() {
        assertNull(extractNanoPayment("send to ${address.dropLast(1)}4"))
        assertNull(extractNanoPayment("nano:${address.dropLast(1)}4?amount=1"))
    }

    @Test
    fun aNonNumericOrZeroAmountIsDropped() {
        assertNull(extractNanoPayment("nano:$address?amount=1.5")?.amountRaw)
        assertNull(extractNanoPayment("nano:$address?amount=000")?.amountRaw)
        assertNull(extractNanoPayment("nano:$address?amount=" + "9".repeat(40))?.amountRaw)
    }

    @Test
    fun rawIsShownAsXnoWithoutTrailingZeros() {
        assertEquals("0.000001", rawToXno("1000000000000000000000000"))
        assertEquals("12", rawToXno("12000000000000000000000000000000"))
        assertEquals("0.000000000000000000000000000001", rawToXno("1"))
    }

    @Test
    fun thePaymentUriRoundTrips() {
        val request = NanoPaymentRequest(address, amountRaw = "1000000000000000000000000000000", message = "rent & fees")
        val parsed = extractNanoPayment(request.paymentUri)
        assertEquals(request, parsed)
    }
}
