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

/// Coordinates dual camera streams, local OCEC single-eye ONNX gestures, OCR, and TTS.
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
    closedConfirmFrames: AppConfig.closedConfirmFrames,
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

  Timer? _eyeInferenceTimer;
  Timer? _discoveryRetryTimer;
  bool _inferenceBusy = false;
  int _lastProcessedEyeSeq = -1;
  DateTime? _lastInferenceStartedAt;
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
    await eyeDetector.init();

    _subscriptions.add(
      eyeStream.frameStream.listen((frame) {
        if (_disposed) return;
        eyeFrame = frame;
        notifyListeners();
        _maybeRunEyeInference();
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
      const Duration(milliseconds: 120),
      (_) => _onEyeWatchdogTick(),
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
    _lastProcessedEyeSeq = -1;
    holdProgress = 0.0;
    _gestureDetector.reset();
    eyeDetector.resetRuntimeState();
    if (phase == ReaderPhase.live) {
      docFrame = null;
    }
    notifyListeners();
    await discoverAndConnect();
  }

  void _onEyeWatchdogTick() {
    if (_disposed) return;
    final lastAt = eyeStream.lastFrameAt;
    if (lastAt != null) {
      final age = DateTime.now().difference(lastAt);
      if (age > AppConfig.eyeFrameStaleTimeout) {
        if (_gestureDetector.isClosed ||
            holdProgress > 0.0 ||
            lastEyeDetection.state != EyeState.unknown) {
          _gestureDetector.reset();
          eyeDetector.resetRuntimeState();
          holdProgress = 0.0;
          lastEyeDetection = const EyeDetectionResult(
            state: EyeState.unknown,
            confidence: 0.0,
            label: 'Stream stalled',
          );
          notifyListeners();
        }
        return;
      }
    }
    _maybeRunEyeInference();
  }

  void _maybeRunEyeInference() {
    if (_disposed || _inferenceBusy || !eyeDetector.isReady) return;
    if (eyeStream.lastFrame == null ||
        eyeStream.frameSeq == _lastProcessedEyeSeq) {
      return;
    }
    final startedAt = _lastInferenceStartedAt;
    if (startedAt != null &&
        DateTime.now().difference(startedAt) < AppConfig.eyeInferenceInterval) {
      return;
    }
    unawaited(_runEyeTick());
  }

  Future<void> _runEyeTick() async {
    if (_disposed || _inferenceBusy) return;
    if (!eyeDetector.isReady) return;
    final frame = eyeStream.lastFrame;
    final seq = eyeStream.frameSeq;
    if (frame == null || seq == _lastProcessedEyeSeq) return;

    _inferenceBusy = true;
    _lastProcessedEyeSeq = seq;
    _lastInferenceStartedAt = DateTime.now();

    EyeGesture? triggeredGesture;
    final phaseAtTick = phase;

    try {
      final detection = await eyeDetector.detect(
        frame,
        confidenceThreshold: settings.confidenceThreshold,
        rotationDegrees: settings.eyeRotationDegrees,
      );
      if (_disposed) return;

      lastEyeDetection = detection;

      if (phase == ReaderPhase.processing) {
        holdProgress = 0.0;
        notifyListeners();
        return;
      }

      final update = _gestureDetector.update(detection.state);
      holdProgress = update.holdProgress;
      triggeredGesture = update.gesture;
      notifyListeners();
    } catch (e) {
      debugPrint('Eye inference tick error: $e');
    } finally {
      _inferenceBusy = false;
    }

    if (_disposed || triggeredGesture == null) return;

    if (triggeredGesture == EyeGesture.longClose) {
      if (phaseAtTick == ReaderPhase.live) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.click);
        unawaited(startReading());
      } else if (phaseAtTick == ReaderPhase.reading) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.click);
        unawaited(stopReading());
      }
    } else if (triggeredGesture == EyeGesture.shortClose) {
      if (phaseAtTick == ReaderPhase.reading) {
        HapticFeedback.mediumImpact();
        unawaited(skipParagraph());
      }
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
        _gestureDetector.reset(
          requireReopen: lastEyeDetection.state == EyeState.closed,
        );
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
      _gestureDetector.reset(
        requireReopen: lastEyeDetection.state == EyeState.closed,
      );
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
      _gestureDetector.reset(
        requireReopen: lastEyeDetection.state == EyeState.closed,
      );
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
    _gestureDetector.reset(
      requireReopen: lastEyeDetection.state == EyeState.closed,
    );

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
      eyeDetector.resetRuntimeState();
    }

    notifyListeners();

    if (ipsChanged) {
      await rescanCameras();
    }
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
