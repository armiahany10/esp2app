import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';
import '../config.dart';
import '../logic/eye_gesture_detector.dart';
import '../logic/image_preprocessor.dart';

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

/// Runs the local YOLOv8/YOLO11 TFLite closed-eye model on incoming JPEG frames.
class EyeDetector {
  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;

  EyeModelStatus _status = EyeModelStatus.uninitialized;
  String? _errorMessage;

  List<String> _labels = const ['Closed', 'Open'];
  int _closedIndex = 0;
  int _openIndex = 1;

  List<int> _inputShape = const [1, 320, 320, 3];
  int _inputHeight = 320;
  int _inputWidth = 320;
  bool _isNchw = false;
  TensorType _inputType = TensorType.float32;
  double _inputScale = 1.0;
  int _inputZeroPoint = 0;

  List<int> _outputShape = const [1, 6, 2100];
  TensorType _outputType = TensorType.float32;
  double _outputScale = 1.0;
  int _outputZeroPoint = 0;

  bool _disposed = false;

  EyeModelStatus get status => _status;
  String? get errorMessage => _errorMessage;
  bool get isReady => _status == EyeModelStatus.ready;

  Future<void> init() async {
    if (_disposed) return;

    await _loadLabels();

    try {
      final options = InterpreterOptions()..threads = 2;
      final interpreter = await Interpreter.fromAsset(
        AppConfig.eyeModelAssetPath,
        options: options,
      );

      if (_disposed) {
        interpreter.close();
        return;
      }

      final isolateInterpreter = await IsolateInterpreter.create(
        address: interpreter.address,
      );

      if (_disposed) {
        await isolateInterpreter.close();
        interpreter.close();
        return;
      }

      // Keep _interpreter alive until dispose() so the native handle stays valid
      // for IsolateInterpreter.
      _interpreter = interpreter;
      _isolateInterpreter = isolateInterpreter;

      _inspectTensors(interpreter);
      _status = EyeModelStatus.ready;
      _errorMessage = null;
    } catch (e) {
      final msg = e.toString();
      final lower = msg.toLowerCase();
      if (lower.contains('unable to load asset') ||
          lower.contains('asset') && lower.contains('not found') ||
          lower.contains('could not find asset')) {
        _status = EyeModelStatus.missing;
        _errorMessage =
            'Model file not found at ${AppConfig.eyeModelAssetPath}.';
      } else {
        _status = EyeModelStatus.error;
        _errorMessage = 'Failed to load YOLO model: $msg';
      }
      debugPrint('EyeDetector init: $_errorMessage');
    }
  }

  Future<void> _loadLabels() async {
    try {
      final raw = await rootBundle.loadString(AppConfig.eyeLabelsAssetPath);
      final parsed = raw
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      if (parsed.isNotEmpty) {
        _labels = parsed;
      }
    } catch (e) {
      debugPrint('Using default labels (labels.txt load error: $e)');
    }

    int? closedIdx;
    int? openIdx;
    for (int i = 0; i < _labels.length; i++) {
      final lower = _labels[i].toLowerCase();
      if (closedIdx == null && lower.contains('closed')) {
        closedIdx = i;
      } else if (openIdx == null && lower.contains('open')) {
        openIdx = i;
      }
    }
    _closedIndex = closedIdx ?? 0;
    _openIndex = openIdx ?? (_labels.length > 1 ? 1 : 0);
  }

  void _inspectTensors(Interpreter interpreter) {
    final inTensor = interpreter.getInputTensor(0);
    _inputShape = List<int>.from(inTensor.shape);
    _inputType = inTensor.type;
    _inputScale = inTensor.params.scale;
    _inputZeroPoint = inTensor.params.zeroPoint;

    if (_inputShape.length == 4) {
      // Detect NCHW [1, 3, H, W] vs NHWC [1, H, W, 3]
      if (_inputShape[1] == 3 && _inputShape[3] != 3) {
        _isNchw = true;
        _inputHeight = _inputShape[2];
        _inputWidth = _inputShape[3];
      } else {
        _isNchw = false;
        _inputHeight = _inputShape[1];
        _inputWidth = _inputShape[2];
      }
    }

    final outTensor = interpreter.getOutputTensor(0);
    _outputShape = List<int>.from(outTensor.shape);
    _outputType = outTensor.type;
    _outputScale = outTensor.params.scale;
    _outputZeroPoint = outTensor.params.zeroPoint;
  }

