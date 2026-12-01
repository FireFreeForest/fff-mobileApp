# Keep flutter_local_notifications Gson/reflection models intact in release R8 builds
-keep class com.dexterous.** { *; }
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}
