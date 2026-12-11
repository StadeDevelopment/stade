package dev.stade.audio

internal actual fun loadOpusNative() {
    System.loadLibrary("stade_opus")
}
