import 'dart:async';
import 'dart:isolate';
import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../config.dart';
import '../logic/eye_gesture_detector.dart';
import '../logic/image_preprocessor.dart';
import '../logic/text_utils.dart';
import '../models/app_settings.dart';
import '../models/ocr_document.dart';
import '../services/camera_discovery.dart';
import '../services/eye_detector.dart';
import '../services/mjpeg_stream.dart';
import '../services/ocr_service.dart';
import '../services/tts_service.dart';
import '../services/usb_camera_source.dart';

enum ReaderPhase { live, processing, reading }

/// Coordinates dual camera streams, local OCEC single-eye ONNX gestures, OCR, and TTS.
class ReaderController extends ChangeNotifier {
  final MjpegStreamClient eyeStream = MjpegStreamClient();
  final MjpegStreamClient docStream = MjpegStreamClient();
  final CameraDiscoveryService _discovery = CameraDiscoveryService();
  final EyeDetector eyeDetector = EyeDetector();
  final OcrService _ocrService = OcrService();
  final TtsService _ttsService = TtsService();
  final UsbCameraSource _usb = UsbCameraSource();
  final EyeGestureDetector _gestureDetector = EyeGestureDetector(
    longCloseDuration: AppConfig.longCloseDuration,
    shortCloseMin: AppConfig.shortCloseMinDuration,
    closedConfirmDuration: AppConfig.closedConfirmDuration,
    openConfirmDuration: AppConfig.openConfirmDuration,
    unknownCancelDuration: AppConfig.unknownCancelDuration,
    maxFrameStep: AppConfig.maxGestureFrameStep,
  );

  AppSettingsData settings = const AppSettingsData();
  ReaderPhase phase = ReaderPhase.live;

  String? eyeIp;
  String? docIp;
  bool isDiscovering = false;
  bool useUsbDoc = false; // true = document camera is the USB webcam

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
  Duration closedDuration = Duration.zero;
  bool waitingForReopen = false;
  bool isGestureArmed = false;

  OcrDocument document = const OcrDocument.empty();
  int currentParagraphIndex = 0;
  bool lastCaptureHadNoText = false;

  String? errorMessage;
  String? statusBanner;

  Timer? _eyeInferenceTimer;
  Timer? _catchupTimer;
  Timer? _discoveryRetryTimer;
  Timer? _usbTimer;
  Uint8List? _lastUsbFrame;
  bool _inferenceBusy = false;
  int _lastProcessedEyeSeq = -1;
  int _eyeGeneration = 0;
  DateTime? _lastInferenceStartedAt;
  bool _isAppBackgrounded = false;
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

