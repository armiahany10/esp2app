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

    test('classifyProbOpen EMA smoothing + hysteresis absorbs 1-frame noise spikes', () {
      final detector = EyeDetector();

      final openRes = detector.classifyProbOpen(
        0.92,
        confidenceThreshold: 0.50,
      );
      expect(openRes.state, EyeState.open);
      expect(openRes.label, 'Open');

      // Two closed frames drive smoothed probOpen down cleanly
      final closed1 = detector.classifyProbOpen(
        0.10,
        confidenceThreshold: 0.50,
      );
      expect(closed1.state, EyeState.closed);
      final closed2 = detector.classifyProbOpen(
        0.10,
        confidenceThreshold: 0.50,
      );
      expect(closed2.state, EyeState.closed);

      // Single noisy frame spiking to 0.75 must NOT flip to open
      final spikeRes = detector.classifyProbOpen(
        0.75,
        confidenceThreshold: 0.50,
      );
      expect(spikeRes.state, EyeState.closed);

      // Genuine reopening transitions cleanly to open
      final reopenRes = detector.classifyProbOpen(
        0.90,
        confidenceThreshold: 0.50,
      );
      expect(reopenRes.state, EyeState.open);
    });
  });

  group('EyeGestureDetector timing guarantees', () {
    test('ignores single-frame closed flicker and alternating noise', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(
        longCloseDuration: AppConfig.longCloseDuration,
        shortCloseMin: AppConfig.shortCloseMinDuration,
        shortCloseMax: AppConfig.shortCloseMaxDuration,
        closedConfirmFrames: AppConfig.closedConfirmFrames,
        openConfirmFrames: AppConfig.openConfirmFrames,
        clock: () => now,
      );

      for (int i = 0; i < 40; i++) {
        final state = i.isEven ? EyeState.closed : EyeState.open;
        final upd = gestures.update(state);
        expect(upd.gesture, isNull);
        expect(upd.isCurrentlyClosed, isFalse);
        expect(upd.holdProgress, 0.0);
        now = now.add(const Duration(milliseconds: 120));
      }
    });

    test('measures true closed duration without reopen-debounce inflation', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(
        longCloseDuration: AppConfig.longCloseDuration,
        shortCloseMin: AppConfig.shortCloseMinDuration,
        shortCloseMax: AppConfig.shortCloseMaxDuration,
        closedConfirmFrames: AppConfig.closedConfirmFrames,
        openConfirmFrames: AppConfig.openConfirmFrames,
        clock: () => now,
      );

      // 600ms closed (< 800ms min), followed by 2x 150ms open frames (total wall time 900ms).
      // True closed duration is 600ms -> must NOT falsely fire shortClose.
      for (int i = 0; i < 6; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 120));
      }
      now = now.add(const Duration(milliseconds: 30)); // 750ms
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 150)); // 900ms
      expect(gestures.update(EyeState.open).gesture, isNull);

      // Now close for 960ms (>= 800ms min), then 2 open frames -> MUST fire shortClose.
      for (int i = 0; i < 9; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 120));
      expect(gestures.update(EyeState.open).gesture, EyeGesture.shortClose);
    });

    test('has no dead zone below 3.0s and absorbs 1-frame open glitch during hold', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(
        longCloseDuration: AppConfig.longCloseDuration,
        shortCloseMin: AppConfig.shortCloseMinDuration,
        shortCloseMax: AppConfig.shortCloseMaxDuration,
        closedConfirmFrames: AppConfig.closedConfirmFrames,
        openConfirmFrames: AppConfig.openConfirmFrames,
        clock: () => now,
      );

      // 2.7s closed + reopen -> fires shortClose (no dead zone between 2.5s and 3.0s)
      for (int i = 0; i < 23; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 120));
      expect(gestures.update(EyeState.open).gesture, EyeGesture.shortClose);

      // Long close with a 1-frame open glitch at 1.5s -> still fires longClose at >= 3.0s
      EyeGesture? emitted;
      for (int i = 0; i < 28; i++) {
        final state = (i == 13) ? EyeState.open : EyeState.closed;
        final upd = gestures.update(state);
        if (upd.gesture != null) emitted = upd.gesture;
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(emitted, EyeGesture.longClose);
    });

    test('reset aborts active hold cleanly (stale stream protection)', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = EyeGestureDetector(clock: () => now);

      for (int i = 0; i < 10; i++) {
        gestures.update(EyeState.closed);
        now = now.add(const Duration(milliseconds: 120));
      }
      expect(gestures.isClosed, isTrue);

      gestures.reset();
      expect(gestures.isClosed, isFalse);

      final upd = gestures.update(EyeState.open);
      expect(upd.gesture, isNull);
      expect(upd.holdProgress, 0.0);
    });
  });
}
