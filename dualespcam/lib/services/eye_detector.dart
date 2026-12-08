import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;
import '../config.dart';
import '../logic/eye_gesture_detector.dart';
import '../logic/eye_presence_classifier.dart';

enum EyeModelStatus { uninitialized, ready, missing, error }

class EyeDetectionResult {
  final EyeState state;
  final double confidence;
  final String label;

  const EyeDetectionResult({
    required this.state,
    required this.confidence,
    required this.label,
  });
}

/// Persistent worker isolate that decodes, rotates, resizes, and packs JPEG
/// frames into NCHW Float32 buffers without per-frame isolate spawn overhead.
class _PreprocessWorker {
  Isolate? _isolate;
  SendPort? _workerPort;
  ReceivePort? _receivePort;
  Completer<void>? _readyCompleter;
  final Map<
      int,
      Completer<({Float32List tensor, EyePresenceMetrics metrics})?>
  > _pending = {};
  int _nextId = 0;
  bool _closed = false;

  bool get isRunning => !_closed && _workerPort != null;

  Future<void> start() async {
    if (_closed || _workerPort != null) return;
    if (_readyCompleter != null) {
      return _readyCompleter!.future;
    }

    final ready = Completer<void>();
    _readyCompleter = ready;
    final rx = ReceivePort();
    _receivePort = rx;

    rx.listen((dynamic message) {
      if (message is SendPort) {
        _workerPort = message;
        if (!ready.isCompleted) ready.complete();
        return;
      }
      if (message
          is (int, TransferableTypedData?, double, double, double, double, double, double)) {
        final (id, tensorData, meanLuma, stdLuma, meanGx, meanGy, centerVerticalGrad, skinRatio) =
            message;
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (tensorData == null) {
          completer.complete(null);
        } else {
          final tensor = tensorData.materialize().asFloat32List();
          completer.complete((
            tensor: tensor,
            metrics: EyePresenceMetrics(
              meanLuma: meanLuma,
              stdLuma: stdLuma,
              meanGx: meanGx,
              meanGy: meanGy,
              centerVerticalGrad: centerVerticalGrad,
              skinRatio: skinRatio,
            ),
          ));
        }
      }
    });

    try {
      _isolate = await Isolate.spawn(_workerEntry, rx.sendPort);
      await ready.future;
    } catch (e) {
      if (!ready.isCompleted) ready.completeError(e);
      await close();
      rethrow;
    }
  }

  Future<({Float32List tensor, EyePresenceMetrics metrics})?> process(
    Uint8List jpegBytes,
    int rotationDegrees,
  ) async {
    final port = _workerPort;
    if (_closed || port == null) return null;

    final id = _nextId++;
    final completer =
        Completer<({Float32List tensor, EyePresenceMetrics metrics})?>();
    _pending[id] = completer;

    port.send((
      id,
      TransferableTypedData.fromList([jpegBytes]),
      rotationDegrees,
    ));

    return completer.future;
  }

  static void _workerEntry(SendPort mainPort) {
    final workerRx = ReceivePort();
    mainPort.send(workerRx.sendPort);

    workerRx.listen((dynamic message) {
      if (message == null) {
        workerRx.close();
        return;
      }
      if (message is (int, TransferableTypedData, int)) {
        final (id, jpegData, rotationDegrees) = message;
        final jpegBytes = jpegData.materialize().asUint8List();
        final result = EyeDetector.preprocessToNchw(
          jpegBytes,
          rotationDegrees: rotationDegrees,
        );
        if (result == null) {
          mainPort.send((id, null, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0));
        } else {
          final m = result.metrics;
          mainPort.send((
            id,
            TransferableTypedData.fromList([result.tensor]),
            m.meanLuma,
            m.stdLuma,
            m.meanGx,
            m.meanGy,
            m.centerVerticalGrad,
            m.skinRatio,
          ));
        }
      }
    });
  }

  Future<void> close() async {
    _closed = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.complete(null);
    }
    _pending.clear();
    _workerPort?.send(null);
    _workerPort = null;
    _receivePort?.close();
    _receivePort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }
}