      if (!useUsbDoc &&
          docIp != null &&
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

  void _resetGestureState({bool requireReopen = false, bool? armed}) {
    _gestureDetector.reset(requireReopen: requireReopen, armed: armed);
    holdProgress = 0.0;
    closedDuration = Duration.zero;
    waitingForReopen = requireReopen;
    isGestureArmed = _gestureDetector.isArmed;
  }

  Future<void> rescanCameras() async {
    eyeStream.stop();
    docStream.stop();
    eyeIp = null;
    docIp = null;
    eyeFrame = null;
    _lastProcessedEyeSeq = -1;
    _eyeGeneration++;
    _resetGestureState(armed: false);
    eyeDetector.resetRuntimeState();
    if (phase == ReaderPhase.live) {
      docFrame = null;
    }
    notifyListeners();
    await discoverAndConnect();
  }

  void _onEyeWatchdogTick() {
    if (_disposed || _isAppBackgrounded) return;
    final lastAt = eyeStream.lastFrameAt;
    if (lastAt != null) {
      final age = DateTime.now().difference(lastAt);
      if (age > AppConfig.eyeFrameStaleTimeout) {
        if (_gestureDetector.isClosed ||
            _gestureDetector.isArmed ||
            holdProgress > 0.0 ||
            closedDuration > Duration.zero ||
            waitingForReopen ||
            lastEyeDetection.state != EyeState.unknown) {
          _eyeGeneration++;
          _resetGestureState(armed: false);
          eyeDetector.resetRuntimeState();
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
    if (_disposed || _isAppBackgrounded || _inferenceBusy || !eyeDetector.isReady) {
      return;
    }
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
    final tickGen = _eyeGeneration;

    EyeGesture? triggeredGesture;

    try {
      final detection = await eyeDetector.detect(
        frame,
        confidenceThreshold: settings.confidenceThreshold,
        rotationDegrees: settings.eyeRotationDegrees,
      );
      if (_disposed || _isAppBackgrounded || tickGen != _eyeGeneration) return;

      lastEyeDetection = detection;

      if (phase == ReaderPhase.processing) {
        holdProgress = 0.0;
        closedDuration = Duration.zero;
        waitingForReopen = false;
        notifyListeners();
        return;
      }

      final update = _gestureDetector.update(detection.state);
      holdProgress = update.holdProgress;
      closedDuration = update.closedDuration;
      waitingForReopen = update.waitingForReopen;
      isGestureArmed = update.isArmed;
      triggeredGesture = update.gesture;
      notifyListeners();
    } catch (e) {
      debugPrint('Eye inference tick error: $e');
    } finally {
      _inferenceBusy = false;
    }

    if (_disposed) return;

    if (triggeredGesture == EyeGesture.longClose) {
      if (phase == ReaderPhase.live) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.click);
        unawaited(startReading());
      } else if (phase == ReaderPhase.reading) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.click);
        unawaited(stopReading());
      }
    } else if (triggeredGesture == EyeGesture.shortClose) {
      if (phase == ReaderPhase.reading) {
        HapticFeedback.mediumImpact();
        unawaited(skipParagraph());
      }
    }

    if (!_disposed &&
        !_isAppBackgrounded &&
        eyeStream.frameSeq != _lastProcessedEyeSeq) {
      final elapsed = DateTime.now().difference(_lastInferenceStartedAt!);
      final remaining = AppConfig.eyeInferenceInterval - elapsed;
      if (remaining <= Duration.zero) {
        _maybeRunEyeInference();
      } else {
        _catchupTimer?.cancel();
        _catchupTimer = Timer(remaining, _maybeRunEyeInference);
      }
    }
  }

