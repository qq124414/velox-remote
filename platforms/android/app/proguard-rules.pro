# Velox Remote — ProGuard / R8 Rules
# Keep JNI native bridge class, native methods, and native-to-JVM callback entrypoints.

-keep class com.velox.remote.data.VeloxNativeBridge {
    native <methods>;
    void onNativeClipboardText(java.lang.String);
    void onNativeRumble(int, float, float, int);
    void onNativeCursorUpdate(float, float, boolean, long, int, int, int, int, byte[]);
    *;
}

-keep class com.velox.remote.data.VeloxNativeBridge$* { *; }

-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
