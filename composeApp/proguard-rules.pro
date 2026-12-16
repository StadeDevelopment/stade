# =============================================================================
# Stade – Release ProGuard / R8 Kuralları
# =============================================================================

# --------------------------------------------------------------------------
# 1. Android / AndroidX temel keep'ler
# --------------------------------------------------------------------------
-keep public class * extends android.app.Activity
-keep public class * extends android.app.Application
-keep public class * extends android.app.Service
-keep public class * extends android.content.BroadcastReceiver
-keep public class * extends android.content.ContentProvider
-keep public class * extends android.view.View
-keepclassmembers class * extends android.app.Activity {
    public void *(android.view.View);
}
-keepclassmembers class * implements android.os.Parcelable {
    public static final android.os.Parcelable$Creator CREATOR;
}
-keepclassmembers enum * {
    public static **[] values();
    public static ** valueOf(java.lang.String);
}

# --------------------------------------------------------------------------
# 2. Kotlin
# --------------------------------------------------------------------------
-keep class kotlin.Metadata { *; }
-keep class kotlin.reflect.** { *; }
-keepclassmembers class **$WhenMappings { <fields>; }
-keepclassmembers class kotlin.Lazy { <methods>; }
-dontwarn kotlin.**
-dontnote kotlin.**

# --------------------------------------------------------------------------
# 3. Kotlin Coroutines
# --------------------------------------------------------------------------
-keepclassmembernames class kotlinx.** {
    volatile <fields>;
}
-keepclassmembers class kotlinx.coroutines.** {
    volatile <fields>;
}
-keep class kotlinx.coroutines.android.** { *; }
-dontwarn kotlinx.coroutines.**

# --------------------------------------------------------------------------
# 4. Kotlin Serialization
# --------------------------------------------------------------------------
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class dev.stade.**$$serializer { *; }
-keepclassmembers class dev.stade.** {
    *** Companion;
}
-keepclasseswithmembers class dev.stade.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep @kotlinx.serialization.Serializable class * { *; }
-dontwarn kotlinx.serialization.**

# --------------------------------------------------------------------------
# 5. Jetpack Compose
# --------------------------------------------------------------------------
-keep class androidx.compose.** { *; }
-keepclassmembers class androidx.compose.** { *; }
-dontwarn androidx.compose.**
# Compose compiler metadata
-keep @androidx.compose.runtime.Composable class *
-keepattributes RuntimeVisibleAnnotations

# --------------------------------------------------------------------------
# 6. BouncyCastle (Şifreleme – hiçbir şeyi obfuscate etme)
# --------------------------------------------------------------------------
-keep class org.bouncycastle.** { *; }
-keepclassmembers class org.bouncycastle.** { *; }
-dontwarn org.bouncycastle.**
-dontnote org.bouncycastle.**
# JCA / JCE provider kaydı için reflection gerekli
-keep class org.bouncycastle.jce.provider.BouncyCastleProvider { *; }
-keep class org.bouncycastle.pqc.** { *; }
-keep class org.bouncycastle.crypto.** { *; }

# --------------------------------------------------------------------------
# 7. SQLDelight
# --------------------------------------------------------------------------
-keep class dev.stade.db.** { *; }
-keep class app.cash.sqldelight.** { *; }
-keepclassmembers class app.cash.sqldelight.** { *; }
-dontwarn app.cash.sqldelight.**
-dontnote app.cash.sqldelight.**

# --------------------------------------------------------------------------
# 8. Ktor Network
# --------------------------------------------------------------------------
-keep class io.ktor.** { *; }
-keepclassmembers class io.ktor.** { *; }
-dontwarn io.ktor.**
-dontnote io.ktor.**

# --------------------------------------------------------------------------
# 9. ZXing (QR kodlar)
# --------------------------------------------------------------------------
-keep class com.google.zxing.** { *; }
-keepclassmembers class com.google.zxing.** { *; }
-dontwarn com.google.zxing.**

# --------------------------------------------------------------------------
# 10. Kotlinx DateTime
# --------------------------------------------------------------------------
-keep class kotlinx.datetime.** { *; }
-dontwarn kotlinx.datetime.**

