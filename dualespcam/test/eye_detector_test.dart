import 'dart:typed_data';
import 'package:dualespcam/config.dart';
import 'package:dualespcam/logic/eye_gesture_detector.dart';
import 'package:dualespcam/logic/eye_presence_classifier.dart';
import 'package:dualespcam/services/eye_detector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

EyeGestureDetector _makeDetector(
  DateTime Function() clock, {
  bool requireOpenToArm = false,
}) {
  return EyeGestureDetector(
    longCloseDuration: AppConfig.longCloseDuration,
    shortCloseMin: AppConfig.shortCloseMinDuration,
    closedConfirmDuration: AppConfig.closedConfirmDuration,
    openConfirmDuration: AppConfig.openConfirmDuration,
    unknownCancelDuration: AppConfig.unknownCancelDuration,
    maxFrameStep: AppConfig.maxGestureFrameStep,
    requireOpenToArm: requireOpenToArm,
    clock: clock,
  );
}

Float32List _nchwFromRgbBuilder(
  List<int> Function(int x, int y) rgbAt, {
  int width = EyeDetector.inputWidth,
  int height = EyeDetector.inputHeight,
}) {
  final planeSize = width * height;
  final buf = Float32List(3 * planeSize);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final rgb = rgbAt(x, y);
      final offset = y * width + x;
      buf[offset] = rgb[0] / 255.0;
      buf[planeSize + offset] = rgb[1] / 255.0;
      buf[2 * planeSize + offset] = rgb[2] / 255.0;
    }
  }
  return buf;
}

