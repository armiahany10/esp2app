# TensorFlow Lite / LiteRT (tflite_flutter)
-keep class org.tensorflow.lite.** { *; }
-keep class com.google.ai.edge.litert.** { *; }
-keep class com.google.android.gms.tasks.** { *; }

# Keep native JNI methods & signatures
-keepattributes *Signature*, *Annotation*
-keepclassmembers class * {
    native <methods>;
}
-keepclassmembernames class * {
    native <methods>;
}
