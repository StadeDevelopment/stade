package dev.stade.transport.tor

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Paths
import kotlin.system.exitProcess

class SyntheticReversibleProtection : OnionKeyProtection {
    override fun seal(plaintext: ByteArray) = plaintext.reversedArray().map { (it.toInt() xor 0x5a).toByte() }.toByteArray()
    override fun open(record: ByteArray) = record.map { (it.toInt() xor 0x5a).toByte() }.toByteArray().reversedArray()
}

object OnionKeyCreatorProcess {
    const val ALREADY_EXISTS = 3

    @JvmStatic
    fun main(args: Array<String>) {
        val (path, publication, key, startAt) = args
        val wait = startAt.toLong() - System.currentTimeMillis()
        if (wait > 0) Thread.sleep(wait)
        val code = try {
            OnionKeyFile(Paths.get(path), SyntheticReversibleProtection(), OnionKeyPublication.valueOf(publication)).create(key)
            0
        } catch (_: FileAlreadyExistsException) {
            ALREADY_EXISTS
        } catch (error: Throwable) {
            System.err.println(error.javaClass.name)
            1
        }
        exitProcess(code)
    }
}
