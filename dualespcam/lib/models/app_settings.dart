import 'package:shared_preferences/shared_preferences.dart';
import '../config.dart';

enum ReadingLanguage {
  english,
  arabic;

  String get code => switch (this) {
        ReadingLanguage.english => 'en',
        ReadingLanguage.arabic => 'ar',
      };

  String get displayName => switch (this) {
        ReadingLanguage.english => 'English',
        ReadingLanguage.arabic => 'العربية (Arabic)',
      };

  String get ocrLanguage => switch (this) {
        ReadingLanguage.english => 'eng',
        ReadingLanguage.arabic => 'auto',
      };

  String get ttsLocale => switch (this) {
        ReadingLanguage.english => 'en-US',
        ReadingLanguage.arabic => 'ar-SA',
      };

  String get ttsFallbackLocale => switch (this) {
        ReadingLanguage.english => 'en',
        ReadingLanguage.arabic => 'ar',
      };

  bool get isRtl => this == ReadingLanguage.arabic;

  static ReadingLanguage fromCode(String? code) {
    if (code == 'ar') return ReadingLanguage.arabic;
    return ReadingLanguage.english;
  }
}

/// Persistent user settings for OCR, TTS, detection, and optional manual IPs.
class AppSettingsData {
  static const String _keyLanguage = 'reading_language';
  static const String _keyOcrApiKey = 'ocr_api_key';
  static const String _keyManualEyeIp = 'manual_eye_ip';
  static const String _keyManualDocIp = 'manual_doc_ip';
  static const String _keyConfidence = 'eye_confidence_threshold';
  static const String _keySpeechRate = 'tts_speech_rate';
  static const String _keyEnhanceImages = 'enhance_images';
  static const String _keyLastEyeIp = 'last_eye_ip';
  static const String _keyLastDocIp = 'last_doc_ip';
  static const String _keyEyeRotation = 'eye_rotation_degrees';
  static const String _keyEyeCalibration = 'eye_calibration_profile';

  final ReadingLanguage language;
  final String ocrApiKey;
  final String manualEyeIp;
  final String manualDocIp;
  final double confidenceThreshold;
  final double speechRate;
  final bool enhanceImages;
  final int eyeRotationDegrees;

  const AppSettingsData({
    this.language = ReadingLanguage.english,
    this.ocrApiKey = AppConfig.defaultOcrApiKey,
    this.manualEyeIp = '',
    this.manualDocIp = '',
    this.confidenceThreshold = AppConfig.defaultConfidence,
    this.speechRate = AppConfig.defaultSpeechRate,
    this.enhanceImages = true,
    this.eyeRotationDegrees = AppConfig.defaultEyeRotationDegrees,
  });

  static int sanitizeRotation(int? deg) {
    final norm = ((deg ?? AppConfig.defaultEyeRotationDegrees) % 360 + 360) % 360;
    return switch (norm) {
      0 || 90 || 180 || 270 => norm,
      _ => AppConfig.defaultEyeRotationDegrees,
    };
  }

  AppSettingsData copyWith({
    ReadingLanguage? language,
    String? ocrApiKey,
    String? manualEyeIp,
    String? manualDocIp,
    double? confidenceThreshold,
    double? speechRate,
    bool? enhanceImages,
    int? eyeRotationDegrees,
  }) {
    return AppSettingsData(
      language: language ?? this.language,
      ocrApiKey: ocrApiKey ?? this.ocrApiKey,
      manualEyeIp: manualEyeIp ?? this.manualEyeIp,
      manualDocIp: manualDocIp ?? this.manualDocIp,
      confidenceThreshold: confidenceThreshold ?? this.confidenceThreshold,
      speechRate: speechRate ?? this.speechRate,
      enhanceImages: enhanceImages ?? this.enhanceImages,
      eyeRotationDegrees: eyeRotationDegrees != null
          ? sanitizeRotation(eyeRotationDegrees)
          : this.eyeRotationDegrees,
    );
  }

  static Future<AppSettingsData> load() async {
    final prefs = await SharedPreferences.getInstance();
    final savedKey = prefs.getString(_keyOcrApiKey);
    return AppSettingsData(
      language: ReadingLanguage.fromCode(prefs.getString(_keyLanguage)),
      ocrApiKey: (savedKey != null && savedKey.trim().isNotEmpty)
          ? savedKey.trim()
          : AppConfig.defaultOcrApiKey,
      manualEyeIp: prefs.getString(_keyManualEyeIp) ?? '',
      manualDocIp: prefs.getString(_keyManualDocIp) ?? '',
      confidenceThreshold:
          (prefs.getDouble(_keyConfidence) ?? AppConfig.defaultConfidence)
              .clamp(0.20, 0.85),
      speechRate: (prefs.getDouble(_keySpeechRate) ?? AppConfig.defaultSpeechRate)
          .clamp(0.25, 0.85),
      enhanceImages: prefs.getBool(_keyEnhanceImages) ?? true,
      eyeRotationDegrees: sanitizeRotation(prefs.getInt(_keyEyeRotation)),
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLanguage, language.code);
    await prefs.setString(
      _keyOcrApiKey,
      ocrApiKey.trim().isEmpty ? AppConfig.defaultOcrApiKey : ocrApiKey.trim(),
    );
    await prefs.setString(_keyManualEyeIp, manualEyeIp.trim());
    await prefs.setString(_keyManualDocIp, manualDocIp.trim());
    await prefs.setDouble(_keyConfidence, confidenceThreshold);
    await prefs.setDouble(_keySpeechRate, speechRate);
    await prefs.setBool(_keyEnhanceImages, enhanceImages);
    await prefs.setInt(_keyEyeRotation, sanitizeRotation(eyeRotationDegrees));
  }

  static Future<String?> loadEyeCalibration() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_keyEyeCalibration);
    return (raw != null && raw.trim().isNotEmpty) ? raw : null;
  }

  static Future<void> saveEyeCalibration(String? json) async {
    final prefs = await SharedPreferences.getInstance();
    if (json == null || json.trim().isEmpty) {
      await prefs.remove(_keyEyeCalibration);
    } else {
      await prefs.setString(_keyEyeCalibration, json);
    }
  }

  static Future<void> saveLastKnownIps({String? eyeIp, String? docIp}) async {
    final prefs = await SharedPreferences.getInstance();
    if (eyeIp != null && eyeIp.trim().isNotEmpty) {
      await prefs.setString(_keyLastEyeIp, eyeIp.trim());
    }
    if (docIp != null && docIp.trim().isNotEmpty) {
      await prefs.setString(_keyLastDocIp, docIp.trim());
    }
  }

  static Future<({String? eyeIp, String? docIp})> loadLastKnownIps() async {
    final prefs = await SharedPreferences.getInstance();
    final eye = prefs.getString(_keyLastEyeIp);
    final doc = prefs.getString(_keyLastDocIp);
    return (
      eyeIp: (eye != null && eye.trim().isNotEmpty) ? eye.trim() : null,
      docIp: (doc != null && doc.trim().isNotEmpty) ? doc.trim() : null,
    );
  }
}