  Future<void> startReading() async {
    if (_disposed || phase != ReaderPhase.live) return;

    final capturedFrame = useUsbDoc
        ? (_usb.grabJpeg() ?? _lastUsbFrame ?? docFrame)
        : (docStream.lastFrame ?? docFrame);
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
    _stopDocSource();
    phase = ReaderPhase.processing;
    _resetGestureState();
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
        _resetGestureState(
          requireReopen: lastEyeDetection.state == EyeState.closed,
        );
        _startDocSource();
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
      _resetGestureState(
        requireReopen: lastEyeDetection.state == EyeState.closed,
      );
      notifyListeners();

      final spokenLanguage = TextUtils.containsArabic(doc.fullText)
          ? ReadingLanguage.arabic
          : ReadingLanguage.english;
      await _ttsService.configure(
        language: spokenLanguage,
        speechRate: settings.speechRate,
      );
      if (_disposed || sessionId != _readingSessionId) return;
      unawaited(_speakLoop(sessionId));
    } catch (e) {
      if (_disposed || sessionId != _readingSessionId) return;
      errorMessage = e.toString();
      statusBanner = null;
      phase = ReaderPhase.live;
      _resetGestureState(
        requireReopen: lastEyeDetection.state == EyeState.closed,
      );
      _startDocSource();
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

  Future<void> jumpToParagraph(int index) async {
    if (_disposed ||
        phase != ReaderPhase.reading ||
        index < 0 ||
        index >= document.paragraphCount) {
      return;
    }
    final sessionId = ++_readingSessionId;
    await _ttsService.stop();
    if (_disposed ||
        sessionId != _readingSessionId ||
        phase != ReaderPhase.reading) {
      return;
    }
    currentParagraphIndex = index;
    notifyListeners();
    unawaited(_speakLoop(sessionId));
  }

  Future<void> cycleEyeRotation() async {
    if (_disposed) return;
    HapticFeedback.selectionClick();
    final nextRotation = (settings.eyeRotationDegrees + 90) % 360;
    await updateSettings(settings.copyWith(eyeRotationDegrees: nextRotation));
  }

  void onAppPaused() {
    if (_disposed || _isAppBackgrounded) return;
    _isAppBackgrounded = true;
    _catchupTimer?.cancel();
    _eyeGeneration++;
    _resetGestureState(armed: false);
    eyeDetector.resetRuntimeState();
    notifyListeners();
  }

  void onAppResumed() {
    if (_disposed) return;
    _isAppBackgrounded = false;
    _eyeGeneration++;
    _resetGestureState(armed: false);
    eyeDetector.resetRuntimeState();
    notifyListeners();
    if (!isDiscovering && (eyeIp == null || docIp == null)) {
      unawaited(discoverAndConnect());
    }
  }

  Future<void> stopReading() async {
    if (_disposed) return;
    _readingSessionId++;
    await _ttsService.stop();

    statusBanner = null;
    phase = ReaderPhase.live;
    _resetGestureState(
      requireReopen: lastEyeDetection.state == EyeState.closed,
    );

    _startDocSource();
    notifyListeners();
  }

  Future<void> updateSettings(AppSettingsData nextSettings) async {
    final ipsChanged = nextSettings.manualEyeIp != settings.manualEyeIp ||
        nextSettings.manualDocIp != settings.manualDocIp;
    final rotationChanged =
        nextSettings.eyeRotationDegrees != settings.eyeRotationDegrees;
    final thresholdChanged =
        nextSettings.confidenceThreshold != settings.confidenceThreshold;

    settings = nextSettings;
    await settings.save();
    await _ttsService.configure(
      language: settings.language,
      speechRate: settings.speechRate,
    );

    if (rotationChanged || thresholdChanged) {
      _eyeGeneration++;
      _resetGestureState(armed: false);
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

  void _startDocSource() {
    if (useUsbDoc) {
      _startUsbTimer();
    } else if (docIp != null) {
      docStream.start(AppConfig.streamUrl(docIp!));
    }
  }

  void _stopDocSource() {
    docStream.stop();
    _stopUsbTimer();
  }

  void _startUsbTimer() {
    _usbTimer?.cancel();
    _usbTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => _usbTick(),
    );
  }

  void _stopUsbTimer() {
    _usbTimer?.cancel();
    _usbTimer = null;
  }

  void _usbTick() {
    if (_disposed || phase != ReaderPhase.live || !useUsbDoc) return;
    final jpeg = _usb.grabJpeg();
    if (jpeg == null) return;
    _lastUsbFrame = jpeg;
    docFrame = jpeg;
    docStatus = StreamConnectionStatus.streaming;
    notifyListeners();
  }

  /// Switches the document camera between the Wi-Fi ESP32 and a USB webcam.
  Future<void> toggleUsbDoc() async {
    if (_disposed || phase != ReaderPhase.live) return;

    if (!useUsbDoc) {
      try {
        final ok = await _usb.start();
        if (!ok) {
          errorMessage =
              'No USB camera found. Plug it in with an OTG adapter and try again.';
          notifyListeners();
          return;
        }
      } catch (e) {
        errorMessage = 'USB camera error: $e';
        notifyListeners();
        return;
      }
      useUsbDoc = true;
      errorMessage = null;
      docStream.stop();
      docFrame = null;
      _startUsbTimer();
    } else {
      useUsbDoc = false;
      _stopUsbTimer();
      await _usb.stop();
      _lastUsbFrame = null;
      docFrame = null;
      docStatus = StreamConnectionStatus.stopped;
      if (docIp != null) {
        docStream.start(AppConfig.streamUrl(docIp!));
      } else {
        unawaited(discoverAndConnect());
      }
    }
    notifyListeners();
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
    _catchupTimer?.cancel();
    _discoveryRetryTimer?.cancel();
    _usbTimer?.cancel();
    unawaited(_usb.stop());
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