/// Runs the local single-eye PINTO0309/OCEC ONNX classifier (`ocec_s.onnx`)
/// on incoming rotated JPEG frames from the eye ESP32-CAM.
class EyeDetector {
  static const int inputWidth = 40;
  static const int inputHeight = 24;
  static const List<int> inputShape = [1, 3, inputHeight, inputWidth];

  final OnnxRuntime _ort = OnnxRuntime();
  final _PreprocessWorker _worker = _PreprocessWorker();
  OrtSession? _session;
  String _inputName = 'images';
  String _outputName = 'prob_open';

  EyeModelStatus _status = EyeModelStatus.uninitialized;
  String? _errorMessage;
  double? _smoothedProbOpen;
  bool _wasClosed = false;
  bool _disposed = false;

  EyeModelStatus get status => _status;
  String? get errorMessage => _errorMessage;
  bool get isReady => _status == EyeModelStatus.ready;

  Future<void> init() async {
    if (_disposed) return;

    try {
      final session = await _ort.createSessionFromAsset(
        AppConfig.eyeModelAssetPath,
        options: OrtSessionOptions(intraOpNumThreads: 2),
      );

      if (_disposed) {
        await session.close();
        return;
      }

      try {
        await _worker.start();
      } catch (e) {
        debugPrint('EyeDetector worker start warning (will fallback): $e');
      }

      if (_disposed) {
        await _worker.close();
        await session.close();
        return;
      }

      _session = session;
      _inputName = session.inputNames.isNotEmpty
          ? session.inputNames.first
          : 'images';
      _outputName = session.outputNames.isNotEmpty
          ? session.outputNames.first
          : 'prob_open';
      _status = EyeModelStatus.ready;
      _errorMessage = null;
      resetRuntimeState();
    } catch (e) {
      final msg = e.toString();
      final lower = msg.toLowerCase();
      if (lower.contains('unable to load asset') ||
          (lower.contains('asset') && lower.contains('not found')) ||
          lower.contains('could not find asset')) {
        _status = EyeModelStatus.missing;
        _errorMessage =
            'Model file not found at ${AppConfig.eyeModelAssetPath}.';
      } else {
        _status = EyeModelStatus.error;
        _errorMessage = 'Failed to load OCEC ONNX model: $msg';
      }
      debugPrint('EyeDetector init: $_errorMessage');
    }
  }

  void resetRuntimeState() {
    _smoothedProbOpen = null;
    _wasClosed = false;
  }

  /// Decodes a JPEG frame, rotates it clockwise by [rotationDegrees], center-crops
  /// to the 5:3 (40x24) aspect ratio to avoid distortion, resizes to 40x24 (W x H),
  /// packs RGB pixels into an NCHW `[1, 3, 24, 40]` float32 tensor, and extracts
  /// Stage 1 CV eye-presence metrics.
  static ({
    Float32List tensor,
    EyePresenceMetrics metrics,
  })? preprocessToNchw(
    Uint8List jpegBytes, {
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
  }) {
    final decoded = img.decodeJpg(jpegBytes);
    if (decoded == null) return null;

    final rot = ((rotationDegrees % 360) + 360) % 360;
    final oriented = rot == 0
        ? decoded
        : img.copyRotate(decoded, angle: rot);

    const targetAspect = inputWidth / inputHeight;
    final srcW = oriented.width;
    final srcH = oriented.height;
    if (srcW <= 0 || srcH <= 0) return null;

    final srcAspect = srcW / srcH;
    int cropX = 0;
    int cropY = 0;
    int cropW = srcW;
    int cropH = srcH;
    if (srcAspect > targetAspect) {
      cropW = (srcH * targetAspect).round().clamp(1, srcW);
      cropX = (srcW - cropW) ~/ 2;
    } else if (srcAspect < targetAspect) {
      cropH = (srcW / targetAspect).round().clamp(1, srcH);
      cropY = (srcH - cropH) ~/ 2;
    }

    final cropped = (cropW == srcW && cropH == srcH)
        ? oriented
        : img.copyCrop(
            oriented,
            x: cropX,
            y: cropY,
            width: cropW,
            height: cropH,
          );

    final resized = (cropped.width == inputWidth &&
            cropped.height == inputHeight)
        ? cropped
        : img.copyResize(
            cropped,
            width: inputWidth,
            height: inputHeight,
            interpolation: img.Interpolation.linear,
          );

    const planeSize = inputWidth * inputHeight;
    final buffer = Float32List(3 * planeSize);

    for (int y = 0; y < inputHeight; y++) {
      for (int x = 0; x < inputWidth; x++) {
        final p = resized.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final offset = y * inputWidth + x;

        buffer[offset] = (r / 255.0).clamp(0.0, 1.0);
        buffer[planeSize + offset] = (g / 255.0).clamp(0.0, 1.0);
        buffer[2 * planeSize + offset] = (b / 255.0).clamp(0.0, 1.0);
      }
    }

    final metrics = EyePresenceClassifier.extractMetricsFromNchw(
      buffer,
      width: inputWidth,
      height: inputHeight,
    );

    return (tensor: buffer, metrics: metrics);
  }

