package dev.stade.crypto

actual fun platformCrypto(): CryptoApi = JvmCrypto()

actual fun platformPq(): PqCrypto = JvmPqCrypto()
