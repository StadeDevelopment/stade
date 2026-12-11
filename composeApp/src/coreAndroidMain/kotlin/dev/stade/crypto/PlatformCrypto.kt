package dev.stade.crypto

import dev.stade.StadeApplication
import java.io.File

private object AndroidCoreNative {
    val loaded: Unit by lazy<Unit> {
        val library = File(StadeApplication.instance.applicationInfo.nativeLibraryDir,
            System.mapLibraryName("stade_core_ffi"))
        check(library.isFile) { "Packaged Stade Core binary missing" }
        System.load(library.absolutePath)
        System.setProperty("uniffi.component.stade_core_ffi.libraryOverride", library.absolutePath)
    }
}

private fun loadCore() { AndroidCoreNative.loaded }

actual fun platformCrypto(): CryptoApi = CoreProductCrypto(::loadCore)

actual fun platformPq(): PqCrypto = CoreProductPq(::loadCore)
