package dev.stade.testing

import java.io.File

object JvmTestLauncher {
    val isWindows: Boolean = System.getProperty("os.name").startsWith("Windows")

    fun create(directory: File, name: String, mainClass: Class<*>, vararg fixedArguments: String): File {
        directory.mkdirs()
        val java = File(System.getProperty("java.home"), if (isWindows) "bin/java.exe" else "bin/java").absolutePath
        val classPath = listOf(mainClass, KotlinVersion::class.java)
            .map { File(it.protectionDomain.codeSource.location.toURI()).absolutePath }
            .distinct()
            .joinToString(File.pathSeparator)
        return if (isWindows) {
            val quoted = fixedArguments.joinToString("") { " \"$it\"" }
            File(directory, "$name.cmd").apply {
                writeText("@echo off\r\n\"$java\" -cp \"$classPath\" ${mainClass.name}$quoted %*\r\nexit /b %ERRORLEVEL%\r\n")
            }
        } else {
            val quoted = fixedArguments.joinToString("") { " '$it'" }
            File(directory, name).apply {
                writeText("#!/bin/sh\nexec '$java' -cp '$classPath' ${mainClass.name}$quoted \"\$@\"\n")
                check(setExecutable(true, true)) { "the launcher must be executable" }
            }
        }
    }

    fun descendants(): Set<Long> =
        ProcessHandle.current().descendants().filter { it.isAlive }.map { it.pid() }.toList().toSet()

    fun leakedSince(before: Set<Long>, graceMillis: Long = 10_000): List<String> {
        val deadline = System.currentTimeMillis() + graceMillis
        while (true) {
            val leaked = ProcessHandle.current().descendants().filter { it.isAlive && it.pid() !in before }.toList()
            if (leaked.isEmpty()) return emptyList()
            if (System.currentTimeMillis() >= deadline) {
                val described = leaked.map { "${it.pid()} ${it.info().command().orElse("?")}" }
                leaked.forEach { it.destroyForcibly() }
                return described
            }
            Thread.sleep(50)
        }
    }

    fun exitWithParent() {
        val parent = ProcessHandle.current().parent().orElse(null) ?: return
        parent.onExit().thenRun { Runtime.getRuntime().halt(0) }
        if (!parent.isAlive) Runtime.getRuntime().halt(0)
    }
}