void main() {
  group('OCEC EyeDetector preprocessing & classification', () {
    test('preprocessToNchw rotates 90 deg CW, center-crops 5:3, and computes luma stats', () {
      // Create a 48x40 (W x H) image.
      // Rotating 90 deg CW produces 40x48; center-cropping to 5:3 (40x24) removes
      // the outer bands (x < 12 and x >= 36 in the source) painted green.
      // Inside the kept band (12 <= x < 36), top half (y < 20) is red and bottom
      // half (y >= 20) is blue -> after 90 deg CW, right half is red and left half is blue.
      final src = img.Image(width: 48, height: 40);
      for (int y = 0; y < 40; y++) {
        for (int x = 0; x < 48; x++) {
          if (x < 12 || x >= 36) {
            src.setPixelRgb(x, y, 0, 255, 0);
          } else if (y < 20) {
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
      expect(pre.metrics.meanLuma, greaterThan(15.0));
      expect(pre.metrics.meanLuma, lessThan(240.0));
      expect(pre.metrics.stdLuma, greaterThan(8.0));
      expect(pre.metrics.meanGx, greaterThan(0.0));

      // Top-left (x=2, y=12) was bottom half -> Blue (no green from cropped edges)
      const leftIdx = 12 * EyeDetector.inputWidth + 2;
      expect(pre.tensor[leftIdx], lessThan(0.15)); // R
      expect(pre.tensor[planeSize + leftIdx], lessThan(0.15)); // G
      expect(pre.tensor[2 * planeSize + leftIdx], greaterThan(0.85)); // B

      // Top-right (x=37, y=12) was top half -> Red (no green from cropped edges)
      const rightIdx = 12 * EyeDetector.inputWidth + 37;
      expect(pre.tensor[rightIdx], greaterThan(0.85)); // R
      expect(pre.tensor[planeSize + rightIdx], lessThan(0.15)); // G
      expect(pre.tensor[2 * planeSize + rightIdx], lessThan(0.15)); // B
    });

    test('EyePresenceClassifier rejects ceiling/wall/clutter and accepts open & closed eyes', () {
      // 1. Blank grey ceiling gradient -> No Eye
      final ceiling = _nchwFromRgbBuilder((x, y) {
        final v = 120 + (x * 2);
        return [v, v, v];
      });
      final ceilingRes = EyePresenceClassifier.classify(
        EyePresenceClassifier.extractMetricsFromNchw(
          ceiling,
          width: EyeDetector.inputWidth,
          height: EyeDetector.inputHeight,
        ),
      );
      expect(ceilingRes.isEye, isFalse);

      // 2. Warm beige blank wall (skin-like color, flat center) -> No Eye
      final beigeWall = _nchwFromRgbBuilder(
        (x, y) => x < 20 ? const [195, 145, 115] : const [197, 147, 117],
      );
      final wallRes = EyePresenceClassifier.classify(
        EyePresenceClassifier.extractMetricsFromNchw(
          beigeWall,
          width: EyeDetector.inputWidth,
          height: EyeDetector.inputHeight,
        ),
      );
      expect(wallRes.isEye, isFalse);

      // 3. Non-skin textured object (blue/grey checkerboard) -> No Eye
      final clutter = _nchwFromRgbBuilder((x, y) {
        final dark = ((x ~/ 4) + (y ~/ 4)).isEven;
        return dark ? const [45, 115, 205] : const [210, 220, 230];
      });
      final clutterRes = EyePresenceClassifier.classify(
        EyePresenceClassifier.extractMetricsFromNchw(
          clutter,
          width: EyeDetector.inputWidth,
          height: EyeDetector.inputHeight,
        ),
      );
      expect(clutterRes.isEye, isFalse);

      // 4. Synthetic close-up closed eye (skin surround + horizontal lash crease) -> Eye
      final closedEye = _nchwFromRgbBuilder((x, y) {
        if (y >= 11 && y <= 13 && x >= 8 && x < 32) {
          return const [55, 38, 32];
        }
        return const [195, 145, 115];
      });
      final closedRes = EyePresenceClassifier.classify(
        EyePresenceClassifier.extractMetricsFromNchw(
          closedEye,
          width: EyeDetector.inputWidth,
          height: EyeDetector.inputHeight,
        ),
      );
      expect(closedRes.isEye, isTrue);

      // 5. Synthetic close-up open eye (skin surround + sclera + dark iris) -> Eye
      final openEye = _nchwFromRgbBuilder((x, y) {
        if (y >= 9 && y <= 14 && x >= 16 && x < 24) {
          return const [40, 30, 25];
        }
        if (y >= 8 && y <= 15 && x >= 10 && x < 30) {
          return const [235, 230, 225];
        }
        return const [195, 145, 115];
      });
      final openRes = EyePresenceClassifier.classify(
        EyePresenceClassifier.extractMetricsFromNchw(
          openEye,
          width: EyeDetector.inputWidth,
          height: EyeDetector.inputHeight,
        ),
      );
      expect(openRes.isEye, isTrue);
    });

    test('classifyProbOpen EMA smoothing + hysteresis absorbs 1-frame noise spikes', () {
      final detector = EyeDetector();

      final openRes = detector.classifyProbOpen(
        0.92,
        confidenceThreshold: 0.50,
      );
      expect(openRes.state, EyeState.open);
      expect(openRes.label, 'Open');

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

  group('EyeGestureDetector time-based 3s counter guarantees', () {
    test('ignores alternating closed/open noise without advancing hold', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      for (int i = 0; i < 40; i++) {
        final state = i.isEven ? EyeState.closed : EyeState.open;
        final upd = gestures.update(state);
        expect(upd.gesture, isNull);
        expect(upd.isCurrentlyClosed, isFalse);
        expect(upd.holdProgress, 0.0);
        expect(upd.closedDuration, Duration.zero);
        now = now.add(const Duration(milliseconds: 120));
      }
    });

    test('triggers longClose accurately at both 5 FPS and 12 FPS', () {
      // ~5 FPS (200ms/frame) -> 15 steps = 3000ms
      DateTime now5 = DateTime(2026, 1, 1, 12, 0, 0);
      final g5 = _makeDetector(() => now5);
      for (int i = 0; i < 15; i++) {
        final upd = g5.update(EyeState.closed);
        expect(upd.gesture, isNull);
        now5 = now5.add(const Duration(milliseconds: 200));
      }
      final trigger5 = g5.update(EyeState.closed);
      expect(trigger5.gesture, EyeGesture.longClose);
      expect(trigger5.waitingForReopen, isTrue);

      // ~12 FPS (85ms/frame) -> 35 steps = 2975ms (<3s), 36th = 3060ms
      DateTime now12 = DateTime(2026, 1, 1, 12, 0, 0);
      final g12 = _makeDetector(() => now12);
      for (int i = 0; i < 36; i++) {
        final upd = g12.update(EyeState.closed);
        expect(upd.gesture, isNull);
        now12 = now12.add(const Duration(milliseconds: 85));
      }
      final trigger12 = g12.update(EyeState.closed);
      expect(trigger12.gesture, EyeGesture.longClose);
    });

    test('caps Wi-Fi frame stall step so stalls never wipe or fake 3.0s hold', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      // Build 2.0s of closed hold (21 frames at 100ms)
      for (int i = 0; i < 21; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 100));
      }

      // 1.2s Wi-Fi stall -> caps step to 350ms (total 2.35s, NOT >= 3.0s)
      now = now.add(const Duration(milliseconds: 1100)); // +100 already added = 1200ms
      final afterStall = gestures.update(EyeState.closed);
      expect(afterStall.gesture, isNull);
      expect(afterStall.isCurrentlyClosed, isTrue);
      expect(afterStall.closedDuration, const Duration(milliseconds: 2350));

      // Resume normal 100ms frames for 650ms -> reaches 3.0s cleanly
      for (int i = 0; i < 6; i++) {
        now = now.add(const Duration(milliseconds: 100));
        expect(gestures.update(EyeState.closed).gesture, isNull);
      }
      now = now.add(const Duration(milliseconds: 100));
      final done = gestures.update(EyeState.closed);
      expect(done.gesture, EyeGesture.longClose);
    });

    test('brief <350ms open flicker mid-hold does not abort hold or inflate closed time', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      // 2.0s closed
      for (int i = 0; i < 21; i++) {
        gestures.update(EyeState.closed);
        now = now.add(const Duration(milliseconds: 100));
      }

      // 200ms open flicker (< 350ms openConfirmDuration)
      final o1 = gestures.update(EyeState.open);
      expect(o1.gesture, isNull);
      expect(o1.isCurrentlyClosed, isTrue);
      expect(o1.closedDuration, const Duration(milliseconds: 2000));

      now = now.add(const Duration(milliseconds: 150));
      final o2 = gestures.update(EyeState.open);
      expect(o2.gesture, isNull);
      expect(o2.isCurrentlyClosed, isTrue);

      // Resuming closed resets _lastClosedSampleAt without adding open-glitch time
      now = now.add(const Duration(milliseconds: 100));
      final resumed = gestures.update(EyeState.closed);
      expect(resumed.gesture, isNull);
      expect(resumed.closedDuration, const Duration(milliseconds: 2000));

      // Need full remaining 1.0s of closed frames to reach 3.0s
      for (int i = 0; i < 9; i++) {
        now = now.add(const Duration(milliseconds: 100));
        expect(gestures.update(EyeState.closed).gesture, isNull);
      }
      now = now.add(const Duration(milliseconds: 100));
      expect(gestures.update(EyeState.closed).gesture, EyeGesture.longClose);
    });

    test('shortClose has zero dead zone below 3s and ignores 600ms blinks', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      // 600ms blink + 400ms open -> ignored
      for (int i = 0; i < 7; i++) {
        gestures.update(EyeState.closed);
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 400));
      expect(gestures.update(EyeState.open).gesture, isNull);

      // 2.7s closed (zero dead zone!) + 400ms open -> shortClose
      for (int i = 0; i < 28; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 200));
      expect(gestures.update(EyeState.open).gesture, isNull);
      now = now.add(const Duration(milliseconds: 200));
      expect(gestures.update(EyeState.open).gesture, EyeGesture.shortClose);
    });

    test('waitingForReopen clears only after >=350ms of open frames', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      for (int i = 0; i < 31; i++) {
        gestures.update(EyeState.closed);
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(gestures.isClosed, isTrue);

      final openStart = gestures.update(EyeState.open);
      expect(openStart.waitingForReopen, isTrue);

      now = now.add(const Duration(milliseconds: 200));
      final openMid = gestures.update(EyeState.open);
      expect(openMid.waitingForReopen, isTrue);

      now = now.add(const Duration(milliseconds: 200));
      final openDone = gestures.update(EyeState.open);
      expect(openDone.waitingForReopen, isFalse);
      expect(openDone.holdProgress, 0.0);
      expect(gestures.isClosed, isFalse);
    });

    test('requireOpenToArm ignores closed frames until open eye is confirmed', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now, requireOpenToArm: true);
      expect(gestures.isArmed, isFalse);

      for (int i = 0; i < 40; i++) {
        final upd = gestures.update(EyeState.closed);
        expect(upd.gesture, isNull);
        expect(upd.isArmed, isFalse);
        expect(upd.holdProgress, 0.0);
        expect(upd.closedDuration, Duration.zero);
        now = now.add(const Duration(milliseconds: 100));
      }

      // Confirm open eye for >= 350ms to arm
      expect(gestures.update(EyeState.open).isArmed, isFalse);
      now = now.add(const Duration(milliseconds: 200));
      expect(gestures.update(EyeState.open).isArmed, isFalse);
      now = now.add(const Duration(milliseconds: 200));
      final armedUpd = gestures.update(EyeState.open);
      expect(armedUpd.isArmed, isTrue);
      expect(gestures.isArmed, isTrue);

      // Now a 3.0s closed hold triggers longClose normally
      for (int i = 0; i < 30; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(gestures.update(EyeState.closed).gesture, EyeGesture.longClose);
    });

    test('EyeState.unknown mid-hold cancels hold without emitting shortClose', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      // Hold closed for 1.5s (>= shortCloseMin)
      for (int i = 0; i < 16; i++) {
        expect(gestures.update(EyeState.closed).gesture, isNull);
        now = now.add(const Duration(milliseconds: 100));
      }

      // Lose eye tracking (EyeState.unknown) for >= 200ms -> must cancel & NOT skip
      expect(gestures.update(EyeState.unknown).gesture, isNull);
      now = now.add(const Duration(milliseconds: 100));
      expect(gestures.update(EyeState.unknown).isCurrentlyClosed, isTrue);
      now = now.add(const Duration(milliseconds: 100));
      final cancelled = gestures.update(EyeState.unknown);
      expect(cancelled.gesture, isNull);
      expect(cancelled.isCurrentlyClosed, isFalse);
      expect(cancelled.closedDuration, Duration.zero);
    });

    test('EyeState.unknown clears waitingForReopen without emitting gesture', () {
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      final gestures = _makeDetector(() => now);

      for (int i = 0; i < 31; i++) {
        gestures.update(EyeState.closed);
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(gestures.isClosed, isTrue);

      expect(gestures.update(EyeState.unknown).waitingForReopen, isTrue);
      now = now.add(const Duration(milliseconds: 100));
      expect(gestures.update(EyeState.unknown).waitingForReopen, isTrue);
      now = now.add(const Duration(milliseconds: 100));
      final cleared = gestures.update(EyeState.unknown);
      expect(cleared.waitingForReopen, isFalse);
      expect(cleared.gesture, isNull);
      expect(gestures.isClosed, isFalse);
    });
  });
}
