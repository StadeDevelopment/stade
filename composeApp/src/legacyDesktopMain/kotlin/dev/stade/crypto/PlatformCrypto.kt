package dev.stade.crypto

actual fun platformCrypto(): CryptoApi = JvmCrypto()
