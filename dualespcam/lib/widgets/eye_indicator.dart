import 'package:flutter/material.dart';
import '../config.dart';
import '../controller/reader_controller.dart';
import '../logic/eye_gesture_detector.dart';
import '../services/eye_detector.dart';

/// Displays the live eye classification, live seconds counter, hold ring, and gesture hint.
class EyeIndicator extends StatelessWidget {
  final EyeDetectionResult detection;
  final EyeModelStatus modelStatus;
  final double holdProgress;
  final Duration closedDuration;
  final bool waitingForReopen;
  final bool isArmed;
  final ReaderPhase phase;

  const EyeIndicator({
    super.key,
    required this.detection,
    required this.modelStatus,
    required this.holdProgress,
    this.closedDuration = Duration.zero,
    this.waitingForReopen = false,
    this.isArmed = true,
    required this.phase,
  });

  @override
  Widget build(BuildContext context) {
    final ringColor = _ringColor();
    final stateColor = _stateColor();
    final String hint;
    if (phase == ReaderPhase.processing) {
      hint = 'Reading page...';
    } else if (detection.state == EyeState.unknown) {
      hint = 'Align eye in frame';
    } else if (waitingForReopen) {
      hint = 'Reopen to reset';
    } else if (!isArmed) {
      hint = 'Open eye to arm';
    } else if (phase == ReaderPhase.reading &&
        closedDuration >= AppConfig.shortCloseMinDuration) {
      hint = 'Release → SKIP';
    } else {
      hint = switch (phase) {
        ReaderPhase.live => 'Close 3s → START',
        ReaderPhase.reading => '1s SKIP • 3s STOP',
        ReaderPhase.processing => 'Reading page...',
      };
    }

    final String topText;
    if (modelStatus != EyeModelStatus.ready) {
      topText = _modelLabel();
    } else if (waitingForReopen) {
      topText = 'Open eye...';
    } else if (closedDuration > Duration.zero) {
      final secs = (closedDuration.inMilliseconds / 1000.0).toStringAsFixed(1);
      final target =
          (AppConfig.longCloseDuration.inMilliseconds / 1000.0).toStringAsFixed(1);
      topText = '${secs}s / ${target}s';
    } else if (detection.state == EyeState.unknown) {
      topText = detection.label;
    } else {
      topText = '${detection.label} ${(detection.confidence * 100).round()}%';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircularProgressIndicator(
                  value: holdProgress > 0 ? holdProgress : 0,
                  strokeWidth: 3,
                  backgroundColor: Colors.white24,
                  valueColor: AlwaysStoppedAnimation<Color>(ringColor),
                ),
                Icon(
                  switch (detection.state) {
                    EyeState.closed => Icons.visibility_off,
                    EyeState.open => Icons.visibility,
                    EyeState.unknown => Icons.center_focus_weak,
                  },
                  size: 13,
                  color: stateColor,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  topText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: stateColor,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _modelLabel() => switch (modelStatus) {
        EyeModelStatus.uninitialized => 'Loading model...',
        EyeModelStatus.missing => 'Model missing',
        EyeModelStatus.error => 'Model error',
        EyeModelStatus.ready => 'Ready',
      };

  Color _stateColor() {
    if (modelStatus != EyeModelStatus.ready) return Colors.orangeAccent;
    return switch (detection.state) {
      EyeState.closed => Colors.amberAccent,
      EyeState.open => Colors.greenAccent,
      EyeState.unknown => Colors.white70,
    };
  }

  Color _ringColor() {
    if (waitingForReopen || holdProgress >= 0.99) {
      return phase == ReaderPhase.reading
          ? Colors.redAccent
          : Colors.greenAccent;
    }
    if (phase == ReaderPhase.reading &&
        closedDuration >= AppConfig.shortCloseMinDuration) {
      return Colors.amberAccent;
    }
    return Colors.lightBlueAccent;
  }
}
