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
  final bool isArmed;

  const EyeGestureUpdate({
    required this.gesture,
    required this.holdProgress,
    required this.closedDuration,
    required this.isCurrentlyClosed,
    required this.waitingForReopen,
    this.isArmed = true,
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
  final Duration unknownCancelDuration;
  final Duration maxFrameStep;
  final bool requireOpenToArm;
  final DateTime Function() _clock;

  bool _armed;
  Duration _closedElapsed = Duration.zero;
  bool _holdConfirmed = false;
  DateTime? _lastClosedSampleAt;
  DateTime? _nonClosedSince;
  bool _waitingForReopen = false;

  EyeGestureDetector({
    this.longCloseDuration = const Duration(milliseconds: 3000),
    this.shortCloseMin = const Duration(milliseconds: 800),
    this.closedConfirmDuration = const Duration(milliseconds: 200),
    this.openConfirmDuration = const Duration(milliseconds: 350),
    this.unknownCancelDuration = const Duration(milliseconds: 200),
    this.maxFrameStep = const Duration(milliseconds: 350),
    this.requireOpenToArm = true,
    DateTime Function()? clock,
  })  : _armed = !requireOpenToArm,
        _clock = clock ?? DateTime.now;

  bool get isClosed => _holdConfirmed || _waitingForReopen;
  bool get isArmed => _armed;

  void reset({bool requireReopen = false, bool? armed}) {
    _closedElapsed = Duration.zero;
    _holdConfirmed = false;
    _lastClosedSampleAt = null;
    _nonClosedSince = null;
    _waitingForReopen = requireReopen;
    if (armed != null) {
      _armed = armed;
    }
  }

  EyeGestureUpdate update(EyeState state) {
    final now = _clock();

    if (!_armed) {
      if (state == EyeState.open) {
        _nonClosedSince ??= now;
        if (now.difference(_nonClosedSince!) >= openConfirmDuration) {
          _armed = true;
          _nonClosedSince = null;
        }
      } else {
        _nonClosedSince = null;
      }
      return EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
        isArmed: _armed,
      );
    }

    if (state == EyeState.closed) {
      if (_waitingForReopen) {
        _nonClosedSince = null;
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
          isArmed: true,
        );
      }

      if (_nonClosedSince != null) {
        // Resumed from a brief (< openConfirmDuration) non-closed glitch; do
        // not add the glitch gap into closed time.
        _nonClosedSince = null;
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
            isArmed: true,
          );
        }
        _holdConfirmed = true;
      }

      if (_closedElapsed >= longCloseDuration) {
        _waitingForReopen = true;
        _closedElapsed = Duration.zero;
        _holdConfirmed = false;
        _lastClosedSampleAt = null;
        _nonClosedSince = null;
        return EyeGestureUpdate(
          gesture: EyeGesture.longClose,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
          isArmed: true,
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
        isArmed: true,
      );
    }

    // EyeState.open or EyeState.unknown
    if (!_holdConfirmed && !_waitingForReopen) {
      _closedElapsed = Duration.zero;
      _lastClosedSampleAt = null;
      _nonClosedSince = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
        isArmed: true,
      );
    }

    _nonClosedSince ??= now;
    final nonClosedElapsed = now.difference(_nonClosedSince!);
    final confirmThreshold =
        state == EyeState.unknown ? unknownCancelDuration : openConfirmDuration;

    if (nonClosedElapsed < confirmThreshold) {
      if (_waitingForReopen) {
        return EyeGestureUpdate(
          gesture: null,
          holdProgress: 1.0,
          closedDuration: longCloseDuration,
          isCurrentlyClosed: true,
          waitingForReopen: true,
          isArmed: true,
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
        isArmed: true,
      );
    }

    // Confirmed non-closed (open or unknown).
    if (_waitingForReopen) {
      _waitingForReopen = false;
      _closedElapsed = Duration.zero;
      _holdConfirmed = false;
      _lastClosedSampleAt = null;
      _nonClosedSince = null;
      return const EyeGestureUpdate(
        gesture: null,
        holdProgress: 0.0,
        closedDuration: Duration.zero,
        isCurrentlyClosed: false,
        waitingForReopen: false,
        isArmed: true,
      );
    }

    final totalClosed = _closedElapsed;
    _closedElapsed = Duration.zero;
    _holdConfirmed = false;
    _lastClosedSampleAt = null;
    _nonClosedSince = null;

    final isShortClose =
        state == EyeState.open && totalClosed >= shortCloseMin;
    return EyeGestureUpdate(
      gesture: isShortClose ? EyeGesture.shortClose : null,
      holdProgress: 0.0,
      closedDuration: Duration.zero,
      isCurrentlyClosed: false,
      waitingForReopen: false,
      isArmed: true,
    );
  }
}
