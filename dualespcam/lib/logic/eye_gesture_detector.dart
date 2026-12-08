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
/// [EyeGesture.longClose] (3s hold) and [EyeGesture.shortClose] (0.8–2.95s + reopen).
class EyeGestureDetector {
  final Duration longCloseDuration;
  final Duration shortCloseMin;
  final Duration shortCloseMax;
  final int closedConfirmFrames;
  final int openConfirmFrames;
  final DateTime Function() _clock;

  DateTime? _pendingClosedSince;
  int _consecutiveClosedFrames = 0;
  DateTime? _closedSince;
  DateTime? _lastClosedAt;
  int _consecutiveOpenFrames = 0;
  bool _waitingForReopen = false;

  EyeGestureDetector({
    this.longCloseDuration = const Duration(milliseconds: 3000),
    this.shortCloseMin = const Duration(milliseconds: 800),
    this.shortCloseMax = const Duration(milliseconds: 2950),
    this.closedConfirmFrames = 2,
    this.openConfirmFrames = 2,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  bool get isClosed => _closedSince != null || _waitingForReopen;

  void reset({bool requireReopen = false}) {
    _pendingClosedSince = null;
    _consecutiveClosedFrames = 0;
    _closedSince = null;
    _lastClosedAt = null;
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

      if (_closedSince == null) {
        _pendingClosedSince ??= now;
        _consecutiveClosedFrames++;
        if (_consecutiveClosedFrames < closedConfirmFrames) {
          return const EyeGestureUpdate(
            gesture: null,
            holdProgress: 0.0,
            closedDuration: Duration.zero,
            isCurrentlyClosed: false,
            waitingForReopen: false,
          );
        }
        _closedSince = _pendingClosedSince;
        _pendingClosedSince = null;
      }

      _lastClosedAt = now;
      final elapsed = now.difference(_closedSince!);

      if (elapsed >= longCloseDuration) {
        _waitingForReopen = true;
        _closedSince = null;
        _lastClosedAt = null;
        _consecutiveClosedFrames = 0;
        return EyeGestureUpdate(
          gesture: EyeGesture.longClose,
          holdProgress: 1.0,
          closedDuration: elapsed,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }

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

    // EyeState.open or EyeState.unknown
    _pendingClosedSince = null;
    _consecutiveClosedFrames = 0;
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
        final elapsed = (_lastClosedAt ?? now).difference(_closedSince!);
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
      _lastClosedAt = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    if (_closedSince != null) {
      final elapsed = (_lastClosedAt ?? now).difference(_closedSince!);
      _closedSince = null;
      _lastClosedAt = null;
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
