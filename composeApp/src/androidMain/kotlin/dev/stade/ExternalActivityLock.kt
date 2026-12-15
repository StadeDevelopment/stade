package dev.stade

internal fun allowAppStartedExternalActivity() {
    runCatching { StadeApplication.instance.boot.allowExternalActivity() }
}
