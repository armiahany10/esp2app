import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import '../config.dart';
import '../logic/eye_gesture_detector.dart';

enum EyeModelStatus { uninitialized, ready, missing, error }

class EyeDetectionResult {
  final EyeState state;
  final double confidence;
  final String label;
  final double opennessScore;

  const EyeDetectionResult({
    required this.state,
    required this.confidence,
    required this.label,
    this.opennessScore = 0.0,
  });
}

/// Extracted exposure-invariant physical cues and normalized patch from a single near-eye frame.
class EyeFrameFeatures {
  static const int patchWidth = 24;
  static const int patchHeight = 18;
  static const int patchLength = patchWidth * patchHeight;

  final bool isValidFrame;
  final double meanLuma;
  final double stdLuma;
  final double normalizedContrast;
  final double scleraRatio;
  final double darkCoreRatio;
  final double darkVerticalSpread;
  final double rawOpenness;
  final Float32List normalizedPatch;

  const EyeFrameFeatures({
    required this.isValidFrame,
    required this.meanLuma,
    required this.stdLuma,
    required this.normalizedContrast,
    required this.scleraRatio,
    required this.darkCoreRatio,
    required this.darkVerticalSpread,
    required this.rawOpenness,
    required this.normalizedPatch,
  });
}

/// Saved per-user near-eye prototype profile from the 4-second in-app calibration.
class EyeCalibrationProfile {
  final List<double> openPatch;
  final List<double> closedPatch;
  final double openScoreMean;
  final double closedScoreMean;
  final double openMeanLuma;
  final double closedMeanLuma;
  final int rotationDegrees;
  final DateTime calibratedAt;

  const EyeCalibrationProfile({
    required this.openPatch,
    required this.closedPatch,
    required this.openScoreMean,
    required this.closedScoreMean,
    required this.openMeanLuma,
    required this.closedMeanLuma,
    required this.rotationDegrees,
    required this.calibratedAt,
  });

  Map<String, dynamic> toJson() => {
        'openPatch': openPatch,
        'closedPatch': closedPatch,
        'openScoreMean': openScoreMean,
        'closedScoreMean': closedScoreMean,
        'openMeanLuma': openMeanLuma,
        'closedMeanLuma': closedMeanLuma,
        'rotationDegrees': rotationDegrees,
        'calibratedAt': calibratedAt.toIso8601String(),
      };

  String toJsonString() => jsonEncode(toJson());

  static EyeCalibrationProfile? tryFromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;

      final openRaw = decoded['openPatch'];
      final closedRaw = decoded['closedPatch'];
      if (openRaw is! List || closedRaw is! List) return null;
      if (openRaw.length != EyeFrameFeatures.patchLength ||
          closedRaw.length != EyeFrameFeatures.patchLength) {
        return null;
      }

      final openPatch = <double>[];
      for (final v in openRaw) {
        if (v is! num || !v.toDouble().isFinite) return null;
        openPatch.add(v.toDouble());
      }

      final closedPatch = <double>[];
      for (final v in closedRaw) {
        if (v is! num || !v.toDouble().isFinite) return null;
        closedPatch.add(v.toDouble());
      }

      final openScoreMean = decoded['openScoreMean'];
      final closedScoreMean = decoded['closedScoreMean'];
      final openMeanLuma = decoded['openMeanLuma'];
      final closedMeanLuma = decoded['closedMeanLuma'];
      final rotationDegrees = decoded['rotationDegrees'];
      final calibratedAtRaw = decoded['calibratedAt'];

      if (openScoreMean is! num ||
          !openScoreMean.toDouble().isFinite ||
          closedScoreMean is! num ||
          !closedScoreMean.toDouble().isFinite ||
          openMeanLuma is! num ||
          !openMeanLuma.toDouble().isFinite ||
          closedMeanLuma is! num ||
          !closedMeanLuma.toDouble().isFinite ||
          rotationDegrees is! num ||
          !rotationDegrees.toDouble().isFinite) {
        return null;
      }

      final calibratedAt = calibratedAtRaw is String
          ? (DateTime.tryParse(calibratedAtRaw) ?? DateTime.now())
          : DateTime.now();

