import 'dart:math' as math;
import 'dart:typed_data';
import '../config.dart';

/// Physical image cues extracted from the center-cropped `40x24` eye patch.
class EyePresenceMetrics {
  final double meanLuma;
  final double stdLuma;
  final double meanGx;
  final double meanGy;
  final double centerVerticalGrad;
  final double skinRatio;

  const EyePresenceMetrics({
    required this.meanLuma,
    required this.stdLuma,
    required this.meanGx,
    required this.meanGy,
    required this.centerVerticalGrad,
    required this.skinRatio,
  });

  double get horizontalEdgeRatio => meanGy / (meanGx + meanGy + 1e-6);
}

/// Output of Stage 1 CV eye-presence classification.
class EyePresenceResult {
  final bool isEye;
  final String reason;
  final EyePresenceMetrics metrics;

  const EyePresenceResult({
    required this.isEye,
    required this.reason,
    required this.metrics,
  });
}

/// Stage 1 CV classifier that determines whether a frame actually contains an
/// eye (skin surround + central horizontal eyelid/iris structure) before
/// Stage 2 (`ocec_s.onnx`) classifies `Open` vs `Closed`.
class EyePresenceClassifier {
  EyePresenceClassifier._();

  /// Computes brightness, contrast, BT.601 YCbCr skin ratio, and directional
  /// gradient cues from an NCHW `[1, 3, height, width]` `[0..1]` RGB buffer.
  static EyePresenceMetrics extractMetricsFromNchw(
    Float32List nchwRgb, {
    required int width,
    required int height,
  }) {
    final planeSize = width * height;
    if (planeSize <= 0 || nchwRgb.length < 3 * planeSize) {
      return const EyePresenceMetrics(
        meanLuma: 0.0,
        stdLuma: 0.0,
        meanGx: 0.0,
        meanGy: 0.0,
        centerVerticalGrad: 0.0,
        skinRatio: 0.0,
      );
    }

    final luma = Float32List(planeSize);
    double sumLuma = 0.0;
    int skinCount = 0;

    for (int i = 0; i < planeSize; i++) {
      final r = nchwRgb[i] * 255.0;
      final g = nchwRgb[planeSize + i] * 255.0;
      final b = nchwRgb[2 * planeSize + i] * 255.0;

      final y = 0.299 * r + 0.587 * g + 0.114 * b;
      final cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.500000 * b;
      final cr = 128.0 + 0.500000 * r - 0.418688 * g - 0.081312 * b;

      luma[i] = y;
      sumLuma += y;

      if (cb >= 75.0 && cb <= 130.0 && cr >= 130.0 && cr <= 178.0 && y >= 25.0) {
        skinCount++;
      }
    }

    final meanLuma = sumLuma / planeSize;
    double sumSq = 0.0;
    for (int i = 0; i < planeSize; i++) {
      final diff = luma[i] - meanLuma;
      sumSq += diff * diff;
    }
    final stdLuma = math.sqrt(sumSq / planeSize);

    double sumGx = 0.0;
    if (width > 1) {
      for (int r = 0; r < height; r++) {
        final rowOffset = r * width;
        for (int c = 1; c < width; c++) {
          sumGx += (luma[rowOffset + c] - luma[rowOffset + c - 1]).abs();
        }
      }
    }
    final meanGx = width > 1 ? sumGx / (height * (width - 1)) : 0.0;

    double sumGy = 0.0;
    if (height > 1) {
      for (int r = 1; r < height; r++) {
        final rowOffset = r * width;
        final prevOffset = (r - 1) * width;
        for (int c = 0; c < width; c++) {
          sumGy += (luma[rowOffset + c] - luma[prevOffset + c]).abs();
        }
      }
    }
    final meanGy = height > 1 ? sumGy / ((height - 1) * width) : 0.0;

    final yStart = math.max(1, (height * 0.20).floor());
    final yEnd = math.min(height, (height * 0.80).ceil());
    final xStart = math.max(0, (width * 0.15).floor());
    final xEnd = math.min(width, (width * 0.85).ceil());

    double sumCenterGy = 0.0;
    int centerCount = 0;
    for (int r = yStart; r < yEnd; r++) {
      final rowOffset = r * width;
      final prevOffset = (r - 1) * width;
      for (int c = xStart; c < xEnd; c++) {
        sumCenterGy += (luma[rowOffset + c] - luma[prevOffset + c]).abs();
        centerCount++;
      }
    }
    final centerVerticalGrad =
        centerCount > 0 ? sumCenterGy / centerCount : 0.0;

    return EyePresenceMetrics(
      meanLuma: meanLuma,
      stdLuma: stdLuma,
      meanGx: meanGx,
      meanGy: meanGy,
      centerVerticalGrad: centerVerticalGrad,
      skinRatio: skinCount / planeSize,
    );
  }

  /// Classifies whether [m] represents a plausible close-up eye frame.
  static EyePresenceResult classify(EyePresenceMetrics m) {
    if (m.meanLuma < AppConfig.minEyeLuma) {
      return EyePresenceResult(isEye: false, reason: 'Too dark', metrics: m);
    }
    if (m.meanLuma > AppConfig.maxEyeLuma) {
      return EyePresenceResult(isEye: false, reason: 'Too bright', metrics: m);
    }
    if (m.stdLuma < AppConfig.minEyeLumaStd) {
      return EyePresenceResult(isEye: false, reason: 'Flat surface', metrics: m);
    }
    if (m.skinRatio < AppConfig.minEyeSkinRatio) {
      return EyePresenceResult(isEye: false, reason: 'No skin tone', metrics: m);
    }
    if (m.centerVerticalGrad < AppConfig.minEyeCenterVerticalGrad) {
      return EyePresenceResult(isEye: false, reason: 'No eye detail', metrics: m);
    }
    if (m.horizontalEdgeRatio < AppConfig.minEyeHorizontalEdgeRatio) {
      return EyePresenceResult(isEye: false, reason: 'Non-eye edges', metrics: m);
    }
    return EyePresenceResult(isEye: true, reason: 'Eye', metrics: m);
  }
}
