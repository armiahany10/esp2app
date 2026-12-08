import 'dart:async';
import 'dart:isolate';
import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../config.dart';
import '../logic/eye_gesture_detector.dart';
import '../logic/image_preprocessor.dart';
import '../models/app_settings.dart';
import '../models/ocr_document.dart';
import '../services/camera_discovery.dart';
import '../services/eye_detector.dart';
import '../services/mjpeg_stream.dart';
import '../services/ocr_service.dart';
import '../services/tts_service.dart';

enum ReaderPhase { live, processing, reading }

/// Coordinates dual camera streams, near-eye CV gestures, OCR, and TTS.
class ReaderController extends ChangeNotifier {
  final MjpegStreamClient eyeStream = MjpegStreamClient();
  final MjpegStreamClient docStream = MjpegStreamClient();
  final CameraDiscoveryService _discovery = CameraDiscoveryService();
  final EyeDetector eyeDetector = EyeDetector();
  final OcrService _ocrService = OcrService();
  final TtsService _ttsService = TtsService();
  final EyeGestureDetector _gestureDetector = EyeGestureDetector(
    longCloseDuration: AppConfig.longCloseDuration,
    shortCloseMin: AppConfig.shortCloseMinDuration,
    shortCloseMax: AppConfig.shortCloseMaxDuration,
    openConfirmFrames: AppConfig.openConfirmFrames,
  );

  AppSettingsData settings = const AppSettingsData();
  ReaderPhase phase = ReaderPhase.live;

  String? eyeIp;
  String? docIp;
  bool isDiscovering = false;

  Uint8List? eyeFrame;
  Uint8List? docFrame;
  StreamConnectionStatus eyeStatus = StreamConnectionStatus.stopped;
  StreamConnectionStatus docStatus = StreamConnectionStatus.stopped;

  EyeDetectionResult lastEyeDetection = const EyeDetectionResult(
    state: EyeState.unknown,
    confidence: 0.0,
    label: 'Waiting',
  );
  double holdProgress = 0.0;

  OcrDocument document = const OcrDocument.empty();
  int currentParagraphIndex = 0;
  bool lastCaptureHadNoText = false;

  String? errorMessage;
  String? statusBanner;

  bool isCalibrating = false;
  String? calibrationPrompt;
  double calibrationProgress = 0.0;
  bool get isEyeCalibrated => eyeDetector.isCalibrated;

  Timer? _eyeInferenceTimer;
  Timer? _discoveryRetryTimer;
  bool _inferenceBusy = false;
  bool _disposed = false;
  int _readingSessionId = 0;

  final List<StreamSubscription<dynamic>> _subscriptions = [];

  Future<void> init() async {
    try {
      await WakelockPlus.enable();
    } catch (e) {
      debugPrint('Wakelock enable failed: $e');
    }

    settings = await AppSettingsData.load();
    await _ttsService.configure(
      language: settings.language,
      speechRate: settings.speechRate,
    );
    final savedCalJson = await AppSettingsData.loadEyeCalibration();
    final savedCal = EyeCalibrationProfile.tryFromJsonString(savedCalJson);
    await eyeDetector.init(calibration: savedCal);

    _subscriptions.add(
      eyeStream.frameStream.listen((frame) {
        if (_disposed) return;
        eyeFrame = frame;
        notifyListeners();
      }),
    );

    _subscriptions.add(
      eyeStream.statusStream.listen((status) {
        if (_disposed) return;
        eyeStatus = status;
        notifyListeners();
      }),
    );

    _subscriptions.add(
      docStream.frameStream.listen((frame) {
        if (_disposed || phase != ReaderPhase.live) return;
        docFrame = frame;
        notifyListeners();
      }),
    );

    _subscriptions.add(
      docStream.statusStream.listen((status) {
        if (_disposed) return;
        docStatus = status;
        notifyListeners();
      }),
    );

    notifyListeners();

    await discoverAndConnect();

    _eyeInferenceTimer = Timer.periodic(
      AppConfig.eyeInferenceInterval,
      (_) => _runEyeTick(),
    );

    _discoveryRetryTimer = Timer.periodic(
      AppConfig.discoveryRetryInterval,
      (_) {
        if (!_disposed && !isDiscovering && (eyeIp == null || docIp == null)) {
          discoverAndConnect();
        }
      },
    );
  }