      return EyeCalibrationProfile(
        openPatch: List<double>.unmodifiable(openPatch),
        closedPatch: List<double>.unmodifiable(closedPatch),
        openScoreMean: openScoreMean.toDouble(),
        closedScoreMean: closedScoreMean.toDouble(),
        openMeanLuma: openMeanLuma.toDouble(),
        closedMeanLuma: closedMeanLuma.toDouble(),
        rotationDegrees: ((rotationDegrees.round() % 360) + 360) % 360,
        calibratedAt: calibratedAt,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Pure-Dart near-eye CV and on-device calibration detector for a glasses-mounted
/// single-eye camera feed.
class EyeDetector {
  static const int _workWidth = 48;
  static const int _workHeight = 36;
  static const int _roiX0 = 4;
  static const int _roiX1 = 44;
  static const int _roiY0 = 3;
  static const int _roiY1 = 33;
  static const int _maxHistoryFrames = 60;

  EyeModelStatus _status = EyeModelStatus.uninitialized;
  String? _errorMessage;
  EyeCalibrationProfile? _calibration;

  final List<double> _recentOpenness = <double>[];
  bool _wasClosed = false;
  bool _disposed = false;

  EyeModelStatus get status => _status;
  String? get errorMessage => _errorMessage;
  bool get isReady => _status == EyeModelStatus.ready;
  bool get isCalibrated => _calibration != null;
  EyeCalibrationProfile? get calibration => _calibration;

  Future<void> init({EyeCalibrationProfile? calibration}) async {
    if (_disposed) return;
    _calibration = calibration;
    _status = EyeModelStatus.ready;
    _errorMessage = null;
    resetRuntimeState();
  }

  void setCalibration(EyeCalibrationProfile? profile) {
    _calibration = profile;
    resetRuntimeState();
  }

  void resetRuntimeState() {
    _recentOpenness.clear();
    _wasClosed = false;
  }

  Future<EyeFrameFeatures?> extractFeatures(
    Uint8List jpegBytes, {
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
  }) async {
    if (_disposed) return null;
    return Isolate.run(
      () => extractFeaturesSync(jpegBytes, rotationDegrees: rotationDegrees),
    );
  }

  /// Extracts physical near-eye cues and a 24x18 normalized patch synchronously.
  static EyeFrameFeatures? extractFeaturesSync(
    Uint8List jpegBytes, {
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
  }) {
    final decoded = img.decodeJpg(jpegBytes);
    if (decoded == null) return null;

    final rot = ((rotationDegrees % 360) + 360) % 360;
    final oriented = rot == 0
        ? decoded
        : img.copyRotate(decoded, angle: rot);

    final resized = (oriented.width == _workWidth &&
            oriented.height == _workHeight)
        ? oriented
        : img.copyResize(
            oriented,
            width: _workWidth,
            height: _workHeight,
            interpolation: img.Interpolation.linear,
          );

    const total = _workWidth * _workHeight;
    final luma = Float32List(total);
    final sat = Float32List(total);

    for (int y = 0; y < _workHeight; y++) {
      final rowOff = y * _workWidth;
      for (int x = 0; x < _workWidth; x++) {
        final p = resized.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final idx = rowOff + x;
        luma[idx] = 0.299 * r + 0.587 * g + 0.114 * b;
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        sat[idx] = maxC > 1.0 ? (maxC - minC) / maxC : 0.0;
      }
    }

    const roiW = _roiX1 - _roiX0;
    const roiH = _roiY1 - _roiY0;
    const roiCount = roiW * roiH;
    final hist = Int32List(256);

    double sumLuma = 0.0;
    double sumSqLuma = 0.0;
    for (int y = _roiY0; y < _roiY1; y++) {
      final rowOff = y * _workWidth;
      for (int x = _roiX0; x < _roiX1; x++) {
        final v = luma[rowOff + x];
        sumLuma += v;
        sumSqLuma += v * v;
        hist[v.round().clamp(0, 255)]++;
      }
    }

    final meanLuma = sumLuma / roiCount;
    final variance = math.max(0.0, (sumSqLuma / roiCount) - meanLuma * meanLuma);
    final stdLuma = math.sqrt(variance);

    final p10 = _percentileFromHist(hist, roiCount, 0.10).toDouble();
    final p50 = _percentileFromHist(hist, roiCount, 0.50).toDouble();
    final p90 = _percentileFromHist(hist, roiCount, 0.90).toDouble();

    final isValidFrame =
        meanLuma >= 16.0 && meanLuma <= 246.0 && stdLuma >= 3.5;

    final normalizedContrast =
        (((p90 - p10) / math.max(p50, 24.0)) / 1.2).clamp(0.0, 1.0);

    final minRise = (22.0 * (p50 / 140.0)).clamp(14.0, 34.0);
    final scleraThresh =
        math.max(135.0, math.max(p50 + minRise, meanLuma + 0.65 * stdLuma));
    final minDrop = (22.0 * (p50 / 140.0)).clamp(12.0, 32.0);
    final darkThresh = math.min(p50 - minDrop, meanLuma - 0.65 * stdLuma);

    int scleraCount = 0;
    int darkCount = 0;
    double sumDarkY = 0.0;
    double sumDarkY2 = 0.0;

    for (int y = _roiY0; y < _roiY1; y++) {
      final rowOff = y * _workWidth;
      for (int x = _roiX0; x < _roiX1; x++) {
        final idx = rowOff + x;
        final v = luma[idx];
        if (v >= scleraThresh && sat[idx] <= 0.18) {
          scleraCount++;
        }
        if (v < darkThresh) {
          darkCount++;
          final dy = y.toDouble();
          sumDarkY += dy;
          sumDarkY2 += dy * dy;
        }
      }
    }

    final scleraRatio = ((scleraCount / roiCount) / 0.25).clamp(0.0, 1.0);
    final darkCoreRatio = ((darkCount / roiCount) / 0.25).clamp(0.0, 1.0);

    double darkVerticalSpread = 0.0;
    if (darkCount >= 15) {
      final meanY = sumDarkY / darkCount;
      final varY = math.max(0.0, (sumDarkY2 / darkCount) - meanY * meanY);
      darkVerticalSpread = (math.sqrt(varY) / 7.5).clamp(0.0, 1.0);
    }

    final rawOpenness = (0.35 * normalizedContrast +
            0.25 * scleraRatio +
            0.20 * darkCoreRatio +
            0.20 * darkVerticalSpread)
        .clamp(0.0, 1.0);

    // 24x18 patch via 2x2 averaging, z-scored and L2-normalized.
    final patch = Float32List(EyeFrameFeatures.patchLength);
    double patchSum = 0.0;
    int pIdx = 0;
    for (int py = 0; py < EyeFrameFeatures.patchHeight; py++) {
      final y0 = py * 2;
      final r0 = y0 * _workWidth;
      final r1 = (y0 + 1) * _workWidth;
      for (int px = 0; px < EyeFrameFeatures.patchWidth; px++) {
        final x0 = px * 2;
        final avg = 0.25 *
            (luma[r0 + x0] +
                luma[r0 + x0 + 1] +
                luma[r1 + x0] +
                luma[r1 + x0 + 1]);
        patch[pIdx++] = avg;
        patchSum += avg;
      }
    }

    final patchMean = patchSum / EyeFrameFeatures.patchLength;
    double patchVarSum = 0.0;
    for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
      final d = patch[i] - patchMean;
      patchVarSum += d * d;
    }
    final patchStd =
        math.sqrt(patchVarSum / EyeFrameFeatures.patchLength) + 1e-5;

    double normSq = 0.0;
    for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
      final z = (patch[i] - patchMean) / patchStd;
      patch[i] = z;
      normSq += z * z;
    }
    final invNorm = normSq > 1e-12 ? 1.0 / math.sqrt(normSq) : 0.0;
    for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
      patch[i] *= invNorm;
    }

