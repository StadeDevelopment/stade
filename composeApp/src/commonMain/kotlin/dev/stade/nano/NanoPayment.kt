package dev.stade.nano

import dev.stade.monero.decodeUriComponent
import dev.stade.monero.encodeUriComponent

private const val NANO_ALPHABET = "13456789abcdefghijkmnopqrstuwxyz"
private const val NANO_BODY = "[13][13456789abcdefghijkmnopqrstuwxyz]{59}"
private const val RAW_DECIMALS = 30
private val NANO_URI_REGEX = Regex("""nano:((?:nano|xrb)_$NANO_BODY)(\?\S*)?""", RegexOption.IGNORE_CASE)
private val NANO_ADDRESS_REGEX = Regex("""(?<![A-Za-z0-9_])(?:nano|xrb)_$NANO_BODY(?![A-Za-z0-9_])""")
private val RAW_AMOUNT_REGEX = Regex("""[0-9]{1,39}""")
private val TRAILING_PUNCTUATION = charArrayOf('.', ',', ';', ':', '!', '?', ')', ']', '}', '\'', '"')

internal expect fun nanoChecksum(publicKey: ByteArray): ByteArray

data class NanoPaymentRequest(
    val address: String,
    val amountRaw: String? = null,
    val label: String? = null,
    val message: String? = null
) {
    val amountXno: String?
        get() = amountRaw?.let(::rawToXno)

    val paymentUri: String
        get() {
            val params = buildList {
                if (!amountRaw.isNullOrBlank()) add("amount=$amountRaw")
                if (!label.isNullOrBlank()) add("label=${encodeUriComponent(label)}")
                if (!message.isNullOrBlank()) add("message=${encodeUriComponent(message)}")
            }
            return if (params.isEmpty()) "nano:$address" else "nano:$address?${params.joinToString("&")}"
        }
}

fun extractNanoPayment(text: String): NanoPaymentRequest? {
    for (uriMatch in NANO_URI_REGEX.findAll(text)) {
        val address = uriMatch.groupValues[1].lowercase()
        if (!isValidNanoAddress(address)) continue
        // A URI at the end of a sentence carries its punctuation ("...?amount=1000."), which is not part of it
        val query = uriMatch.groupValues.getOrNull(2).orEmpty().removePrefix("?").trimEnd(*TRAILING_PUNCTUATION)
        val params = query.split("&").filter { it.isNotBlank() }.associate { pair ->
            val idx = pair.indexOf('=')
            if (idx < 0) pair to "" else pair.substring(0, idx) to decodeUriComponent(pair.substring(idx + 1))
        }
        return NanoPaymentRequest(
            address = address,
            amountRaw = params["amount"]?.takeIf { RAW_AMOUNT_REGEX.matches(it) && it.trimStart('0').isNotEmpty() },
            label = params["label"]?.takeIf { it.isNotBlank() },
            message = params["message"]?.takeIf { it.isNotBlank() }
        )
    }
    val address = NANO_ADDRESS_REGEX.findAll(text).map { it.value }.firstOrNull(::isValidNanoAddress) ?: return null
    return NanoPaymentRequest(address = address)
}

fun isValidNanoAddress(address: String): Boolean {
    val body = when {
        address.startsWith("nano_") -> address.substring(5)
        address.startsWith("xrb_") -> address.substring(4)
        else -> return false
    }
    if (body.length != 60 || body.any { it !in NANO_ALPHABET }) return false
    val publicKey = base32ToBytes(body.substring(0, 52), skipBits = 4) ?: return false
    val checksum = base32ToBytes(body.substring(52), skipBits = 0) ?: return false
    return nanoChecksum(publicKey).reversedArray().contentEquals(checksum)
}

fun rawToXno(raw: String): String {
    val digits = raw.trimStart('0').ifEmpty { "0" }.padStart(RAW_DECIMALS + 1, '0')
    val whole = digits.dropLast(RAW_DECIMALS)
    val fraction = digits.takeLast(RAW_DECIMALS).trimEnd('0')
    return if (fraction.isEmpty()) whole else "$whole.$fraction"
}

private fun base32ToBytes(chars: String, skipBits: Int): ByteArray? {
    val totalBits = chars.length * 5 - skipBits
    if (totalBits % 8 != 0) return null
    val out = ByteArray(totalBits / 8)
    var bit = -skipBits
    for (c in chars) {
        val value = NANO_ALPHABET.indexOf(c)
        if (value < 0) return null
        for (shift in 4 downTo 0) {
            val set = ((value shr shift) and 1) == 1
            if (bit >= 0 && set) out[bit / 8] = (out[bit / 8].toInt() or (0x80 ushr (bit % 8))).toByte()
            if (bit < 0 && set) return null
            bit++
        }
    }
    return out
}