  Future<void> discoverAndConnect() async {
    if (_disposed || isDiscovering) return;
    isDiscovering = true;
    notifyListeners();

    try {
      final lastKnown = await AppSettingsData.loadLastKnownIps();
      final result = await _discovery.discover(
        manualEyeIp: settings.manualEyeIp,
        manualDocIp: settings.manualDocIp,
        lastEyeIp: lastKnown.eyeIp,
        lastDocIp: lastKnown.docIp,
      );

      if (_disposed) return;

      final prevEyeIp = eyeIp;
      final prevDocIp = docIp;

      if (result.eyeIp != null) eyeIp = result.eyeIp;
      if (result.docIp != null) docIp = result.docIp;

      if (eyeIp != null &&
          (prevEyeIp != eyeIp ||
              eyeStream.status == StreamConnectionStatus.stopped)) {
        eyeStream.start(AppConfig.streamUrl(eyeIp!));
      }

      if (docIp != null &&
          phase == ReaderPhase.live &&
          (prevDocIp != docIp ||
              docStream.status == StreamConnectionStatus.stopped)) {
        docStream.start(AppConfig.streamUrl(docIp!));
      }
    } catch (e) {
      debugPrint('Discovery error: $e');
    } finally {
      isDiscovering = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> rescanCameras() async {
    eyeStream.stop();
    docStream.stop();
    eyeIp = null;
    docIp = null;
    eyeFrame = null;
    if (phase == ReaderPhase.live) {
      docFrame = null;
    }
    notifyListeners();
    await discoverAndConnect();
  }

  Future<void> _runEyeTick() async {
    if (_disposed || _inferenceBusy || isCalibrating) return;
    if (!eyeDetector.isReady) return;
    final frame = eyeStream.lastFrame;
    if (frame == null) return;

    _inferenceBusy = true;
    try {
      final detection = await eyeDetector.detect(
        frame,
        confidenceThreshold: settings.confidenceThreshold,
        rotationDegrees: settings.eyeRotationDegrees,
      );
      if (_disposed || isCalibrating) return;

      lastEyeDetection = detection;

      if (phase == ReaderPhase.processing) {
        holdProgress = 0.0;
        notifyListeners();
        return;
      }

      final update = _gestureDetector.update(detection.state);
      holdProgress = update.holdProgress;
      notifyListeners();

      if (update.gesture == EyeGesture.longClose) {
        if (phase == ReaderPhase.live) {
          HapticFeedback.heavyImpact();
          SystemSound.play(SystemSoundType.click);
          await startReading();
        } else if (phase == ReaderPhase.reading) {
          HapticFeedback.heavyImpact();
          SystemSound.play(SystemSoundType.click);
          await stopReading();
        }
      } else if (update.gesture == EyeGesture.shortClose) {
        if (phase == ReaderPhase.reading) {
          HapticFeedback.mediumImpact();
          await skipParagraph();
        }
      }
    } catch (e) {
      debugPrint('Eye inference tick error: $e');
    } finally {
      _inferenceBusy = false;
    }
  }

  Future<void> startReading() async {
    if (_disposed || phase != ReaderPhase.live) return;

    final capturedFrame = docStream.lastFrame ?? docFrame;
    if (capturedFrame == null) {
      errorMessage = 'No document frame available yet. Check the doc camera.';
      notifyListeners();
      return;
    }

    errorMessage = null;
    lastCaptureHadNoText = false;
    statusBanner = settings.enhanceImages
        ? 'Enhancing & reading page...'
        : 'Reading page with OCR...';
    docFrame = capturedFrame;
    docStream.stop();
    phase = ReaderPhase.processing;
    holdProgress = 0.0;
    final sessionId = ++_readingSessionId;
    notifyListeners();

    try {
      Uint8List ocrBytes = capturedFrame;
      if (settings.enhanceImages) {
        ocrBytes = await Isolate.run(
          () => ImagePreprocessor.enhanceDocumentForOcr(capturedFrame),
        );
        if (_disposed || sessionId != _readingSessionId) return;
        docFrame = ocrBytes;
        notifyListeners();
      }

      final doc = await _ocrService.recognizeDocument(
        jpegBytes: ocrBytes,
        apiKey: settings.ocrApiKey,
        language: settings.language,
      );

      if (_disposed || sessionId != _readingSessionId) return;

      if (!doc.hasContent) {
        document = doc;
        currentParagraphIndex = 0;
        lastCaptureHadNoText = true;
        statusBanner = null;
        phase = ReaderPhase.live;
        _gestureDetector.reset(requireReopen: _gestureDetector.isClosed);
        if (docIp != null) {
          docStream.start(AppConfig.streamUrl(docIp!));
        }
        notifyListeners();

        await _ttsService.configure(
          language: settings.language,
          speechRate: settings.speechRate,
        );
        if (_disposed || sessionId != _readingSessionId) return;
        final noTextMsg = settings.language == ReadingLanguage.arabic
            ? 'لا يوجد نص'
            : 'No text found';
        unawaited(_ttsService.speak(noTextMsg));
        return;
      }

      document = doc;
      currentParagraphIndex = 0;
      statusBanner = null;
      phase = ReaderPhase.reading;

      // Require eye reopening before accepting the next gesture if still closed.
      _gestureDetector.reset(requireReopen: _gestureDetector.isClosed);
      notifyListeners();

      await _ttsService.configure(
        language: settings.language,
        speechRate: settings.speechRate,
      );
      if (_disposed || sessionId != _readingSessionId) return;
      unawaited(_speakLoop(sessionId));
    } catch (e) {
      if (_disposed || sessionId != _readingSessionId) return;
      errorMessage = e.toString();
      statusBanner = null;
      phase = ReaderPhase.live;
      _gestureDetector.reset(requireReopen: _gestureDetector.isClosed);
      if (docIp != null) {
        docStream.start(AppConfig.streamUrl(docIp!));
      }
      notifyListeners();
    }
  }

  Future<void> _speakLoop(int sessionId) async {
    while (!_disposed &&
        sessionId == _readingSessionId &&
        phase == ReaderPhase.reading &&
        currentParagraphIndex < document.paragraphCount) {
      final text = document.paragraphs[currentParagraphIndex];
      notifyListeners();

      await _ttsService.speak(text);

      if (_disposed ||
          sessionId != _readingSessionId ||
          phase != ReaderPhase.reading) {
        return;
      }

      currentParagraphIndex++;
    }

    if (!_disposed &&
        sessionId == _readingSessionId &&
        phase == ReaderPhase.reading) {
      await stopReading();
    }
  }

  Future<void> skipParagraph() async {
    if (_disposed || phase != ReaderPhase.reading) return;
    if (currentParagraphIndex + 1 >= document.paragraphCount) {
      await stopReading();
      return;
    }
    await _ttsService.stop();
  }

  Future<void> stopReading() async {
    if (_disposed) return;
    _readingSessionId++;
    await _ttsService.stop();

    statusBanner = null;
    phase = ReaderPhase.live;
    holdProgress = 0.0;
    _gestureDetector.reset(requireReopen: _gestureDetector.isClosed);

    if (docIp != null) {
      docStream.start(AppConfig.streamUrl(docIp!));
    }
    notifyListeners();
  }

  Future<void> updateSettings(AppSettingsData nextSettings) async {
    final ipsChanged = nextSettings.manualEyeIp != settings.manualEyeIp ||
        nextSettings.manualDocIp != settings.manualDocIp;
    final rotationChanged =
        nextSettings.eyeRotationDegrees != settings.eyeRotationDegrees;

    settings = nextSettings;
    await settings.save();
    await _ttsService.configure(
      language: settings.language,
      speechRate: settings.speechRate,
    );

    if (rotationChanged) {
      final cal = eyeDetector.calibration;
      if (cal != null && cal.rotationDegrees != settings.eyeRotationDegrees) {
        await resetEyeCalibration();
      } else {
        eyeDetector.resetRuntimeState();
      }
    }

    notifyListeners();

    if (ipsChanged) {
      await rescanCameras();
    }
  }

  Future<bool> calibrateEye() async {
    if (_disposed || isCalibrating || phase == ReaderPhase.processing) {
      return false;
    }
    if (eyeStream.lastFrame == null) {
      errorMessage = 'No eye camera frame yet. Connect the eye camera first.';
      notifyListeners();
      return false;
    }

    isCalibrating = true;
    errorMessage = null;
    holdProgress = 0.0;
    calibrationProgress = 0.0;
    calibrationPrompt = 'Keep eye OPEN (look normally)...';
    _gestureDetector.reset();
    notifyListeners();

    try {
      final openSamples = <EyeFrameFeatures>[];
      final closedSamples = <EyeFrameFeatures>[];
      final sampleInterval = AppConfig.calibrationSampleInterval;
      final openSteps = (AppConfig.calibrationOpenDuration.inMilliseconds /
              sampleInterval.inMilliseconds)
          .ceil();
      final closedSteps = (AppConfig.calibrationClosedDuration.inMilliseconds /
              sampleInterval.inMilliseconds)
          .ceil();

      for (int i = 0; i < openSteps; i++) {
        if (_disposed) return false;
        final frame = eyeStream.lastFrame;
        if (frame != null) {
          final features = await eyeDetector.extractFeatures(
            frame,
            rotationDegrees: settings.eyeRotationDegrees,
          );
          if (features != null) openSamples.add(features);
        }
        calibrationProgress = ((i + 1) / openSteps) * 0.45;
        notifyListeners();
        await Future<void>.delayed(sampleInterval);
      }

      if (_disposed) return false;
      HapticFeedback.mediumImpact();
      calibrationPrompt = 'Now CLOSE your eye...';
      calibrationProgress = 0.50;
      notifyListeners();
      await Future<void>.delayed(AppConfig.calibrationSettleDuration);

      for (int i = 0; i < closedSteps; i++) {
        if (_disposed) return false;
        final frame = eyeStream.lastFrame;
        if (frame != null) {
          final features = await eyeDetector.extractFeatures(
            frame,
            rotationDegrees: settings.eyeRotationDegrees,
          );
          if (features != null) closedSamples.add(features);
        }
        calibrationProgress = 0.50 + ((i + 1) / closedSteps) * 0.50;
        notifyListeners();
        await Future<void>.delayed(sampleInterval);
      }

      if (_disposed) return false;
      final profile = EyeDetector.buildCalibrationProfile(
        openSamples: openSamples,
        closedSamples: closedSamples,
        rotationDegrees: settings.eyeRotationDegrees,
      );

      if (profile == null) {
        errorMessage =
            'Calibration failed: eye camera frames were unclear. Try again with good lighting.';
        return false;
      }

      eyeDetector.setCalibration(profile);
      await AppSettingsData.saveEyeCalibration(profile.toJsonString());
      HapticFeedback.heavyImpact();
      _gestureDetector.reset(requireReopen: true);
      return true;
    } catch (e) {
      if (!_disposed) {
        errorMessage = 'Calibration error: $e';
      }
      return false;
    } finally {
      isCalibrating = false;
      calibrationPrompt = null;
      calibrationProgress = 0.0;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> resetEyeCalibration() async {
    if (_disposed) return;
    eyeDetector.setCalibration(null);
    await AppSettingsData.saveEyeCalibration(null);
    notifyListeners();
  }

  Future<void> openHotspotSettings() async {
    try {
      await AppSettings.openAppSettings(
        type: AppSettingsType.hotspot,
        asAnotherTask: true,
      );
    } catch (_) {
      try {
        await AppSettings.openAppSettings(
          type: AppSettingsType.wifi,
          asAnotherTask: true,
        );
      } catch (e) {
        debugPrint('Failed to open hotspot/wifi settings: $e');
      }
    }
  }

  void clearError() {
    errorMessage = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _readingSessionId++;
    _eyeInferenceTimer?.cancel();
    _discoveryRetryTimer?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    eyeStream.dispose();
    docStream.dispose();
    _ttsService.dispose();
    eyeDetector.dispose();
    WakelockPlus.disable().catchError((_) {});
    super.dispose();
  }
}
