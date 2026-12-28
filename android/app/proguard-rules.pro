# =====================================================================
# NOTE: Broad "-keep class xxx.** { *; }" rules (androidx, gms, firebase,
# io.flutter) obfuscation 0% wenna hethuwa. Ewa ayin kala.
# Firebase / AndroidX / Flutter / WorkManager ewage own consumer rules
# AAR eka ekka enawa. Meka thiyenne reflection use karana libraries walata.
# =====================================================================

# ---------- Flutter (Play Core deferred components not used) ----------
-dontwarn com.google.android.play.core.**

# ---------- PayHere SDK - DO NOT REMOVE ----------
-keep class lk.payhere.** { *; }
-dontwarn lk.payhere.**

# ---------- flutter_local_notifications (uses Gson reflection) ----------
-keep class com.dexterous.** { *; }
-keepattributes Signature
-keepattributes *Annotation*
-keep class * extends com.google.gson.reflect.TypeToken
-keep,allowobfuscation,allowshrinking class com.google.gson.reflect.TypeToken
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}

# ---------- UCrop (image_cropper) ----------
-keep class com.yalantis.ucrop.** { *; }
-dontwarn com.yalantis.ucrop.**

# ---------- Glide (used by UCrop) ----------
-keep public class * implements com.bumptech.glide.module.GlideModule
-keep class * extends com.bumptech.glide.module.AppGlideModule { <init>(...); }
-keep public enum com.bumptech.glide.load.ImageHeaderParser$** {
    **[] $VALUES;
    public *;
}
-keep class com.bumptech.glide.load.data.ParcelFileDescriptorRewinder$InternalRewinder {
    *** rewind();
}
-dontwarn com.bumptech.glide.**

# ---------- Entry points marked with @Keep ----------
-keepclasseswithmembers class * {
    @androidx.annotation.Keep <methods>;
}

# ---------- Third party warnings ----------
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.**
-dontwarn org.apache.**
-dontwarn com.squareup.**
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.slf4j.**

# ---------- Optimization ----------
-optimizationpasses 5

# ---------- Crash report readability ----------
# Line numbers rakagannawa, source file name eka hide karanawa.
-keepattributes SourceFile,LineNumberTable,Exception
-renamesourcefileattribute SourceFile