# --------------------------------------------------------------------------
# 11. SLF4J (sadece bağımlılık, uyarıları bastır)
# --------------------------------------------------------------------------
-dontwarn org.slf4j.**
-dontnote org.slf4j.**

# --------------------------------------------------------------------------
# 12. Uygulamaya özel keep'ler
#     Vault / SecretStore şifreleme altyapısı: reflection/JCA üzerinden
#     erişildiği için tam korunmalı.
# --------------------------------------------------------------------------
-keep class dev.stade.AppContainer { *; }
-keep class dev.stade.BootContext { *; }
-keep class dev.stade.security.** { *; }
-keep class dev.stade.crypto.** { *; }
-keep class dev.stade.identity.** { *; }
-keep class dev.stade.transport.** { *; }

# Entry point sınıfları
-keep class dev.stade.MainActivity { *; }
-keep class dev.stade.StadeApplication { *; }
-keep class dev.stade.service.StadeService { *; }

# --------------------------------------------------------------------------
# 13. Genel güvenli varsayılanlar
# --------------------------------------------------------------------------
# Stack trace'lerin okunabilir kalması için satır numaralarını koru
-keepattributes SourceFile, LineNumberTable
-renamesourcefileattribute SourceFile

# Yansıma (reflection) ile erişilen sınıflar için genel kural
-keepattributes Signature
-keepattributes Exceptions

# JNI metotları
-keepclasseswithmembernames class * {
    native <methods>;
}

# --------------------------------------------------------------------------
# 14. Proguard'ın kendi uyarı bastırmaları
# --------------------------------------------------------------------------
-dontwarn javax.annotation.**
-dontwarn sun.misc.**
-dontwarn java.lang.instrument.**
-dontwarn edu.umd.cs.findbugs.**

# java.lang.ProcessHandle Java 9+ API'sidir; Android'de bulunmaz.
# EmbeddedTorManager masaüstü (JVM) kodunda kullanır; Android'de çağrılmaz.
-dontwarn java.lang.ProcessHandle
-dontwarn java.lang.ProcessHandle$Info


-keep class com.sun.jna.Callback { *; }
-keep class com.sun.jna.Callback$UncaughtExceptionHandler { *; }
-keep class com.sun.jna.CallbackReference { *; }
-keep class com.sun.jna.CallbackReference$AttachOptions { *; }
-keep class com.sun.jna.FromNativeConverter { *; }
-keep class com.sun.jna.IntegerType { *; }
-keep class com.sun.jna.JNIEnv { *; }
-keep class com.sun.jna.LastErrorException { *; }
-keep class com.sun.jna.Native {
    <fields>;
    static void dispose();
    static java.lang.String toString(...);
    static com.sun.jna.Library load(...);
    static byte[] getBytes(...);
    static char[] toCharArray(java.lang.String);
    static *** fromNative(...);
    static java.lang.Class nativeType(java.lang.Class);
    static java.lang.Object toNative(...);
    static long open(java.lang.String);
    static void detach(boolean);
}
-keep class com.sun.jna.Native$ffi_callback { *; }
-keep class com.sun.jna.NativeMapped { *; }
-keep class com.sun.jna.Pointer { *; }
-keep class com.sun.jna.PointerType { *; }
-keep class com.sun.jna.Structure { *; }
-keep class com.sun.jna.Structure$ByValue { *; }
-keep class com.sun.jna.** { *; }
-dontwarn java.awt.Component
-dontwarn java.awt.GraphicsEnvironment
-dontwarn java.awt.HeadlessException
-dontwarn java.awt.Window
-keep class com.sun.jna.Structure$FFIType$FFITypes { *; }
-keep class com.sun.jna.ToNativeConverter { *; }
-keep class com.sun.jna.WString { *; }
-keep @interface com.sun.jna.Structure$FieldOrder
-keep,allowobfuscation,allowshrinking @com.sun.jna.Structure$FieldOrder class *
-keepclassmembers class * extends com.sun.jna.Structure {
    public <fields>;
    public <init>();
}
-keepclassmembers interface * extends com.sun.jna.Callback {
    <methods>;
}
-keepclassmembers class * implements com.sun.jna.Callback {
    <methods>;
}