  Future<EyeDetectionResult> detect(
    Uint8List jpegBytes, {
    required double confidenceThreshold,
    bool enhance = true,
  }) async {
    if (_disposed || !isReady || _isolateInterpreter == null) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Model offline',
      );
    }

    final typeKind = switch (_inputType) {
      TensorType.uint8 => 1,
      TensorType.int8 => 2,
      _ => 0,
    };

    final width = _inputWidth;
    final height = _inputHeight;
    final isNchw = _isNchw;
    final scale = _inputScale == 0 ? 1.0 : _inputScale;
    final zeroPoint = _inputZeroPoint;

    final flatInput = await Isolate.run(
      () => _preprocessJpeg(
        jpegBytes,
        width,
        height,
        isNchw,
        typeKind,
        scale,
        zeroPoint,
        enhance,
      ),
    );

    if (flatInput == null || _disposed || _isolateInterpreter == null) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Decode failed',
      );
    }

    final Object input = switch (flatInput) {
      Float32List f => f.reshape(_inputShape),
      Uint8List u => u.reshape(_inputShape),
      Int8List s => s.reshape(_inputShape),
      _ => (flatInput as TypedData),
    };

    final totalOutput = _outputShape.fold<int>(1, (a, b) => a * b);
    final Object output = switch (_outputType) {
      TensorType.uint8 => Uint8List(totalOutput).reshape(_outputShape),
      TensorType.int8 => Int8List(totalOutput).reshape(_outputShape),
      _ => Float32List(totalOutput).reshape(_outputShape),
    };

    await _isolateInterpreter!.run(input, output);

    return _parseOutput(output as List<dynamic>, confidenceThreshold);
  }

  static Object? _preprocessJpeg(
    Uint8List jpegBytes,
    int targetWidth,
    int targetHeight,
    bool isNchw,
    int typeKind,
    double scale,
    int zeroPoint,
    bool enhance,
  ) {
    final decoded = img.decodeJpg(jpegBytes);
    if (decoded == null) return null;

    final resized = (decoded.width == targetWidth && decoded.height == targetHeight)
        ? decoded
        : img.copyResize(
            decoded,
            width: targetWidth,
            height: targetHeight,
            interpolation: img.Interpolation.linear,
          );

    if (enhance) {
      ImagePreprocessor.enhanceEyeImage(resized);
    }

    final pixelCount = targetWidth * targetHeight;
    final total = pixelCount * 3;

    if (typeKind == 1) {
      final buffer = Uint8List(total);
      int idx = 0;
      if (isNchw) {
        for (int y = 0; y < targetHeight; y++) {
          for (int x = 0; x < targetWidth; x++) {
            final p = resized.getPixel(x, y);
            final offset = y * targetWidth + x;
            buffer[offset] = p.r.toInt().clamp(0, 255);
            buffer[pixelCount + offset] = p.g.toInt().clamp(0, 255);
            buffer[2 * pixelCount + offset] = p.b.toInt().clamp(0, 255);
          }
        }
      } else {
        for (int y = 0; y < targetHeight; y++) {
          for (int x = 0; x < targetWidth; x++) {
            final p = resized.getPixel(x, y);
            buffer[idx++] = p.r.toInt().clamp(0, 255);
            buffer[idx++] = p.g.toInt().clamp(0, 255);
            buffer[idx++] = p.b.toInt().clamp(0, 255);
          }
        }
      }
      return buffer;
    }

    if (typeKind == 2) {
      final buffer = Int8List(total);
      int idx = 0;
      if (isNchw) {
        for (int y = 0; y < targetHeight; y++) {
          for (int x = 0; x < targetWidth; x++) {
            final p = resized.getPixel(x, y);
            final offset = y * targetWidth + x;
            buffer[offset] = (((p.r / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
            buffer[pixelCount + offset] =
                (((p.g / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
            buffer[2 * pixelCount + offset] =
                (((p.b / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
          }
        }
      } else {
        for (int y = 0; y < targetHeight; y++) {
          for (int x = 0; x < targetWidth; x++) {
            final p = resized.getPixel(x, y);
            buffer[idx++] = (((p.r / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
            buffer[idx++] = (((p.g / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
            buffer[idx++] = (((p.b / 255.0) / scale) + zeroPoint).round().clamp(-128, 127);
          }
        }
      }
      return buffer;
    }

    final buffer = Float32List(total);
    int idx = 0;
    if (isNchw) {
      for (int y = 0; y < targetHeight; y++) {
        for (int x = 0; x < targetWidth; x++) {
          final p = resized.getPixel(x, y);
          final offset = y * targetWidth + x;
          buffer[offset] = p.r / 255.0;
          buffer[pixelCount + offset] = p.g / 255.0;
          buffer[2 * pixelCount + offset] = p.b / 255.0;
        }
      }
    } else {
      for (int y = 0; y < targetHeight; y++) {
        for (int x = 0; x < targetWidth; x++) {
          final p = resized.getPixel(x, y);
          buffer[idx++] = p.r / 255.0;
          buffer[idx++] = p.g / 255.0;
          buffer[idx++] = p.b / 255.0;
        }
      }
    }
    return buffer;
  }

  double _dequantize(dynamic rawValue) {
    final v = (rawValue as num).toDouble();
    if (_outputType == TensorType.uint8 || _outputType == TensorType.int8) {
      return (v - _outputZeroPoint) * _outputScale;
    }
    return v;
  }

  EyeDetectionResult _parseOutput(
    List<dynamic> output,
    double confidenceThreshold,
  ) {
    double maxClosed = 0.0;
    double maxOpen = 0.0;
    final numClasses = _labels.length;

    if (_outputShape.length == 2) {
      // Classifier output [1, C]
      final row = output[0] as List<dynamic>;
      if (_closedIndex < row.length) {
        maxClosed = _dequantize(row[_closedIndex]);
      }
      if (_openIndex < row.length && _openIndex != _closedIndex) {
        maxOpen = _dequantize(row[_openIndex]);
      }
    } else if (_outputShape.length == 3) {
      final d1 = _outputShape[1];
      final d2 = _outputShape[2];
      final batch = output[0] as List<dynamic>;

      if (d1 == 4 + numClasses && d2 > d1) {
        // Standard Ultralytics YOLOv8/YOLOv11 export: [1, 4 + C, N]
        final closedRowIdx = 4 + _closedIndex;
        final openRowIdx = 4 + _openIndex;
        final closedRow = closedRowIdx < batch.length
            ? batch[closedRowIdx] as List<dynamic>
            : const [];
        final openRow = (openRowIdx < batch.length && _openIndex != _closedIndex)
            ? batch[openRowIdx] as List<dynamic>
            : const [];

        for (int i = 0; i < closedRow.length; i++) {
          final score = _dequantize(closedRow[i]);
          if (score > maxClosed) maxClosed = score;
        }
        for (int i = 0; i < openRow.length; i++) {
          final score = _dequantize(openRow[i]);
          if (score > maxOpen) maxOpen = score;
        }
      } else {
        // Transposed [1, N, 4 + C] or YOLOv5 [1, N, 5 + C]
        final hasObj = d2 >= 5 + numClasses;
        final classOffset = hasObj ? 5 : 4;
        final closedCol = classOffset + _closedIndex;
        final openCol = classOffset + _openIndex;

        for (final item in batch) {
          final row = item as List<dynamic>;
          final obj = hasObj && row.length > 4 ? _dequantize(row[4]) : 1.0;
          if (closedCol < row.length) {
            final score = obj * _dequantize(row[closedCol]);
            if (score > maxClosed) maxClosed = score;
          }
          if (openCol < row.length && _openIndex != _closedIndex) {
            final score = obj * _dequantize(row[openCol]);
            if (score > maxOpen) maxOpen = score;
          }
        }
      }
    }

    maxClosed = maxClosed.clamp(0.0, 1.0);
    maxOpen = maxOpen.clamp(0.0, 1.0);

    if (maxClosed < confidenceThreshold && maxOpen < confidenceThreshold) {
      return EyeDetectionResult(
        state: EyeState.unknown,
        confidence: math.max(maxClosed, maxOpen),
        label: 'No Eye',
      );
    }

    if (maxClosed >= maxOpen) {
      return EyeDetectionResult(
        state: EyeState.closed,
        confidence: maxClosed,
        label: _closedIndex < _labels.length ? _labels[_closedIndex] : 'Closed',
      );
    }

    return EyeDetectionResult(
      state: EyeState.open,
      confidence: maxOpen,
      label: _openIndex < _labels.length ? _labels[_openIndex] : 'Open',
    );
  }

  Future<void> dispose() async {
    _disposed = true;
    await _isolateInterpreter?.close();
    _isolateInterpreter = null;
    _interpreter?.close();
    _interpreter = null;
  }
}
