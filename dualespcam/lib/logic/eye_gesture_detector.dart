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

/// Pure-Dart, FPS-independent state machine that turns eye open/closed samples
/// into [EyeGesture.longClose] (3s accumulated hold) and
/// [EyeGesture.shortClose] (0.8s to <3.0s hold + confirmed reopen).
class EyeGestureDetector {
  final Duration longCloseDuration;
  final Duration shortCloseMin;
  final Duration closedConfirmDuration;
  final Duration openConfirmDuration;
  final Duration maxFrameStep;
  final DateTime Function() _clock;

  Duration _closedElapsed = Duration.zero;
  bool _holdConfirmed = false;
  DateTime? _lastClosedSampleAt;
  DateTime? _openSince;
  bool _waitingForReopen = false;

  EyeGestureDetector({
    this.longCloseDuration = const Duration(milliseconds: 3000),
    this.shortCloseMin = const Duration(milliseconds: 800),
    this.closedConfirmDuration = const Duration(milliseconds: 150),
    this.openConfirmDuration = const Duration(milliseconds: 350),
    this.maxFrameStep = const Duration(milliseconds: 350),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  bool get isClosed => _holdConfirmed || _waitingForReopen;

  void reset({bool requireReopen = false}) {
    _closedElapsed = Duration.zero;
    _holdConfirmed = false;
    _lastClosedSampleAt = null;
    _openSince = null;
    _waitingForReopen = requireReopen;
  }

  EyeGestureUpdate update(EyeState state) {
    final now = _clock();

    if (state == EyeState.closed) {
      if (_waitingForReopen) {
        _openSince = null;
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }

      if (_openSince != null) {
        // Resumed from a brief (< openConfirmDuration) open glitch; do not
        // add the open-glitch gap into closed time.
        _openSince = null;
        _lastClosedSampleAt = now;
      } else if (_lastClosedSampleAt != null) {
        final rawDt = now.difference(_lastClosedSampleAt!);
        if (rawDt > Duration.zero) {
          _closedElapsed += rawDt > maxFrameStep ? maxFrameStep : rawDt;
        }
        _lastClosedSampleAt = now;
      } else {
        _lastClosedSampleAt = now;
      }

      if (!_holdConfirmed) {
        if (_closedElapsed < closedConfirmDuration) {
          return const EyeGestureUpdate(
            gesture: null,
            holdProgress: 0.0,
            closedDuration: Duration.zero,
            isCurrentlyClosed: false,
            waitingForReopen: false,
          );
        }
        _holdConfirmed = true;
      }

      if (_closedElapsed >= longCloseDuration) {
        _waitingForReopen = true;
        _closedElapsed = Duration.zero;
        _holdConfirmed = false;
        _lastClosedSampleAt = null;
        _openSince = null;
        return EyeGestureUpdate(
          gesture: EyeGesture.longClose,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }

      final progress =
          (_closedElapsed.inMilliseconds / longCloseDuration.inMilliseconds)
              .clamp(0.0, 1.0);
      return EyeGestureUpdate(
        gesture: null,
        holdProgress: progress,
        closedDuration: _closedElapsed,
        isCurrentlyClosed: true,
        waitingForReopen: false,
      );
    }

    // EyeState.open or EyeState.unknown
    if (!_holdConfirmed && !_waitingForReopen) {
      _closedElapsed = Duration.zero;
      _lastClosedSampleAt = null;
      _openSince = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    _openSince ??= now;
    final openElapsed = now.difference(_openSince!);

    if (openElapsed < openConfirmDuration) {
      if (_waitingForReopen) {
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
        );
      }
      final progress =
          (_closedElapsed.inMilliseconds / longCloseDuration.inMilliseconds)
              .clamp(0.0, 1.0);
      return EyeGestureUpdate(
        gesture: null,
        holdProgress: progress,
        closedDuration: _closedElapsed,
        isCurrentlyClosed: true,
        waitingForReopen: false,
      );
    }

    // Confirmed open.
    if (_waitingForReopen) {
      _waitingForReopen = false;
      _closedElapsed = Duration.zero;
      _holdConfirmed = false;
      _lastClosedSampleAt = null;
      _openSince = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
      );
    }

    final totalClosed = _closedElapsed;
    _closedElapsed = Duration.zero;
    _holdConfirmed = false;
    _lastClosedSampleAt = null;
    _openSince = null;

    final isShortClose = totalClosed >= shortCloseMin;
    return EyeGestureUpdate(
      gesture: isShortClose ? EyeGesture.shortClose : null,
      holdProgress: 0.0,
      closedDuration: Duration.zero,
      isCurrentlyClosed: false,
      waitingForReopen: false,
    );
  }
}
