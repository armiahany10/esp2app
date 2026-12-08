# ONNX Runtime (flutter_onnxruntime)
-keep class ai.onnxruntime.** { *; }

# Keep native JNI methods & signatures
-keepattributes *Signature*, *Annotation*
-keepclassmembers class * {
    native <methods>;
}
-keepclassmembernames class * {
    native <methods>;
}
