/// Classification of the user's eye state for a single frame.
enum EyeState { open, closed, unknown }

/// Gesture events emitted by [EyeGestureDetector].
enum EyeGesture { longClose, shortClose }

/// Snapshot returned after processing an eye-state sample.
class EyeGestureUpdate {
  final EyeGesture? gesture;
  final double holdProgress;
  final Duration closedDuration;
  final bool isCurrentlyClosed;
  final bool waitingForReopen;

  const EyeGestureUpdate({
    required this.gesture,
    required this.holdProgress,
    required this.closedDuration,
    required this.isCurrentlyClosed,
    required this.waitingForReopen,
  });
}

/// Pure-Dart state machine that turns eye open/closed samples into
/// [EyeGesture.longClose] (3s hold) and [EyeGesture.shortClose] (1–2.5s + reopen).
class EyeGestureDetector {
  final Duration longCloseDuration;
  final Duration shortCloseMin;
  final Duration shortCloseMax;
  final int openConfirmFrames;
  final DateTime Function() _clock;

  DateTime? _closedSince;
  int _consecutiveOpenFrames = 0;
  bool _waitingForReopen = false;

  EyeGestureDetector({
    this.longCloseDuration = const Duration(milliseconds: 3000),
    this.shortCloseMin = const Duration(milliseconds: 1000),
    this.shortCloseMax = const Duration(milliseconds: 2500),
    this.openConfirmFrames = 2,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  bool get isClosed => _closedSince != null || _waitingForReopen;

  void reset({bool requireReopen = false}) {
    _closedSince = null;
    _consecutiveOpenFrames = 0;
    _waitingForReopen = requireReopen;
  }

  EyeGestureUpdate update(EyeState state) {
    final now = _clock();

    if (state == EyeState.closed) {
      _consecutiveOpenFrames = 0;

      if (_waitingForReopen) {
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }

      _closedSince ??= now;
      final elapsed = now.difference(_closedSince!);

      if (elapsed >= longCloseDuration) {
        _waitingForReopen = true;
        _closedSince = null;
        return EyeGestureUpdate(
          gesture: EyeGesture.longClose,
          holdProgress: 1.0,
          closedDuration: elapsed,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }

      final progress = (elapsed.inMilliseconds / longCloseDuration.inMilliseconds)
          .clamp(0.0, 1.0);
      return EyeGestureUpdate(
        gesture: null,
        holdProgress: progress,
        closedDuration: elapsed,
        isCurrentlyClosed: true,
        waitingForReopen: false,
      );
    }

    // EyeState.open or EyeState.unknown
    _consecutiveOpenFrames++;

    if (_consecutiveOpenFrames < openConfirmFrames) {
      if (_waitingForReopen) {
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }
      if (_closedSince != null) {
        final elapsed = now.difference(_closedSince!);
        final progress =
            (elapsed.inMilliseconds / longCloseDuration.inMilliseconds)
                .clamp(0.0, 1.0);
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: progress,
          closedDuration: elapsed,
          isCurrentlyClosed: true,
          waitingForReopen: false,
        );
      }
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    // Confirmed open.
    if (_waitingForReopen) {
      _waitingForReopen = false;
      _closedSince = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    if (_closedSince != null) {
      final elapsed = now.difference(_closedSince!);
      _closedSince = null;
      final isShortClose =
          elapsed >= shortCloseMin && elapsed <= shortCloseMax;
      return EyeGestureUpdate(
        gesture: isShortClose ? EyeGesture.shortClose : null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    return const EyeGestureUpdate(
      gesture: null,
      holdProgress: 0.0,
      closedDuration: Duration.zero,
      isCurrentlyClosed: false,
      waitingForReopen: false,
    );
  }
}
