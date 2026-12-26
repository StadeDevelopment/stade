import org.jetbrains.compose.desktop.application.dsl.TargetFormat
import java.util.Properties
import java.net.URI
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import org.jetbrains.compose.desktop.application.tasks.AbstractJLinkTask
import org.jetbrains.compose.desktop.application.tasks.AbstractJPackageTask

val appVersion = "27.1.0"
val appVersionCode = 38

val appVersionSource = file("src/commonMain/kotlin/dev/stade/AppVersion.kt")
val declaredAppVersion = Regex("""APP_VERSION\s*=\s*"([^"]+)"""")
    .find(appVersionSource.readText())?.groupValues?.get(1)
check(declaredAppVersion == appVersion) {
    "APP_VERSION in ${appVersionSource.name} is $declaredAppVersion but the build declares $appVersion. Update both."
}

val macAppVersion = appVersion.split(".").let { parts ->
    val major = (parts.getOrNull(0)?.toIntOrNull() ?: 0).coerceAtLeast(1)
    val minor = parts.getOrNull(1)?.toIntOrNull() ?: 0
    val patch = parts.getOrNull(2)?.toIntOrNull() ?: 0
    "$major.$minor.$patch"
}

plugins {
    alias(libs.plugins.kotlinMultiplatform)
    alias(libs.plugins.kotlinSerialization)
    alias(libs.plugins.composeMultiplatform)
    alias(libs.plugins.composeCompiler)
    alias(libs.plugins.androidApplication)
    alias(libs.plugins.sqldelight)
}

dependencyLocking {
    lockAllConfigurations()
}

val stadeCoreAndroid = providers.gradleProperty("stadeCoreAndroid").orNull == "true"
val stadeCoreRevision = "824034e47f7a1c3993df8bed11c21a822aa5b980"
val stadeCoreDesktop = providers.gradleProperty("stadeCoreDesktop").orNull == "true"
val stadeCoreSdkDir = providers.gradleProperty("stadeCoreSdkDir")
    .orElse(rootProject.layout.projectDirectory.dir("../stade-core/target").asFile.absolutePath)
    .map { file(it) }
if (stadeCoreDesktop) {
    extensions.extraProperties["desktopCoreRevision"] = stadeCoreRevision
    apply(from = stadeCoreSdkDir.get().parentFile.resolve("tools/stage-kotlin-desktop.gradle.kts"))
}

if (stadeCoreAndroid) {
    extensions.extraProperties["androidCoreRevision"] = stadeCoreRevision
    extensions.extraProperties["androidCoreAbis"] = "arm64-v8a,x86_64"
    apply(from = stadeCoreSdkDir.get().parentFile.resolve("tools/stage-kotlin-android.gradle.kts"))
}

val stadeCoreBindingsSha256 = "1c9e44117e19ac7e7532630300dcb2b062d51cbb0b0c9303b389cf0993b47976"
val stadeCoreLoaderSha256 = "aef1b72303384b110fba0b6be6595a8f630ecac7cb517936a49547de8d7a6625"
val desktopPackagingTask = Regex(
    "^(createDistributable|createReleaseDistributable|runDistributable|package(Release)?(Dmg|Pkg|Exe|Msi|Deb|Rpm|DistributionForCurrentOS|UberJarForCurrentOS)|notarize.*|checkNotarizationStatus.*)$"
)
val stadeCoreAndroidArm64Sha256 = "8dc7d096956d6565fc6b4e52380c993b1edaee0963cb01d1b60a84109d5873c0"
val stadeCoreAndroidX8664Sha256 = "4889646e210110210d8e9774fd68de55ecf9abf1c3c548f6686e1705cb838581"
val androidReleaseTask = Regex("^(assemble|bundle|package|install)Release$")

fun requireStadeCoreProvenance(kind: String, relativePath: String, libraries: Map<String, String?>) {
    val provenanceFile = stadeCoreSdkDir.get().resolve(relativePath)
    if (!provenanceFile.isFile) {
        throw GradleException("$kind release build requires the verified Stade Core SDK: $provenanceFile is missing")
    }
    val provenance = Properties().apply { provenanceFile.inputStream().use { load(it) } }
    val expected = mapOf(
        "revision" to stadeCoreRevision,
        "uniffi" to "0.31.0",
        "bindings_sha256" to stadeCoreBindingsSha256,
        "loader_sha256" to stadeCoreLoaderSha256
    )
    expected.forEach { (key, value) ->
        if (provenance.getProperty(key) != value) {
            throw GradleException("$kind release build rejected: Stade Core $key is ${provenance.getProperty(key)}, expected $value")
        }
    }
    libraries.forEach { (key, pinned) ->
        val actual = provenance.getProperty(key).orEmpty()
        if (!Regex("[0-9a-f]{64}").matches(actual) || (pinned != null && actual != pinned)) {
            throw GradleException("$kind release build rejected: Stade Core $key is not the accepted native library")
        }
    }
}

gradle.taskGraph.whenReady {
    val scheduled = allTasks.filter { it.project == project }.map { it.name }
    if (scheduled.any { desktopPackagingTask.matches(it) }) {
        if (!stadeCoreDesktop) {
            throw GradleException("Desktop packages must contain Stade Core: pass -PstadeCoreDesktop=true and -PstadeCoreSdkDir")
        }
        requireStadeCoreProvenance("Desktop", "kotlin-provenance.properties", mapOf("library_sha256" to null))
    }
    if (scheduled.any { androidReleaseTask.matches(it) }) {
        if (!stadeCoreAndroid) {
            throw GradleException("Android release builds must contain Stade Core: pass -PstadeCoreAndroid=true and -PstadeCoreSdkDir")
        }
        requireStadeCoreProvenance(
            "Android",
            "kotlin-android/provenance.properties",
            mapOf("arm64-v8a_sha256" to stadeCoreAndroidArm64Sha256, "x86_64_sha256" to stadeCoreAndroidX8664Sha256)
        )
    }
}

val opusNativeManifest = rootProject.layout.projectDirectory.file("native/opus/opus-native.sha256")
val opusNativeDir = providers.gradleProperty("stadeOpusNativeDir")

fun verifiedOpusNatives(sourceDir: File, manifest: File, prefix: String): Map<String, File> {
    val pinned = manifest.readLines().filter { it.isNotBlank() }.associate { line ->
        val parts = line.trim().split(Regex("\\s+"))
        check(parts.size == 2 && Regex("[0-9a-f]{64}").matches(parts[0])) { "Malformed Opus native manifest line: $line" }
        parts[1] to parts[0]
    }
    val selected = pinned.filterKeys { it.startsWith(prefix) || it.startsWith("licenses/") }
    check(selected.keys.any { it.startsWith(prefix) }) { "Opus native manifest has no $prefix entries" }
    return selected.mapValues { (relative, expected) ->
        val file = sourceDir.resolve(relative)
        if (!file.isFile) throw GradleException("Opus native file is missing: $file")
        val actual = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
        if (actual != expected) throw GradleException("Opus native hash mismatch for $relative expected=$expected actual=$actual")
        file
    }
}

val opusMacDeveloperIdManifest = rootProject.layout.projectDirectory.file("native/opus/opus-native-macos-developer-id.sha256")
val opusMacDeveloperIdDir = rootProject.layout.projectDirectory.dir("native/opus/macos-developer-id")

fun isMacBuildHost() = System.getProperty("os.name").orEmpty().lowercase().contains("mac")

fun signedMacOpusNatives(verified: Map<String, File>): Map<String, Pair<String, ByteArray>> {
    val rows = opusMacDeveloperIdManifest.asFile.readLines().filter { it.isNotBlank() }.map { it.trim().split(Regex("\\s+")) }
    check(rows.isNotEmpty() && rows.all { it.size == 3 && Regex("[0-9a-f]{64}").matches(it[0]) && Regex("[0-9a-f]{64}").matches(it[1]) }) {
        "Malformed Developer ID signed Opus manifest"
    }
    return rows.associate { (signed, original, relative) ->
        val source = verified[relative] ?: throw GradleException("Signed Opus pin $relative has no verified original")
        val sourceSha = MessageDigest.getInstance("SHA-256").digest(source.readBytes()).joinToString("") { "%02x".format(it) }
        if (sourceSha != original) throw GradleException("Signed Opus pin $relative does not match the verified original")
        val bytes = opusMacDeveloperIdDir.asFile.resolve(relative).readBytes()
        val signedSha = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        if (signedSha != signed) throw GradleException("Developer ID signed Opus hash mismatch for $relative expected=$signed actual=$signedSha")
        relative to (signed to bytes)
    }
}

val stageAndroidOpusNative by tasks.registering {
    val manifestFile = opusNativeManifest.asFile
    val sourceDir = opusNativeDir.map { file(it) }
    val outputDir = layout.buildDirectory.dir("opusNative/android")
    inputs.file(manifestFile)
    inputs.property("opusNativeDir", sourceDir.map { it.absolutePath }.orElse(""))
    outputs.dir(outputDir)
    doLast {
        val source = sourceDir.orNull ?: throw GradleException("Set -PstadeOpusNativeDir to the verified libopus native output directory")
        val target = outputDir.get().asFile
        target.deleteRecursively()
        verifiedOpusNatives(source, manifestFile, "android/").forEach { (relative, file) ->
            val destination = if (relative.startsWith("android/")) {
                target.resolve("jniLibs/" + relative.removePrefix("android/"))
            } else {
                target.resolve("assets/$relative")
            }
            destination.parentFile.mkdirs()
            file.copyTo(destination, overwrite = true)
        }
    }
}

val stageDesktopOpusNative by tasks.registering {
    val manifestFile = opusNativeManifest.asFile
    val sourceDir = opusNativeDir.map { file(it) }
    val outputDir = layout.buildDirectory.dir("opusNative/desktop")
    inputs.file(manifestFile)
    inputs.file(opusMacDeveloperIdManifest)
    inputs.dir(opusMacDeveloperIdDir)
    inputs.property("opusNativeDir", sourceDir.map { it.absolutePath }.orElse(""))
    outputs.dir(outputDir)
    doLast {
        val source = sourceDir.orNull ?: throw GradleException("Set -PstadeOpusNativeDir to the verified libopus native output directory")
        val target = outputDir.get().asFile
        target.deleteRecursively()
        val root = target.resolve("dev/stade/audio/native")
        val verified = verifiedOpusNatives(source, manifestFile, "desktop/")
        verified.forEach { (relative, file) ->
            val destination = if (relative.startsWith("licenses/")) target.resolve(relative) else root.resolve(relative)
            destination.parentFile.mkdirs()
            file.copyTo(destination, overwrite = true)
        }
        val signedMac = if (isMacBuildHost()) signedMacOpusNatives(verified) else emptyMap()
        signedMac.forEach { (relative, signed) -> root.resolve(relative).writeBytes(signed.second) }
        root.mkdirs()
        root.resolve("opus-native.sha256").writeText(
            manifestFile.readLines().filter { line -> verified.keys.any { line.trim().endsWith("  $it") && it.startsWith("desktop/") } }
                .joinToString("\n", postfix = "\n") { line ->
                    val relative = line.trim().split(Regex("\\s+")).last()
                    signedMac[relative]?.let { "${it.first}  $relative" } ?: line
                }
        )
    }
}

kotlin {
    jvmToolchain(17)

    applyDefaultHierarchyTemplate {
        common {
            group("jvmCommon") {
                withAndroidTarget()
                withJvm()
            }
        }
    }

    androidTarget {
        compilations.all {
            kotlinOptions { jvmTarget = "17" }
        }
    }

    jvm("desktop") {
        compilations.all {
            kotlinOptions { jvmTarget = "17" }
        }
    }

    sourceSets {
        val commonMain by getting {
            dependencies {
                implementation(compose.runtime)
                implementation(compose.foundation)
                implementation(compose.material3)
                implementation(compose.materialIconsExtended)
                implementation(compose.ui)
                implementation(compose.components.resources)
                implementation(libs.kotlinx.coroutines.core)
                implementation(libs.kotlinx.serialization.json)
                implementation(libs.kotlinx.datetime)
                implementation(libs.ktor.network)
                implementation(libs.sqldelight.runtime)
                implementation(libs.sqldelight.coroutines)
                implementation(compose.material3)
            }
        }
        val jvmCommonMain by getting {
            dependencies {
                implementation(libs.bouncycastle)
                implementation(libs.ktor.client.core)
                implementation(libs.ktor.client.cio)
                implementation(libs.zxing.core)
            }
        }
        val androidMain by getting {
            if (stadeCoreAndroid) {
                kotlin.srcDir("src/coreAndroidMain/kotlin")
                kotlin.srcDir("src/coreProductMain/kotlin")
                kotlin.srcDir(stadeCoreSdkDir.map { it.resolve("generated/kotlin") })
                dependencies { implementation("net.java.dev.jna:jna:5.18.1@aar") }
            } else {
                kotlin.srcDir("src/legacyAndroidMain/kotlin")
            }
            dependencies {
                implementation(libs.androidx.activity.compose)
                implementation(libs.androidx.core.ktx)
                implementation(libs.androidx.biometric)
                implementation(libs.androidx.fragment)
                implementation(libs.kotlinx.coroutines.android)
                implementation(libs.sqldelight.android.driver)
                implementation(libs.sqlcipher.android)
                implementation(libs.androidx.sqlite)
                implementation("androidx.media3:media3-exoplayer:1.4.1")
                implementation("androidx.media3:media3-ui:1.4.1")
            }
        }
        val desktopMain by getting {
            if (stadeCoreDesktop) {
                kotlin.srcDir("src/coreDesktopMain/kotlin")
                kotlin.srcDir("src/coreProductMain/kotlin")
                kotlin.srcDir(stadeCoreSdkDir.map { it.resolve("generated/kotlin") })
                resources.srcDir(tasks.named("stageStadeCoreNative"))
            } else {
                kotlin.srcDir("src/legacyDesktopMain/kotlin")
            }
            dependencies {
                implementation(compose.desktop.currentOs)
                implementation(libs.kotlinx.coroutines.swing)
                implementation(libs.sqldelight.sqlite.driver)
                implementation(libs.sqlite.jdbc.cipher)
                runtimeOnly(libs.slf4j.nop)
                implementation("net.java.dev.jna:jna:5.14.0")
                implementation("net.java.dev.jna:jna-platform:5.14.0")
                implementation("uk.co.caprica:vlcj:4.8.2") {
                    exclude(group = "net.java.dev.jna", module = "jna-jpms")
                    exclude(group = "net.java.dev.jna", module = "jna-platform-jpms")
                }
            }
            resources.srcDir(layout.buildDirectory.dir("torBinaries"))
            resources.srcDir(stageDesktopOpusNative)
        }
        val desktopTest by getting {
            if (stadeCoreDesktop) kotlin.srcDir("src/coreDesktopTest/kotlin")
            dependencies {
                implementation(kotlin("test"))
                implementation(libs.kotlinx.coroutines.test)
            }
        }
    }
}

android {
    namespace = "dev.stade"
    compileSdk = 36

    defaultConfig {
        if (stadeCoreAndroid) ndk.abiFilters += listOf("arm64-v8a", "x86_64")
        applicationId = "dev.stade"
        minSdk = 26
        targetSdk = 36
        versionCode = appVersionCode
        versionName = appVersion
        testInstrumentationRunner = "dev.stade.permissionregression.PermissionRegressionInstrumentation"
    }

    val localProps = Properties().also { props ->
        rootProject.file("local.properties").takeIf { it.exists() }
            ?.inputStream()?.use { props.load(it) }
    }

    signingConfigs {
        create("release") {
            val ksPath = localProps.getProperty("keystore.path")
            if (ksPath != null) {
                storeFile = file(ksPath)
                storePassword = localProps.getProperty("keystore.password") ?: ""
                keyAlias = localProps.getProperty("keystore.alias") ?: ""
                keyPassword = localProps.getProperty("keystore.keyPassword") ?: ""
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            val ksPath = localProps.getProperty("keystore.path")
            val unsignedRelease = providers.gradleProperty("stade.unsignedRelease")
                .orNull?.equals("true", ignoreCase = true) == true
            signingConfig = when {
                ksPath != null -> signingConfigs.getByName("release")
                unsignedRelease -> null
                else -> signingConfigs.getByName("debug")
            }
        }
        debug {
            isMinifyEnabled = false
        }
        create("profiling") {
            initWith(getByName("release"))
            isMinifyEnabled = true
            isShrinkResources = true
            isDebuggable = false
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += listOf("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
        jniLibs.useLegacyPackaging = true
        if (stadeCoreAndroid) jniLibs.keepDebugSymbols += "**/libstade_core_ffi.so"
    }
    if (stadeCoreAndroid) sourceSets["main"].jniLibs.srcDir(tasks.named("stageAndroidStadeCore"))
    sourceSets["main"].jniLibs.srcDir(layout.buildDirectory.dir("torAndroid/jniLibs"))
    sourceSets["main"].jniLibs.srcDir(layout.buildDirectory.dir("opusNative/android/jniLibs"))
    sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("opusNative/android/assets"))
    sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("torAndroid/assets"))
}

compose.desktop {
    application {
        mainClass = "dev.stade.MainKt"
        val localProps = Properties()
        rootProject.file("local.properties").takeIf { it.exists() }?.inputStream()?.use { localProps.load(it) }
        javaHome = localProps.getProperty("java.home") ?: System.getProperty("java.home")
        nativeDistributions {
            targetFormats(TargetFormat.Deb, TargetFormat.Rpm, TargetFormat.Exe, TargetFormat.Dmg)
            modules(
                "jdk.unsupported",
                "java.sql",
                "java.naming",
                "java.net.http",
                "java.management",
                "java.security.jgss",
                "jdk.crypto.cryptoki",
                "jdk.security.auth",
                "java.desktop"
            )
            packageName = "Stade"
            packageVersion = appVersion
            fileAssociation(
                mimeType = "application/x-stadeid",
                extension = "stadeid",
                description = "Stade invite",
                linuxIconFile = project.file("src/desktopMain/resources/app_icon_desktop.png"),
                windowsIconFile = project.file("src/desktopMain/resources/app_icon_desktop.ico"),
                macOSIconFile = project.file("src/desktopMain/resources/app_icon_desktop.icns")
            )
            windows {
                iconFile.set(project.file("src/desktopMain/resources/app_icon_desktop.ico"))
                menuGroup = "Stade"
                upgradeUuid = "a1b2c3d4-e5f6-7890-abcd-ef1234567890"
                shortcut = true
                dirChooser = true
                perUserInstall = true
            }
            linux {
                iconFile.set(project.file("src/desktopMain/resources/app_icon_desktop.png"))
                packageName = "stade"
                menuGroup = "Network"
                appCategory = "Network"
                debMaintainer = "Stade Development <contact@stade.dev>"
                appRelease = "1"
                shortcut = true
            }
            macOS {
                minimumSystemVersion = "11.0"
                iconFile.set(project.file("src/desktopMain/resources/app_icon_desktop.icns"))
                bundleID = "dev.stade.app"
                packageVersion = macAppVersion
                packageBuildVersion = appVersionCode.toString()
                entitlementsFile.set(project.file("macos/Stade.entitlements"))
            }
        }
    }
}

val fixDmgVolumeIcon by tasks.registering {
    group = "compose desktop"
    description = "Sets the built DMG's own Finder icon to the app icon (jpackage leaves it generic)."
    doLast {
        runCatching {
            val macIconFile = project.file("src/desktopMain/resources/app_icon_desktop.icns")
            if (!macIconFile.exists()) {
                logger.warn("[dmg-icon] $macIconFile not found, skipping")
                return@doLast
            }
            val setFilePath = runCatching {
                val p = ProcessBuilder("xcrun", "-find", "SetFile").redirectErrorStream(true).start()
                val out = p.inputStream.bufferedReader().readText().trim()
                if (p.waitFor() == 0 && out.isNotEmpty()) out else null
            }.getOrNull()
            if (setFilePath == null) {
                logger.warn("[dmg-icon] SetFile not found (needs Xcode Command Line Tools: xcode-select --install) — leaving DMG icon as-is")
                return@doLast
            }
            val dmgDirs = listOf(
                layout.buildDirectory.dir("compose/binaries/main/dmg").get().asFile,
                layout.buildDirectory.dir("compose/binaries/main-release/dmg").get().asFile
            )
            for (dmgDir in dmgDirs) {
                val dmgFile = dmgDir.takeIf { it.isDirectory }?.listFiles { f -> f.extension == "dmg" }?.firstOrNull()
                    ?: continue
                runCatching { setVolumeIcon(dmgFile, macIconFile, setFilePath) }
                    .onFailure { logger.warn("[dmg-icon] Failed to set volume icon for ${dmgFile.name}: ${it.message}") }
            }
        }.onFailure { logger.warn("[dmg-icon] Skipped: ${it.message}") }
    }
}

fun runProcess(vararg args: String): Boolean {
    val process = ProcessBuilder(*args).redirectErrorStream(true).start()
    val exitCode = process.waitFor()
    if (exitCode != 0) {
        val output = process.inputStream.bufferedReader().readText().trim()
        throw GradleException("${args.joinToString(" ")} failed ($exitCode): $output")
    }
    return true
}

fun setVolumeIcon(dmgFile: File, icnsFile: File, setFilePath: String) {
    val rwDmg = File(dmgFile.parentFile, "${dmgFile.nameWithoutExtension}-rw-tmp.dmg")
    val mountPoint = File(System.getProperty("java.io.tmpdir"), "stade-dmg-mount-${System.currentTimeMillis()}")
    rwDmg.delete()
    mountPoint.mkdirs()
    try {
        runProcess("hdiutil", "convert", dmgFile.absolutePath, "-format", "UDRW", "-o", rwDmg.absolutePath)
        runProcess("hdiutil", "attach", rwDmg.absolutePath, "-mountpoint", mountPoint.absolutePath, "-nobrowse", "-noautoopen")
        try {
            val volumeIcon = File(mountPoint, ".VolumeIcon.icns")
            icnsFile.copyTo(volumeIcon, overwrite = true)
            runProcess(setFilePath, "-a", "C", mountPoint.absolutePath)
            runProcess(setFilePath, "-a", "V", volumeIcon.absolutePath)
        } finally {
            runCatching { runProcess("hdiutil", "detach", mountPoint.absolutePath, "-force") }
        }
        val fixedDmg = File(dmgFile.parentFile, "${dmgFile.nameWithoutExtension}-fixed-tmp.dmg")
        fixedDmg.delete()
        runProcess("hdiutil", "convert", rwDmg.absolutePath, "-format", "UDZO", "-o", fixedDmg.absolutePath)
        if (fixedDmg.exists() && fixedDmg.length() > 0) {
            dmgFile.delete()
            fixedDmg.renameTo(dmgFile)
        }
    } finally {
        rwDmg.delete()
        mountPoint.deleteRecursively()
    }
}

tasks.matching { it.name == "packageDmg" || it.name == "packageReleaseDmg" }.configureEach {
    finalizedBy(fixDmgVolumeIcon)
}

configurations.configureEach {
    exclude(group = "org.xerial", module = "sqlite-jdbc")
}

sqldelight {
    databases {
        create("StadeDb") {
            packageName.set("dev.stade.db")
            deriveSchemaFromMigrations.set(false)
        }
    }
}

val torBundleVersion: String = providers.gradleProperty("tor.bundle.version").getOrElse("13.5.6")
val torDistBase = "https://archive.torproject.org/tor-package-archive/torbrowser"

data class TorPlatform(val key: String, val triple: String, val shaProp: String)

val torPlatforms = listOf(
    TorPlatform("windows-x86_64", "windows-x86_64", "tor.sha256.windows.x86_64"),
    TorPlatform("linux-x86_64", "linux-x86_64", "tor.sha256.linux.x86_64"),
    TorPlatform("macos-x86_64", "macos-x86_64", "tor.sha256.macos.x86_64"),
    TorPlatform("macos-aarch64", "macos-aarch64", "tor.sha256.macos.aarch64")
)

val torBinariesRoot = layout.buildDirectory.dir("torBinaries/tor")

val torSignedMacArchives = mapOf(
    "macos-aarch64" to "tor.signed.macos.aarch64.sha256",
    "macos-x86_64" to "tor.signed.macos.x86_64.sha256"
)

fun signedMacTorSha256(platformKey: String): String? = torSignedMacArchives[platformKey]?.let { property ->
    providers.gradleProperty(property).orNull?.trim()?.takeIf { it.isNotEmpty() }
        ?: throw GradleException("Signed macOS Tor for $platformKey has no pinned SHA-256. Set $property in gradle.properties")
}

fun overlaySignedMacTor(platformKey: String, targetDir: File) {
    val expected = signedMacTorSha256(platformKey) ?: return
    val name = "tor-$torBundleVersion-$platformKey-developer-id.tar.gz"
    val archive = File.createTempFile("tor-signed-$platformKey-", ".tar.gz")
    try {
        val localDir = providers.gradleProperty("torSignedArchiveDir").orNull
        if (localDir != null) {
            File(localDir, name).copyTo(archive, overwrite = true)
        } else {
            val baseUrl = providers.gradleProperty("tor.signed.macos.baseUrl").get()
            logger.lifecycle("Downloading $baseUrl/$name")
            URI("$baseUrl/$name").toURL().openStream().use { input ->
                archive.outputStream().use { out -> input.copyTo(out) }
            }
        }
        val actualSha = MessageDigest.getInstance("SHA-256")
            .digest(archive.readBytes())
            .joinToString("") { byte -> "%02x".format(byte) }
        if (!expected.equals(actualSha, ignoreCase = true)) {
            throw GradleException("Signed macOS Tor $platformKey hash mismatch. expected=$expected actual=$actualSha")
        }
        val signedEntries = mutableListOf<String>()
        tarTree(resources.gzip(archive)).visit {
            if (!isDirectory) {
                val path = relativePath.pathString
                if (!targetDir.resolve(path).isFile) {
                    throw GradleException("Signed macOS Tor $platformKey adds $path, which the Tor bundle does not contain")
                }
                signedEntries += path
            }
        }
        if (signedEntries.isEmpty()) throw GradleException("Signed macOS Tor $platformKey is empty")
        copy {
            from(tarTree(resources.gzip(archive)))
            into(targetDir)
        }
        targetDir.resolve(".signed-$expected").writeText(actualSha)
    } finally {
        archive.delete()
    }
}

val downloadTorBinaries by tasks.registering {
    group = "tor"
    description = "Downloads and extracts the Tor Expert Bundle for each desktop platform."
    val outRoot = torBinariesRoot
    doNotTrackState("Tor binaries are large external downloads managed via version markers.")
    inputs.property("torVersion", torBundleVersion)
    outputs.upToDateWhen {
        val rootDir = outRoot.get().asFile
        torPlatforms.all { plat ->
            rootDir.resolve("${plat.key}/.ok-$torBundleVersion").exists() &&
                rootDir.resolve("${plat.key}/.bundle-version").exists() &&
                (signedMacTorSha256(plat.key)?.let { rootDir.resolve("${plat.key}/.signed-$it").exists() } ?: true)
        }
    }
    doLast {
        val rootDir = outRoot.get().asFile
        rootDir.mkdirs()
        torPlatforms.forEach { plat ->
            val targetDir = rootDir.resolve(plat.key)
            val marker = targetDir.resolve(".ok-$torBundleVersion")
            val versionFile = targetDir.resolve(".bundle-version")
            val signedReady = signedMacTorSha256(plat.key)?.let { targetDir.resolve(".signed-$it").exists() } ?: true
            if (marker.exists() && signedReady) {
                if (!versionFile.exists()) versionFile.writeText(torBundleVersion)
                return@forEach
            }
            targetDir.deleteRecursively()
            targetDir.mkdirs()
            val fname = "tor-expert-bundle-${plat.triple}-$torBundleVersion.tar.gz"
            val urlStr = "$torDistBase/$torBundleVersion/$fname"
            logger.lifecycle("Downloading $urlStr")
            val tmp = File.createTempFile("tor-bundle-${plat.key}-", ".tar.gz")
            try {
                URI(urlStr).toURL().openStream().use { input ->
                    tmp.outputStream().use { out -> input.copyTo(out) }
                }
                val actualSha = MessageDigest.getInstance("SHA-256")
                    .digest(tmp.readBytes())
                    .joinToString("") { byte -> "%02x".format(byte) }
                val expected = providers.gradleProperty(plat.shaProp).orNull?.trim()?.takeIf { it.isNotEmpty() }
                if (expected == null) {
                    throw GradleException("Tor binary ${plat.key} has no pinned SHA-256. Actual=$actualSha -> set ${plat.shaProp} in gradle.properties")
                } else if (!expected.equals(actualSha, ignoreCase = true)) {
                    throw GradleException("Tor binary ${plat.key} hash mismatch. expected=$expected actual=$actualSha")
                }
                copy {
                    from(tarTree(resources.gzip(tmp)))
                    into(targetDir)
                }
                overlaySignedMacTor(plat.key, targetDir)
                versionFile.writeText(torBundleVersion)
                marker.writeText(actualSha)
            } finally {
                tmp.delete()
            }
        }
    }
}

tasks.matching { it.name == "desktopProcessResources" || it.name == "jvmProcessResources" }.configureEach {
    dependsOn(downloadTorBinaries)
}

val desktopTorPlatformKey: String = run {
    val osName = System.getProperty("os.name").lowercase()
    val archName = System.getProperty("os.arch").lowercase()
    val osKey = when {
        osName.contains("win") -> "windows"
        osName.contains("mac") || osName.contains("darwin") -> "macos"
        else -> "linux"
    }
    val archKey = if (archName.contains("aarch64") || archName.contains("arm64")) "aarch64" else "x86_64"
    "$osKey-$archKey"
}

tasks.withType<org.gradle.language.jvm.tasks.ProcessResources>()
    .matching { it.name == "desktopProcessResources" || it.name == "jvmProcessResources" }
    .configureEach {
        inputs.property("desktopTorPlatformKey", desktopTorPlatformKey)
        exclude { element ->
            val segments = element.relativePath.segments
            segments.size >= 2 && segments[0] == "tor" && segments[1] != desktopTorPlatformKey
        }
    }

val releaseKeystoreConfigured: Boolean = Properties().also { props ->
    val file = rootProject.file("local.properties")
    if (file.exists()) file.inputStream().use { props.load(it) }
}.getProperty("keystore.path") != null

val allowDebugSignedRelease: Boolean = providers
    .gradleProperty("stade.allowDebugSignedRelease")
    .orNull?.equals("true", ignoreCase = true) == true

val unsignedReleaseRequested: Boolean = providers
    .gradleProperty("stade.unsignedRelease")
    .orNull?.equals("true", ignoreCase = true) == true

tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    doFirst {
        if (unsignedReleaseRequested && (releaseKeystoreConfigured || allowDebugSignedRelease)) {
            throw GradleException(
                "An unsigned release build cannot also use a release keystore or the debug " +
                    "certificate. Remove keystore.path or -Pstade.allowDebugSignedRelease."
            )
        }
        if (!releaseKeystoreConfigured && !allowDebugSignedRelease && !unsignedReleaseRequested) {
            throw GradleException(
                "No release keystore configured, so this build would be signed with the debug " +
                    "certificate. Set keystore.path in local.properties, pass " +
                    "-Pstade.unsignedRelease=true for an unsigned build to sign separately, or pass " +
                    "-Pstade.allowDebugSignedRelease=true for a throwaway build."
            )
        }
    }
}

data class AndroidTorAbi(val bundleTriple: String, val abi: String, val shaProp: String)

val androidTorAbis = listOf(
    AndroidTorAbi("android-aarch64", "arm64-v8a",   "tor.sha256.android.aarch64"),
    AndroidTorAbi("android-armv7",   "armeabi-v7a", "tor.sha256.android.armv7"),
    AndroidTorAbi("android-x86_64",  "x86_64",      "tor.sha256.android.x86_64"),
    AndroidTorAbi("android-x86",     "x86",         "tor.sha256.android.x86")
)

val androidTorRoot = layout.buildDirectory.dir("torAndroid")

val downloadAndroidTorBinaries by tasks.registering {
    group = "tor"
    description = "Downloads Tor Expert Bundle for Android ABIs and stages jniLibs + assets."
    val outRoot = androidTorRoot
    doNotTrackState("Tor binaries are large external downloads managed via version markers; Gradle must not delete them on Windows while the emulator holds file locks.")
    inputs.property("torVersion", torBundleVersion)
    outputs.upToDateWhen {
        val rootDir = outRoot.get().asFile
        val assetsOk = rootDir.resolve("assets/tor/geoip").exists() && rootDir.resolve("assets/tor/geoip6").exists()
        assetsOk && androidTorAbis.all { abi ->
            rootDir.resolve("jniLibs/${abi.abi}/libtor.so").exists() &&
            rootDir.resolve("jniLibs/${abi.abi}/liblyrebird.so").exists() &&
            rootDir.resolve("jniLibs/${abi.abi}/.ok-$torBundleVersion").exists()
        }
    }
    doLast {
        val rootDir = outRoot.get().asFile
        val jniLibsDir = rootDir.resolve("jniLibs")
        val assetsDir = rootDir.resolve("assets/tor")
        jniLibsDir.mkdirs()
        assetsDir.mkdirs()
        androidTorAbis.forEach { abi ->
            val jniDir = jniLibsDir.resolve(abi.abi)
            val marker = jniDir.resolve(".ok-$torBundleVersion")
            if (marker.exists() && jniDir.resolve("libtor.so").exists() && jniDir.resolve("liblyrebird.so").exists()) return@forEach
            jniDir.deleteRecursively()
            jniDir.mkdirs()
            val fname = "tor-expert-bundle-${abi.bundleTriple}-$torBundleVersion.tar.gz"
            val urlStr = "$torDistBase/$torBundleVersion/$fname"
            logger.lifecycle("Downloading $urlStr")
            val tmp = File.createTempFile("tor-android-${abi.abi}-", ".tar.gz")
            try {
                URI(urlStr).toURL().openStream().use { input ->
                    tmp.outputStream().use { out -> input.copyTo(out) }
                }
                val actualSha = MessageDigest.getInstance("SHA-256")
                    .digest(tmp.readBytes())
                    .joinToString("") { byte -> "%02x".format(byte) }
                val expected = providers.gradleProperty(abi.shaProp).orNull?.trim()?.takeIf { it.isNotEmpty() }
                if (expected == null) {
                    throw GradleException("Tor binary ${abi.abi} has no pinned SHA-256. Actual=$actualSha -> set ${abi.shaProp} in gradle.properties")
                } else if (!expected.equals(actualSha, ignoreCase = true)) {
                    throw GradleException("Android Tor binary ${abi.abi} hash mismatch. expected=$expected actual=$actualSha")
                }
                val extractDir = File.createTempFile("tor-android-${abi.abi}-extract", "").apply {
                    delete(); mkdirs()
                }
                try {
                    copy {
                        from(tarTree(resources.gzip(tmp)))
                        into(extractDir)
                    }
                    val torBin = sequenceOf(
                        extractDir.resolve("tor/tor"),
                        extractDir.resolve("tor/libtor.so"),
                        extractDir.resolve("tor/libTor.so"),
                        extractDir.resolve("tor")
                    ).firstOrNull { it.isFile }
                        ?: throw GradleException("tor binary not found in bundle for ${abi.abi}")
                    torBin.copyTo(jniDir.resolve("libtor.so"), overwrite = true)
                    val lyrebirdBin = sequenceOf(
                        extractDir.resolve("tor/pluggable_transports/lyrebird"),
                        extractDir.resolve("pluggable_transports/lyrebird")
                    ).firstOrNull { it.isFile }
                    if (lyrebirdBin != null) {
                        lyrebirdBin.copyTo(jniDir.resolve("liblyrebird.so"), overwrite = true)
                    } else {
                        logger.warn("[tor-android] lyrebird (obfs4) binary not found in bundle for ${abi.abi} — bridge support will be unavailable")
                    }
                    listOf("geoip", "geoip6").forEach { gn ->
                        val candidate = sequenceOf(
                            extractDir.resolve("data/$gn"),
                            extractDir.resolve("tor/$gn"),
                            extractDir.resolve(gn)
                        ).firstOrNull { it.isFile }
                        if (candidate != null) candidate.copyTo(assetsDir.resolve(gn), overwrite = true)
                    }
                } finally {
                    extractDir.deleteRecursively()
                }
                marker.writeText(actualSha)
            } finally {
                tmp.delete()
            }
        }
    }
}

tasks.matching {
    val n = it.name
    n.startsWith("merge") && (n.endsWith("JniLibFolders") || n.endsWith("Assets") || n.endsWith("Resources")) ||
        n == "preBuild" || n == "generateDebugAssets" || n == "generateReleaseAssets"
}.configureEach {
    dependsOn(downloadAndroidTorBinaries)
    dependsOn(stageAndroidOpusNative)
}


androidComponents.beforeVariants(androidComponents.selector().all()) {
    if (stadeCoreAndroid && it.buildType !in setOf("debug", "release")) it.enable = false
}

dependencies {
    constraints {
        add("androidMainImplementation", "androidx.autofill:autofill:${libs.versions.androidx.autofill.get()}")
        add("androidMainImplementation", "androidx.customview:customview:${libs.versions.androidx.customview.get()}")
    }
}

val appProvisioningProfile = project.file("macos/Stade.provisionprofile")

tasks.withType<AbstractJPackageTask>().matching { it.name == "createDistributable" || it.name == "createReleaseDistributable" }.configureEach {
    inputs.file(appProvisioningProfile)
    doLast {
        if (!System.getProperty("os.name").orEmpty().lowercase().contains("mac")) return@doLast
        val bundle = destinationDir.get().asFile.resolve("Stade.app/Contents")
        require(bundle.isDirectory) { "The macOS app bundle was not produced" }
        appProvisioningProfile.copyTo(bundle.resolve("embedded.provisionprofile"), overwrite = true)
        restoreSignedMacTor(bundle.resolve("app"))
        restoreSignedMacOpus(bundle.resolve("app"))
        if (intelMacBuildHost) {
            restorePackagedStadeCore(bundle.resolve("app"))
            signUnsignedIntelNatives(bundle.parentFile)
        }
        resealUnsignedMacBundle(bundle.parentFile)
    }
}

val intelMacBuildHost: Boolean =
    System.getProperty("os.name").orEmpty().lowercase().contains("mac") && System.getProperty("os.arch") == "x86_64"

tasks.withType<AbstractJPackageTask>().matching { it.name == "packageDmg" || it.name == "packageReleaseDmg" }.configureEach {
    if (!intelMacBuildHost) return@configureEach
    doLast {
        val directory = destinationDir.get().asFile
        val image = directory.resolve("Stade-$macAppVersion.dmg")
        val intelImage = directory.resolve("Stade-Intel-$macAppVersion.dmg")
        if (!image.renameTo(intelImage)) throw GradleException("Cannot name the Intel disk image $intelImage")
    }
}

fun restorePackagedStadeCore(appDirectory: File) {
    val staged = layout.buildDirectory.dir("stadeCoreNativeResources").get().asFile
    restoreVerifiedJarEntries(appDirectory, "Stade Core") { name ->
        staged.resolve(name).takeIf { name.startsWith("stade-core-native/") && it.isFile }?.readBytes()
    }
}

fun isThinMachO(file: File): Boolean =
    file.inputStream().use { it.readNBytes(4) }.contentEquals(byteArrayOf(0xcf.toByte(), 0xfa.toByte(), 0xed.toByte(), 0xfe.toByte()))

fun signUnsignedIntelNatives(app: File) {
    val entitlements = writeUnsignedMacEntitlements()
    val launchers = app.resolve("Contents/MacOS")
    val natives = app.walkTopDown()
        .filter { it.isFile && !Files.isSymbolicLink(it.toPath()) && it.parentFile != launchers && isThinMachO(it) }
        .sortedByDescending { it.path.count { character -> character == File.separatorChar } }
        .toList()
    (natives + app.resolve("Contents/runtime")).forEach { native ->
        val command = listOf("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", "--options", "runtime") +
            (if (native.canExecute()) listOf("--entitlements", entitlements.absolutePath) else emptyList()) + native.absolutePath
        val signer = ProcessBuilder(command).redirectErrorStream(true).start()
        val output = signer.inputStream.bufferedReader().readText()
        if (signer.waitFor() != 0) throw GradleException("Cannot sign ${native.name} in the Intel bundle: $output")
    }
}

fun writeUnsignedMacEntitlements(): File {
    val restricted = listOf("com.apple.application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups")
    var entitlements = project.file("macos/Stade.entitlements").readText()
    restricted.forEach { key ->
        entitlements = entitlements.replace(Regex("\\s*<key>" + Regex.escape(key) + "</key>\\s*<(string|array)>.*?</\\1>", RegexOption.DOT_MATCHES_ALL), "")
    }
    restricted.forEach { key -> if (entitlements.contains(key)) throw GradleException("Cannot drop $key from the unsigned build entitlements") }
    val unsignedEntitlements = layout.buildDirectory.file("macos/unsigned.entitlements").get().asFile
    unsignedEntitlements.parentFile.mkdirs()
    unsignedEntitlements.writeText(entitlements)
    return unsignedEntitlements
}

fun resealUnsignedMacBundle(app: File) {
    val unsignedEntitlements = writeUnsignedMacEntitlements()
    val reseal = ProcessBuilder("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", "--options", "runtime",
        "--entitlements", unsignedEntitlements.absolutePath, app.absolutePath).redirectErrorStream(true).start()
    val output = reseal.inputStream.bufferedReader().readText()
    if (reseal.waitFor() != 0) throw GradleException("Cannot reseal the unsigned macOS bundle: $output")
    val verify = ProcessBuilder("/usr/bin/codesign", "--verify", "--deep", "--strict", app.absolutePath).redirectErrorStream(true).start()
    val verifyOutput = verify.inputStream.bufferedReader().readText()
    if (verify.waitFor() != 0) throw GradleException("The resealed unsigned macOS bundle does not verify: $verifyOutput")
}

fun restoreSignedMacOpus(appDirectory: File) {
    val staged = layout.buildDirectory.dir("opusNative/desktop").get().asFile
    val signed = opusMacDeveloperIdManifest.asFile.readLines().filter { it.isNotBlank() }.associate { line ->
        val parts = line.trim().split(Regex("\\s+"))
        "dev/stade/audio/native/${parts[2]}" to parts[0]
    }
    restoreVerifiedJarEntries(appDirectory, "Opus") { name ->
        val expected = signed[name] ?: return@restoreVerifiedJarEntries null
        val bytes = staged.resolve(name).readBytes()
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        if (actual != expected) throw GradleException("Staged Opus file $name is not the Developer ID signed build")
        bytes
    }
}

fun restoreSignedMacTor(appDirectory: File) {
    val sourceRoot = torBinariesRoot.get().asFile
    val signedPlatforms = torSignedMacArchives.keys.filter { sourceRoot.resolve(it).isDirectory }
    restoreVerifiedJarEntries(appDirectory, "Tor") { name ->
        signedPlatforms.firstOrNull { name.startsWith("tor/$it/") } ?: return@restoreVerifiedJarEntries null
        val source = sourceRoot.resolve(name.removePrefix("tor/"))
        if (source.isFile) source.readBytes() else null
    }
}

fun restoreVerifiedJarEntries(appDirectory: File, label: String, verifiedBytes: (String) -> ByteArray?) {
    appDirectory.listFiles { file -> file.name.endsWith(".jar") }.orEmpty().forEach { jar ->
        val replacements = mutableMapOf<String, ByteArray>()
        ZipFile(jar).use { zip ->
            zip.entries().asSequence().filter { !it.isDirectory }.forEach { entry ->
                val verified = verifiedBytes(entry.name) ?: return@forEach
                val packaged = zip.getInputStream(entry).use { it.readBytes() }
                if (!packaged.contentEquals(verified)) replacements[entry.name] = verified
            }
        }
        if (replacements.isEmpty()) return@forEach
        val rebuilt = File(jar.parentFile, jar.name + ".rebuilt")
        ZipFile(jar).use { zip ->
            ZipOutputStream(rebuilt.outputStream()).use { out ->
                zip.entries().asSequence().forEach { entry ->
                    val data = replacements[entry.name] ?: zip.getInputStream(entry).use { it.readBytes() }
                    val copy = ZipEntry(entry.name)
                    copy.time = entry.time
                    copy.method = entry.method
                    if (entry.method == ZipEntry.STORED) {
                        val crc = CRC32()
                        crc.update(data)
                        copy.size = data.size.toLong()
                        copy.compressedSize = data.size.toLong()
                        copy.crc = crc.value
                    }
                    out.putNextEntry(copy)
                    out.write(data)
                    out.closeEntry()
                }
            }
        }
        ZipFile(rebuilt).use { zip ->
            replacements.forEach { (name, data) ->
                val entry = zip.getEntry(name) ?: throw GradleException("Restored $label entry $name is missing")
                if (!zip.getInputStream(entry).use { it.readBytes() }.contentEquals(data)) {
                    throw GradleException("Restored $label entry $name differs from the verified signed file")
                }
            }
        }
        if (!rebuilt.renameTo(jar)) throw GradleException("Cannot replace ${jar.name} with the restored $label files")
        logger.lifecycle("Restored ${replacements.size} verified $label files in ${jar.name}")
    }
}

val packagingArchitecture: String = System.getProperty("os.arch")
tasks.withType<AbstractJLinkTask>().configureEach {
    inputs.property("packagingArchitecture", packagingArchitecture)
}
tasks.withType<AbstractJPackageTask>().configureEach {
    inputs.property("packagingArchitecture", packagingArchitecture)
}
