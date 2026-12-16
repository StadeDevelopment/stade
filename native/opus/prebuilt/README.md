# Prebuilt Opus natives

These are the Opus codec libraries that Stade packages for Android and desktop. Each file is pinned in `native/opus/opus-native.sha256`. The build passes this directory with `-PstadeOpusNativeDir=native/opus/prebuilt`, and Gradle checks every file against the manifest before staging it. A missing file or a changed byte stops the build. Files that are not listed in the manifest, such as this README, are never staged.

## Source

| Item | Value |
|---|---|
| libopus version | 1.6.1 |
| Release tarball | `https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz` |
| Tarball SHA-256 | `6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1` (listed in the upstream `SHA256SUMS.txt` and on opus-codec.org/downloads) |
| Git tag | `v1.6.1` at `https://gitlab.xiph.org/xiph/opus.git`, commit `22244de5a79bd1d6d623c32e72bf1954b56235be` |
| Tag signer | `43E96DE704A2D88B339759C35E5DD9A36F9189C8` |
| JNI wrapper | `native/opus/stade_opus.c`, `native/opus/stade_opus_jni.c`, `native/opus/stade_opus.h` in this repository |
| Platform support | `native/opus/linux/stade_glibc_compat.h`, `native/opus/windows/stade_chkstk_ms.S` in this repository |
| Licence | `licenses/libopus-COPYING` (BSD-3-Clause); the Windows DLL also carries the mingw-w64 runtime notices under `desktop/windows-x64/licenses/mingw-w64/` |

Only the libopus sources listed in `opus_sources.mk`, `celt_sources.mk` and `silk_sources.mk` (float build) are compiled. No SIMD, DNN, DRED, OSCE or QEXT code is built.

## Build settings

Defines: `-DPACKAGE_VERSION="1.6.1" -DOPUS_BUILD -DUSE_ALLOCA -DHAVE_LRINT -DHAVE_LRINTF -DNDEBUG`

Flags: `-O2 -fPIC -fvisibility=hidden -fstack-protector-strong -D_FORTIFY_SOURCE=2 -std=gnu99 -Wall -Wno-unused-function -Wno-unused-but-set-variable -fno-ident`

| Output | Compiler and target | Notes |
|---|---|---|
| `android/<abi>/libstade_opus.so` | Android NDK r27c (27.2.12479018), clang 18.0.3; targets `aarch64-linux-android26`, `armv7a-linux-androideabi26`, `i686-linux-android26`, `x86_64-linux-android26` | |
| `desktop/macos-arm64`, `desktop/macos-x64` | Apple clang 21.0.0, `-arch arm64` / `-arch x86_64` | The x64 library stays in the source tree; Apple Silicon packages remove it when the disk image is assembled |
| `desktop/linux-x64/libstade_opus.so` | NDK clang 18.0.3, `--target=x86_64-linux-gnu`, Debian bookworm amd64 sysroot (`libc6` 2.36-9+deb12u14) | Symbol versions are capped at glibc 2.17 through `stade_glibc_compat.h`; needs only `libc.so.6` and `libm.so.6` |
| `desktop/windows-x64/stade_opus.dll` | NDK clang 18.0.3, `--target=x86_64-w64-windows-gnu`, `ld.lld` in mingw mode, `llvm-dlltool` | CRT start-up objects built from mingw-w64 v14.0.0 source; imports only `ucrtbase` and `kernel32` |

## Reproducing

1. Fetch the tarball and check the SHA-256 above, or check out the signed tag and confirm the commit.
2. Build each target with the compiler, defines and flags above, compiling the listed libopus sources together with the wrapper files from this repository.
3. Compare the outputs with `native/opus/opus-native.sha256`.

Rebuilds of the Android, macOS and Linux libraries with these settings have produced byte-identical files. The Windows DLL has one recorded build and is pinned by hash; its rebuild has not been compared byte for byte.
