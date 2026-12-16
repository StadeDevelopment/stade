package dev.stade.security

import java.io.File
import kotlin.system.exitProcess

object FakeSecretTool {
    @JvmStatic
    fun main(args: Array<String>) {
        val store = File(args[0])
        if (File(store, "unavailable").exists()) exitProcess(1)
        val command = args.getOrNull(1) ?: exitProcess(2)
        val attributes = args.drop(2).let { if (command == "store") it.drop(1) else it }
        val name = attributes.joinToString("") { "${it}_" }.map { if (it.isLetterOrDigit() && it.code < 128 || it in "._-") it else '_' }.joinToString("")
        val record = File(store, name)
        when (command) {
            "store" -> record.writeBytes(System.`in`.readBytes())
            "lookup" -> {
                if (!record.isFile) exitProcess(1)
                System.out.write(record.readBytes())
                System.out.write('\n'.code)
                System.out.flush()
            }
            "clear" -> record.delete()
            else -> exitProcess(2)
        }
        exitProcess(0)
    }
}
