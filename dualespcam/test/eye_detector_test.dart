import 'dart:typed_data';
import 'package:dualespcam/config.dart';
import 'package:dualespcam/logic/eye_gesture_detector.dart';
import 'package:dualespcam/services/eye_detector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('OCEC EyeDetector preprocessing & classification', () {
    test('preprocessToNchw rotates 90 deg CW and packs NCHW RGB [0..1]', () {
      // Create a 24x40 image with top half red (255, 0, 0) and bottom half blue (0, 0, 255).
      // Rotating 90 deg CW turns it into 40x24 with right half red and left half blue.
      final src = img.Image(width: 24, height: 40);
      for (int y = 0; y < 40; y++) {
        for (int x = 0; x < 24; x++) {
          if (y < 20) {
            src.setPixelRgb(x, y, 255, 0, 0);
          } else {
            src.setPixelRgb(x, y, 0, 0, 255);
          }
        }
      }
      final jpegBytes = Uint8List.fromList(img.encodeJpg(src, quality: 100));

      final pre = EyeDetector.preprocessToNchw(
        jpegBytes,
        rotationDegrees: 90,
      );
      expect(pre, isNotNull);

      const planeSize = EyeDetector.inputWidth * EyeDetector.inputHeight;
      expect(planeSize, 960);
      expect(pre!.tensor.length, 3 * planeSize);
      expect(pre.meanLuma, greaterThan(15.0));
      expect(pre.meanLuma, lessThan(240.0));

      // Top-left (x=2, y=12) was bottom half -> Blue
      const leftIdx = 12 * EyeDetector.inputWidth + 2;
      expect(pre.tensor[leftIdx], lessThan(0.15)); // R
      expect(pre.tensor[2 * planeSize + leftIdx], greaterThan(0.85)); // B

      // Top-right (x=37, y=12) was top half -> Red
      const rightIdx = 12 * EyeDetector.inputWidth + 37;
      expect(pre.tensor[rightIdx], greaterThan(0.85)); // R
      expect(pre.tensor[2 * planeSize + rightIdx], lessThan(0.15)); // B
    });

    test('classifyProbOpen maps open/closed and applies hysteresis', () {
      final detector = EyeDetector();

      final openRes = detector.classifyProbOpen(
        0.92,
        confidenceThreshold: 0.50,
      );
      expect(openRes.state, EyeState.open);
      expect(openRes.label, 'Open');
      expect(openRes.confidence, closeTo(0.92, 1e-6));

      // Enter closed: probClosed = 1 - 0.15 = 0.85 >= 0.50
      final closedRes = detector.classifyProbOpen(
        0.15,
        confidenceThreshold: 0.50,
      );
      expect(closedRes.state, EyeState.closed);
      expect(closedRes.label, 'Closed');
      expect(closedRes.confidence, closeTo(0.85, 1e-6));

      // Slight boundary bounce: probOpen = 0.53 -> probClosed = 0.47
      // Below enterThresh (0.50) but above exitThresh (0.44) -> stays closed
      final holdRes = detector.classifyProbOpen(
        0.53,
        confidenceThreshold: 0.50,
      );
      expect(holdRes.state, EyeState.closed);

      // Reopen clearly: probOpen = 0.85 -> probClosed = 0.15 < 0.44 -> exits closed
      final reopenRes = detector.classifyProbOpen(
        0.85,
        confidenceThreshold: 0.50,
      );
      expect(reopenRes.state, EyeState.open);
    });

    test('End-to-end integration with EyeGestureDetector triggers shortClose and longClose', () {
      final detector = EyeDetector();
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(
        longCloseDuration: AppConfig.longCloseDuration,
        shortCloseMin: AppConfig.shortCloseMinDuration,
        shortCloseMax: AppConfig.shortCloseMaxDuration,
        openConfirmFrames: AppConfig.openConfirmFrames,
        clock: () => now,
      );

      // Open frames
      for (int i = 0; i < 3; i++) {
        final det = detector.classifyProbOpen(
          0.95,
          confidenceThreshold: AppConfig.defaultConfidence,
        );
        expect(det.state, EyeState.open);
        expect(gestures.update(det.state).gesture, isNull);
        now = now.add(const Duration(milliseconds: 120));
      }

      // Short close (~1.5s) then 2 open frames -> shortClose
      for (int i = 0; i < 12; i++) {
        final det = detector.classifyProbOpen(
          0.08,
          confidenceThreshold: AppConfig.defaultConfidence,
        );
        expect(det.state, EyeState.closed);
        expect(gestures.update(det.state).gesture, isNull);
        now = now.add(const Duration(milliseconds: 125));
      }

      final r1 = detector.classifyProbOpen(
        0.90,
        confidenceThreshold: AppConfig.defaultConfidence,
      );
      expect(gestures.update(r1.state).gesture, isNull);
      now = now.add(const Duration(milliseconds: 120));

      final r2 = detector.classifyProbOpen(
        0.90,
        confidenceThreshold: AppConfig.defaultConfidence,
      );
      expect(gestures.update(r2.state).gesture, EyeGesture.shortClose);

      // Long close (>= 3.0s) -> longClose
      EyeGesture? emitted;
      for (int i = 0; i < 27; i++) {
        final det = detector.classifyProbOpen(
          0.05,
          confidenceThreshold: AppConfig.defaultConfidence,
        );
        final upd = gestures.update(det.state);
        if (upd.gesture != null) emitted = upd.gesture;
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(emitted, EyeGesture.longClose);
    });
  });
}