  /// Maps OCEC's `prob_open` output (`0.0 = closed`, `1.0 = open`) to an
  /// [EyeDetectionResult] using EMA smoothing and Schmitt-trigger hysteresis.
  EyeDetectionResult classifyProbOpen(
    double probOpen, {
    required double confidenceThreshold,
    bool useSmoothing = true,
  }) {
    final clamped = probOpen.clamp(0.0, 1.0);
    final double effectiveOpen;
    if (useSmoothing) {
      const alpha = AppConfig.probOpenEmaAlpha;
      _smoothedProbOpen = _smoothedProbOpen == null
          ? clamped
          : (alpha * clamped + (1.0 - alpha) * _smoothedProbOpen!);
      effectiveOpen = _smoothedProbOpen!;
    } else {
      effectiveOpen = clamped;
    }

    final probClosed = 1.0 - effectiveOpen;

    final enterThresh = confidenceThreshold.clamp(0.20, 0.85);
    final exitThresh = (enterThresh - 0.06).clamp(0.10, 0.79);
    final isClosed =
        _wasClosed ? (probClosed >= exitThresh) : (probClosed >= enterThresh);
    _wasClosed = isClosed;

    return EyeDetectionResult(
      state: isClosed ? EyeState.closed : EyeState.open,
      confidence: isClosed ? probClosed : effectiveOpen,
      label: isClosed ? 'Closed' : 'Open',
    );
  }

  Future<EyeDetectionResult> detect(
    Uint8List jpegBytes, {
    required double confidenceThreshold,
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
  }) async {
    if (_disposed || !isReady || _session == null) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Model offline',
      );
    }

    final pre = _worker.isRunning
        ? await _worker.process(jpegBytes, rotationDegrees)
        : await Isolate.run(
            () => preprocessToNchw(jpegBytes, rotationDegrees: rotationDegrees),
          );

    if (_disposed || _session == null) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Model offline',
      );
    }

    if (pre == null) {
      resetRuntimeState();
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Decode failed',
      );
    }

    final presence = EyePresenceClassifier.classify(pre.metrics);
    if (!presence.isEye) {
      resetRuntimeState();
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'No Eye',
      );
    }

    OrtValue? inputTensor;
    Map<String, OrtValue>? outputs;
    try {
      inputTensor = await OrtValue.fromList(pre.tensor, inputShape);
      outputs = await _session!.run({_inputName: inputTensor});
      final outTensor = outputs[_outputName] ?? outputs.values.first;
      final flat = await outTensor.asFlattenedList();
      if (flat.isEmpty) {
        resetRuntimeState();
        return const EyeDetectionResult(
          state: EyeState.unknown,
          confidence: 0.0,
          label: 'No Output',
        );
      }
      final probOpen = (flat.first as num).toDouble();
      return classifyProbOpen(
        probOpen,
        confidenceThreshold: confidenceThreshold,
      );
    } finally {
      await inputTensor?.dispose();
      if (outputs != null) {
        for (final tensor in outputs.values) {
          await tensor.dispose();
        }
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await _worker.close();
    await _session?.close();
    _session = null;
  }
}
