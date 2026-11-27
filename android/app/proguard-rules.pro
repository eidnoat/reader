-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class uniffi.** { *; }
-keepclassmembers class com.eidnoat.reader.ui.reader.** {
    @android.webkit.JavascriptInterface <methods>;
}
-dontwarn java.awt.**
