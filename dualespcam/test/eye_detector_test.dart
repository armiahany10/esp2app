import 'dart:math' as math;
import 'dart:typed_data';
import 'package:dualespcam/config.dart';
import 'package:dualespcam/logic/eye_gesture_detector.dart';
import 'package:dualespcam/services/eye_detector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List makeSyntheticOpenEyeJpeg({
  bool rotated90 = true,
  double brightnessScale = 1.0,
}) {
  // Build horizontal eye in 240x320 (if rotated90, so rotating 90 deg CW yields 320x240)
  // or directly 320x240 if not rotated90.
  final int w = 320;
  final int h = 240;
  final horizontal = img.Image(width: w, height: h);

  final cx = w / 2.0;
  final cy = h / 2.0;

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      // Warm skin background with slight radial vignette
      final nx = (x - cx) / 135.0;
      final ny = (y - cy) / 95.0;
      double r = 188.0 - 18.0 * (nx * nx + ny * ny);
      double g = 152.0 - 15.0 * (nx * nx + ny * ny);
      double b = 132.0 - 12.0 * (nx * nx + ny * ny);

      // Almond sclera region
      final eyeX = (x - cx) / 95.0;
      final eyeY = (y - cy) / 60.0;
      if (eyeX * eyeX + eyeY * eyeY < 1.0) {
        r = 228.0;
        g = 228.0;
        b = 226.0;
      }

      // Iris
      final dx = x - cx;
      final dy = y - cy;
      final dist = math.sqrt(dx * dx + dy * dy);
      if (dist < 48.0) {
        r = 68.0;
        g = 76.0;
        b = 64.0;
      }

      // Pupil + specular dot
      if (dist < 22.0) {
        r = 22.0;
        g = 22.0;
        b = 22.0;
      }
      if ((dx + 8) * (dx + 8) + (dy + 8) * (dy + 8) < 25.0) {
        r = 235.0;
        g = 235.0;
        b = 235.0;
      }

      // Upper & lower lash crease
      if (eyeX.abs() < 0.95 && (eyeY + 0.85).abs() < 0.08) {
        r = 55.0;
        g = 45.0;
        b = 40.0;
      }

      horizontal.setPixelRgb(
        x,
        y,
        (r * brightnessScale).round().clamp(0, 255),
        (g * brightnessScale).round().clamp(0, 255),
        (b * brightnessScale).round().clamp(0, 255),
      );
    }
  }

  final blurred = img.gaussianBlur(horizontal, radius: 3);
  final output = rotated90 ? img.copyRotate(blurred, angle: 270) : blurred;
  return Uint8List.fromList(img.encodeJpg(output, quality: 88));
}

Uint8List makeSyntheticClosedEyeJpeg({
  bool rotated90 = true,
  double brightnessScale = 1.0,
}) {
  const w = 320;
  const h = 240;
  final horizontal = img.Image(width: w, height: h);
  final cx = w / 2.0;
  final cy = h / 2.0;

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final nx = (x - cx) / 140.0;
      final ny = (y - cy) / 100.0;
      double r = 186.0 - 16.0 * (nx * nx + ny * ny);
      double g = 150.0 - 14.0 * (nx * nx + ny * ny);
      double b = 130.0 - 12.0 * (nx * nx + ny * ny);

      // Thin horizontal closed-eyelid lash crease
      final dx = (x - cx) / 92.0;
      final creaseY = cy + 12.0 + 10.0 * (dx * dx);
      if (dx.abs() < 1.0 && (y - creaseY).abs() < 4.5) {
        r = 95.0;
        g = 76.0;
        b = 68.0;
      }

      horizontal.setPixelRgb(
        x,
        y,
        (r * brightnessScale).round().clamp(0, 255),
        (g * brightnessScale).round().clamp(0, 255),
        (b * brightnessScale).round().clamp(0, 255),
      );
    }
  }

  final blurred = img.gaussianBlur(horizontal, radius: 3);
  final output = rotated90 ? img.copyRotate(blurred, angle: 270) : blurred;
  return Uint8List.fromList(img.encodeJpg(output, quality: 88));
}

Uint8List makeBlankJpeg(int r, int g, int b) {
  final image = img.Image(width: 320, height: 240);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodeJpg(image, quality: 85));
}