    return EyeFrameFeatures(
      isValidFrame: isValidFrame,
      meanLuma: meanLuma,
      stdLuma: stdLuma,
      normalizedContrast: normalizedContrast,
      scleraRatio: scleraRatio,
      darkCoreRatio: darkCoreRatio,
      darkVerticalSpread: darkVerticalSpread,
      rawOpenness: rawOpenness,
      normalizedPatch: patch,
    );
  }

  /// Builds a calibration profile from recorded open and closed feature samples.
  static EyeCalibrationProfile? buildCalibrationProfile({
    required List<EyeFrameFeatures> openSamples,
    required List<EyeFrameFeatures> closedSamples,
    required int rotationDegrees,
  }) {
    final validOpen = openSamples.where((s) => s.isValidFrame).toList();
    final validClosed = closedSamples.where((s) => s.isValidFrame).toList();
    if (validOpen.length < 3 || validClosed.length < 3) {
      return null;
    }

    final openPatch = _averageAndNormalizePatch(validOpen);
    final closedPatch = _averageAndNormalizePatch(validClosed);

    final openScoreMean = validOpen
            .map((s) => s.rawOpenness)
            .reduce((a, b) => a + b) /
        validOpen.length;
    final closedScoreMean = validClosed
            .map((s) => s.rawOpenness)
            .reduce((a, b) => a + b) /
        validClosed.length;
    final openMeanLuma =
        validOpen.map((s) => s.meanLuma).reduce((a, b) => a + b) /
            validOpen.length;
    final closedMeanLuma =
        validClosed.map((s) => s.meanLuma).reduce((a, b) => a + b) /
            validClosed.length;

    return EyeCalibrationProfile(
      openPatch: openPatch,
      closedPatch: closedPatch,
      openScoreMean: openScoreMean,
      closedScoreMean: closedScoreMean,
      openMeanLuma: openMeanLuma,
      closedMeanLuma: closedMeanLuma,
      rotationDegrees: ((rotationDegrees % 360) + 360) % 360,
      calibratedAt: DateTime.now(),
    );
  }

  Future<EyeDetectionResult> detect(
    Uint8List jpegBytes, {
    required double confidenceThreshold,
    int rotationDegrees = AppConfig.defaultEyeRotationDegrees,
    bool enhance = false,
  }) async {
    if (_disposed || !isReady) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Detector offline',
      );
    }

    final features = await extractFeatures(
      jpegBytes,
      rotationDegrees: rotationDegrees,
    );
    if (_disposed) {
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Detector offline',
      );
    }
    if (features == null) {
      _wasClosed = false;
      return const EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'Decode failed',
      );
    }

    return classifyFeatures(
      features,
      confidenceThreshold: confidenceThreshold,
    );
  }

  /// Classifies extracted near-eye features using either the calibrated profile
  /// or the rolling auto-baseline, with Schmitt-trigger hysteresis.
  EyeDetectionResult classifyFeatures(
    EyeFrameFeatures? features, {
    required double confidenceThreshold,
  }) {
    if (features == null || !features.isValidFrame) {
      _wasClosed = false;
      return EyeDetectionResult(
        state: EyeState.unknown,
        confidence: 0.0,
        label: 'No Eye',
        opennessScore: features?.rawOpenness ?? 0.0,
      );
    }

    final double closedProb;
    final cal = _calibration;

    if (cal != null) {
      final simOpen = _dotProduct(features.normalizedPatch, cal.openPatch);
      final simClosed = _dotProduct(features.normalizedPatch, cal.closedPatch);

      if (math.max(simOpen, simClosed) < 0.20 && features.rawOpenness < 0.15) {
        _wasClosed = false;
        return EyeDetectionResult(
          state: EyeState.unknown,
          confidence: 0.0,
          label: 'No Eye',
          opennessScore: features.rawOpenness,
        );
      }

      final patchClosedProb = (0.5 + (simClosed - simOpen) / 0.50).clamp(0.0, 1.0);
      final span = math.max(cal.openScoreMean - cal.closedScoreMean, 0.12);
      final featClosedProb =
          ((cal.openScoreMean - features.rawOpenness) / span).clamp(0.0, 1.0);

      closedProb = (0.55 * featClosedProb + 0.45 * patchClosedProb).clamp(0.0, 1.0);
    } else {
      _recentOpenness.add(features.rawOpenness);
      if (_recentOpenness.length > _maxHistoryFrames) {
        _recentOpenness.removeAt(0);
      }

      final sorted = List<double>.from(_recentOpenness)..sort();
      final p85Idx = ((sorted.length - 1) * 0.85).round().clamp(0, sorted.length - 1);
      final openBaseline = math.max(0.32, sorted[p85Idx]);

      final relativeDrop =
          ((openBaseline - features.rawOpenness) / math.max(openBaseline, 0.25))
              .clamp(0.0, 1.0);
      final absoluteClosed =
          (1.0 - (features.rawOpenness / 0.45).clamp(0.0, 1.0));

      closedProb = (0.65 * relativeDrop + 0.35 * absoluteClosed).clamp(0.0, 1.0);
    }

    final enterThresh = confidenceThreshold.clamp(0.20, 0.85);
    final exitThresh = (enterThresh - 0.10).clamp(0.10, 0.75);
    final isClosed =
        _wasClosed ? (closedProb >= exitThresh) : (closedProb >= enterThresh);
    _wasClosed = isClosed;

    return EyeDetectionResult(
      state: isClosed ? EyeState.closed : EyeState.open,
      confidence: isClosed ? closedProb : (1.0 - closedProb),
      label: isClosed ? 'Closed' : 'Open',
      opennessScore: features.rawOpenness,
    );
  }

  static List<double> _averageAndNormalizePatch(List<EyeFrameFeatures> samples) {
    final acc = List<double>.filled(EyeFrameFeatures.patchLength, 0.0);
    for (final s in samples) {
      for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
        acc[i] += s.normalizedPatch[i];
      }
    }
    double normSq = 0.0;
    for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
      acc[i] /= samples.length;
      normSq += acc[i] * acc[i];
    }
    final invNorm = normSq > 1e-12 ? 1.0 / math.sqrt(normSq) : 0.0;
    for (int i = 0; i < EyeFrameFeatures.patchLength; i++) {
      acc[i] *= invNorm;
    }
    return List<double>.unmodifiable(acc);
  }

  static double _dotProduct(Float32List a, List<double> b) {
    double sum = 0.0;
    for (int i = 0; i < a.length; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }

  static int _percentileFromHist(Int32List hist, int total, double fraction) {
    final target = (total * fraction).round().clamp(1, total);
    int acc = 0;
    for (int i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= target) return i;
    }
    return 255;
  }

  Future<void> dispose() async {
    _disposed = true;
    _recentOpenness.clear();
  }
}
