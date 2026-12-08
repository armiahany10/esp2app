import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;
import '../config.dart';
import '../logic/eye_gesture_detector.dart';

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

/// Runs the local single-eye PINTO0309/OCEC ONNX classifier (`ocec_s.onnx`)
/// on incoming rotated JPEG frames from the eye ESP32-CAM.
class EyeDetector {
  static const int inputWidth = 40;
  static const int inputHeight = 24;
  static const List<int> inputShape = [1, 3, inputHeight, inputWidth];

  final OnnxRuntime _ort = OnnxRuntime();
  OrtSession? _session;
  String _inputName = 'images';
  String _outputName = 'prob_open';

  EyeModelStatus _status = EyeModelStatus.uninitialized;
  String? _errorMessage;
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

      _session = session;
      _inputName = session.inputNames.isNotEmpty
          ? session.inputNames.first
          : 'images';
      _outputName = session.outputNames.isNotEmpty
          ? session.outputNames.first
          : 'prob_open';
      _status = EyeModelStatus.ready;
      _errorMessage = null;
      _wasClosed = false;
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
    _wasClosed = false;
  }

  /// Decodes a JPEG frame, rotates it clockwise by [rotationDegrees], resizes to
  /// 40x24 (W x H), and packs RGB pixels into an NCHW `[1, 3, 24, 40]` float32 tensor.
  static ({Float32List tensor, double meanLuma})? preprocessToNchw(
    Uint8List jpegBytes, {
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
  }) {
    final decoded = img.decodeJpg(jpegBytes);
    if (decoded == null) return null;

    final rot = ((rotationDegrees % 360) + 360) % 360;
    final oriented = rot == 0
        ? decoded
        : img.copyRotate(decoded, angle: rot);

    final resized = (oriented.width == inputWidth &&
            oriented.height == inputHeight)
        ? oriented
        : img.copyResize(
            oriented,
            width: inputWidth,
            height: inputHeight,
            interpolation: img.Interpolation.linear,
          );

    const planeSize = inputWidth * inputHeight;
    final buffer = Float32List(3 * planeSize);
    double sumLuma = 0.0;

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

        sumLuma += 0.299 * r + 0.587 * g + 0.114 * b;
      }
    }

    return (tensor: buffer, meanLuma: sumLuma / planeSize);
  }

  /// Maps OCEC's `prob_open` output (`0.0 = closed`, `1.0 = open`) to an
  /// [EyeDetectionResult] with Schmitt-trigger hysteresis.
  EyeDetectionResult classifyProbOpen(
    double probOpen, {
    required double confidenceThreshold,
  }) {
    final clampedOpen = probOpen.clamp(0.0, 1.0);
    final probClosed = 1.0 - clampedOpen;

    final enterThresh = confidenceThreshold.clamp(0.20, 0.85);
    final exitThresh = (enterThresh - 0.06).clamp(0.10, 0.79);
    final isClosed =
        _wasClosed ? (probClosed >= exitThresh) : (probClosed >= enterThresh);
    _wasClosed = isClosed;

    return EyeDetectionResult(
      state: isClosed ? EyeState.closed : EyeState.open,
      confidence: isClosed ? probClosed : clampedOpen,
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

    final pre = await Isolate.run(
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
      _wasClosed = false;
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Decode failed',
      );
    }

    if (pre.meanLuma < 8.0 || pre.meanLuma > 250.0) {
      _wasClosed = false;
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
        _wasClosed = false;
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
    await _session?.close();
    _session = null;
  }
}