void main() {
  group('EyeDetector near-eye CV & calibration', () {
    test('Auto-Baseline detects open vs closed across brightness shifts', () async {
      final detector = EyeDetector();
      await detector.init();

      final openFrame = makeSyntheticOpenEyeJpeg(rotated90: true);
      final closedFrame = makeSyntheticClosedEyeJpeg(rotated90: true);
      final dimOpenFrame =
          makeSyntheticOpenEyeJpeg(rotated90: true, brightnessScale: 0.78);
      final brightClosedFrame =
          makeSyntheticClosedEyeJpeg(rotated90: true, brightnessScale: 1.15);

      // Prime baseline with a few open frames
      for (int i = 0; i < 4; i++) {
        final res = await detector.detect(
          openFrame,
          confidenceThreshold: AppConfig.defaultConfidence,
          rotationDegrees: 90,
        );
        expect(res.state, EyeState.open);
      }

      final closedRes = await detector.detect(
        closedFrame,
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(closedRes.state, EyeState.closed);

      final dimOpenRes = await detector.detect(
        dimOpenFrame,
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(dimOpenRes.state, EyeState.open);

      final brightClosedRes = await detector.detect(
        brightClosedFrame,
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(brightClosedRes.state, EyeState.closed);

      await detector.dispose();
    });

    test('No Eye safety guard rejects pitch-black, clipped-white, and flat frames', () async {
      final detector = EyeDetector();
      await detector.init();

      for (final frame in [
        makeBlankJpeg(4, 4, 4),
        makeBlankJpeg(252, 252, 252),
        makeBlankJpeg(128, 128, 128),
      ]) {
        final res = await detector.detect(
          frame,
          confidenceThreshold: AppConfig.defaultConfidence,
          rotationDegrees: 90,
        );
        expect(res.state, EyeState.unknown);
        expect(res.label, 'No Eye');
      }

      await detector.dispose();
    });

    test('Calibration profile builds, serializes, and classifies accurately', () async {
      final openFrames = [
        makeSyntheticOpenEyeJpeg(rotated90: true, brightnessScale: 0.95),
        makeSyntheticOpenEyeJpeg(rotated90: true, brightnessScale: 1.00),
        makeSyntheticOpenEyeJpeg(rotated90: true, brightnessScale: 1.05),
        makeSyntheticOpenEyeJpeg(rotated90: true, brightnessScale: 1.00),
      ];
      final closedFrames = [
        makeSyntheticClosedEyeJpeg(rotated90: true, brightnessScale: 0.95),
        makeSyntheticClosedEyeJpeg(rotated90: true, brightnessScale: 1.00),
        makeSyntheticClosedEyeJpeg(rotated90: true, brightnessScale: 1.05),
        makeSyntheticClosedEyeJpeg(rotated90: true, brightnessScale: 1.00),
      ];

      final openFeatures = openFrames
          .map((f) => EyeDetector.extractFeaturesSync(f, rotationDegrees: 90)!)
          .toList();
      final closedFeatures = closedFrames
          .map((f) => EyeDetector.extractFeaturesSync(f, rotationDegrees: 90)!)
          .toList();

      final profile = EyeDetector.buildCalibrationProfile(
        openSamples: openFeatures,
        closedSamples: closedFeatures,
        rotationDegrees: 90,
      );
      expect(profile, isNotNull);

      final roundTripped =
          EyeCalibrationProfile.tryFromJsonString(profile!.toJsonString());
      expect(roundTripped, isNotNull);
      expect(roundTripped!.rotationDegrees, 90);
      expect(roundTripped.openPatch.length, EyeFrameFeatures.patchLength);

      final detector = EyeDetector();
      await detector.init(calibration: roundTripped);
      expect(detector.isCalibrated, isTrue);

      final openRes = await detector.detect(
        makeSyntheticOpenEyeJpeg(rotated90: true),
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(openRes.state, EyeState.open);
      expect(openRes.confidence, greaterThan(0.75));

      final closedRes = await detector.detect(
        makeSyntheticClosedEyeJpeg(rotated90: true),
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(closedRes.state, EyeState.closed);
      expect(closedRes.confidence, greaterThan(0.75));

      final blankRes = await detector.detect(
        makeBlankJpeg(120, 120, 120),
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(blankRes.state, EyeState.unknown);

      await detector.dispose();
    });

    test('Hysteresis prevents flicker around threshold boundary', () {
      final detector = EyeDetector();
      final patch = Float32List(EyeFrameFeatures.patchLength);

      EyeFrameFeatures makeFeat(double openness) => EyeFrameFeatures(
            isValidFrame: true,
            meanLuma: 150.0,
            stdLuma: 30.0,
            normalizedContrast: openness,
            scleraRatio: openness,
            darkCoreRatio: openness,
            darkVerticalSpread: openness,
            rawOpenness: openness,
            normalizedPatch: patch,
          );

      // Build open baseline around 0.70
      for (int i = 0; i < 6; i++) {
        final r = detector.classifyFeatures(
          makeFeat(0.70),
          confidenceThreshold: 0.50,
        );
        expect(r.state, EyeState.open);
      }

      // Drop cleanly to closed -> enters closed state
      final enterClosed = detector.classifyFeatures(
        makeFeat(0.10),
        confidenceThreshold: 0.50,
      );
      expect(enterClosed.state, EyeState.closed);

      // Slight boundary bounce where closedProb is ~0.46 (below 0.50 enter, above 0.40 exit)
      // openBaseline=0.70 -> relativeDrop=(0.70-0.38)/0.70=0.457, absClosed=1-0.38/0.45=0.155
      // Wait: pick rawOpenness=0.33 => rel=(0.70-0.33)/0.70=0.529, abs=0.267 -> 0.437
      final boundaryHold = detector.classifyFeatures(
        makeFeat(0.33),
        confidenceThreshold: 0.50,
      );
      expect(boundaryHold.state, EyeState.closed);

      // Reopen cleanly -> exits closed state
      final reopen = detector.classifyFeatures(
        makeFeat(0.68),
        confidenceThreshold: 0.50,
      );
      expect(reopen.state, EyeState.open);
    });

    test('End-to-end integration with EyeGestureDetector triggers shortClose and longClose', () async {
      final detector = EyeDetector();
      await detector.init();

      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(
        longCloseDuration: AppConfig.longCloseDuration,
        shortCloseMin: AppConfig.shortCloseMinDuration,
        shortCloseMax: AppConfig.shortCloseMaxDuration,
        openConfirmFrames: AppConfig.openConfirmFrames,
        clock: () => now,
      );

      final openFrame = makeSyntheticOpenEyeJpeg(rotated90: true);
      final closedFrame = makeSyntheticClosedEyeJpeg(rotated90: true);

      // Prime open frames
      for (int i = 0; i < 3; i++) {
        final det = await detector.detect(
          openFrame,
          confidenceThreshold: AppConfig.defaultConfidence,
          rotationDegrees: 90,
        );
        expect(gestures.update(det.state).gesture, isNull);
        now = now.add(const Duration(milliseconds: 120));
      }

      // Short close: ~1.5s closed then 2 open frames
      for (int i = 0; i < 12; i++) {
        final det = await detector.detect(
          closedFrame,
          confidenceThreshold: AppConfig.defaultConfidence,
          rotationDegrees: 90,
        );
        expect(det.state, EyeState.closed);
        expect(gestures.update(det.state).gesture, isNull);
        now = now.add(const Duration(milliseconds: 125));
      }

      final reopen1 = await detector.detect(
        openFrame,
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(gestures.update(reopen1.state).gesture, isNull);
      now = now.add(const Duration(milliseconds: 120));

      final reopen2 = await detector.detect(
        openFrame,
        confidenceThreshold: AppConfig.defaultConfidence,
        rotationDegrees: 90,
      );
      expect(gestures.update(reopen2.state).gesture, EyeGesture.shortClose);

      // Long close: >= 3.0s closed
      EyeGesture? emitted;
      for (int i = 0; i < 27; i++) {
        final det = await detector.detect(
          closedFrame,
          confidenceThreshold: AppConfig.defaultConfidence,
          rotationDegrees: 90,
        );
        final upd = gestures.update(det.state);
        if (upd.gesture != null) emitted = upd.gesture;
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(emitted, EyeGesture.longClose);

      await detector.dispose();
    });
  });
}
