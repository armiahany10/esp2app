import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../models/app_settings.dart';

/// Text-to-speech wrapper with reliable completion and immediate cancellation.
class TtsService {
  final FlutterTts _tts = FlutterTts();
  Completer<void>? _speakCompleter;
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;

    await _tts.awaitSpeakCompletion(false);

    _tts.setCompletionHandler(_completeActive);
    _tts.setCancelHandler(_completeActive);
    _tts.setErrorHandler((dynamic msg) {
      debugPrint('TTS error: $msg');
      _completeActive();
    });

    _initialized = true;
  }

  void _completeActive() {
    final completer = _speakCompleter;
    _speakCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  Future<void> configure({
    required ReadingLanguage language,
    required double speechRate,
  }) async {
    await init();

    try {
      final primaryAvailable = await _tts.isLanguageAvailable(language.ttsLocale);
      if (primaryAvailable == true) {
        await _tts.setLanguage(language.ttsLocale);
      } else {
        await _tts.setLanguage(language.ttsFallbackLocale);
      }
    } catch (e) {
      debugPrint('Failed to set TTS language: $e');
    }

    try {
      await _tts.setSpeechRate(speechRate.clamp(0.20, 1.0));
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
    } catch (e) {
      debugPrint('Failed to configure TTS parameters: $e');
    }
  }

  Future<void> speak(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    await init();
    _completeActive();

    final completer = Completer<void>();
    _speakCompleter = completer;

    try {
      final result = await _tts.speak(trimmed);
      if (result != 1 && !completer.isCompleted) {
        _completeActive();
      }
    } catch (e) {
      debugPrint('TTS speak failed: $e');
      _completeActive();
    }

    return completer.future;
  }

  Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (e) {
      debugPrint('TTS stop error: $e');
    } finally {
      _completeActive();
    }
  }

  Future<void> dispose() async {
    await stop();
  }
}
