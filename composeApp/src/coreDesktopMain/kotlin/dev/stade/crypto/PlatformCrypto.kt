package dev.stade.crypto

import dev.stade.core.PackagedCoreNative

private fun loadCore() { PackagedCoreNative.loaded }

actual fun platformCrypto(): CryptoApi = CoreProductCrypto(::loadCore)

actual fun platformPq(): PqCrypto = CoreProductPq(::loadCore)
