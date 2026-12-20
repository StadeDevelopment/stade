package dev.stade

import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.file.Files

const val MAX_INVITE_FILE_BYTES = 128 * 1024
const val INVITE_FILE_EXTENSION = "stadeid"
private const val INVITE_PREFIX = "STADE2-"

fun isInviteFilePath(path: String): Boolean =
    path.isNotBlank() && path.substringAfterLast('.', "").equals(INVITE_FILE_EXTENSION, ignoreCase = true)

fun readInviteFile(path: String): String? = runCatching {
    if (!isInviteFilePath(path)) return null
    val file = File(path).toPath()
    if (!Files.isRegularFile(file)) return null
    if (Files.size(file) > MAX_INVITE_FILE_BYTES) return null
    val bytes = Files.newInputStream(file).use { it.readNBytes(MAX_INVITE_FILE_BYTES + 1) }
    if (bytes.size > MAX_INVITE_FILE_BYTES) return null
    val decoded = Charsets.UTF_8.newDecoder()
        .onMalformedInput(CodingErrorAction.REPORT)
        .onUnmappableCharacter(CodingErrorAction.REPORT)
        .decode(ByteBuffer.wrap(bytes))
        .toString()
        .removePrefix("\uFEFF")
        .trim()
    validInviteText(decoded)
}.getOrNull()

fun validInviteText(text: String): String? {
    val trimmed = text.trim()
    if (!trimmed.startsWith(INVITE_PREFIX) || trimmed.length <= INVITE_PREFIX.length) return null
    if (trimmed.any { it.isWhitespace() || it.isISOControl() }) return null
    return trimmed
}

fun inviteFromArgs(args: Array<String>): String? =
    args.asSequence().filter { isInviteFilePath(it) }.mapNotNull { readInviteFile(it) }.firstOrNull()
