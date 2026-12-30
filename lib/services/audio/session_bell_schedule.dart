import '../../models/background_sounds/session_bell_pattern.dart';

/// One-shot cues follow media time, never wall-clock time. Seeking past a cue
/// consumes it; seeking to the beginning starts a fresh session.
///
/// [intervalSeconds] optionally rings every N seconds on top of the pattern —
/// the first tick is at N seconds in, the beginning cue covers the start.
class SessionBellSchedule {
  /// The opening bell rings this far in, so the session settles first.
  static const beginningDelay = Duration(seconds: 2);

  /// A session first seen later than this (bells switched on mid-session)
  /// has missed its opening bell.
  static const _beginningWindow = Duration(seconds: 4);

  SessionBellSchedule({
    this.pattern = SessionBellPattern.beginningMiddleEnd,
    this.intervalSeconds = 0,
  });

  SessionBellPattern pattern;
  int intervalSeconds;
  bool _started = false;
  bool _beginning = false;
  bool _middle = false;
  bool _end = false;
  int _intervalTicksFired = 0;

  /// Whether the cue [update] last reported was the end-of-session bell. It
  /// has its own three-strike sound, so it cannot be mistaken for one more
  /// interval or middle bell.
  bool lastCueWasEnd = false;

  // The end bell lasts eight seconds, including its silent tail. Convert that
  // wall-clock duration to media time so faster playback still leaves room.
  Duration _endPosition(Duration duration, double speed) {
    final lead = Duration(microseconds: (8000000 * speed).round());
    final position = duration - lead;
    return position > duration ~/ 2 ? position : duration ~/ 2;
  }

  void reset() {
    _started = false;
    _beginning = false;
    _middle = false;
    _end = false;
    _intervalTicksFired = 0;
  }

  void seek(Duration position, Duration duration, {double speed = 1}) {
    if (position == Duration.zero) {
      reset();
    } else {
      _started = true;
      _beginning = true;
      _middle = duration > Duration.zero && position >= duration ~/ 2;
      _end =
          duration > Duration.zero && position >= _endPosition(duration, speed);
      if (intervalSeconds > 0) {
        _intervalTicksFired = position.inSeconds ~/ intervalSeconds;
      }
    }
  }

  bool update(Duration position, Duration duration, {double speed = 1}) {
    if (duration <= Duration.zero || position >= duration) return false;
    if (!_started) {
      _started = true;
      _middle = position >= duration ~/ 2;
      _end = position >= _endPosition(duration, speed);
      if (intervalSeconds > 0) {
        _intervalTicksFired = position.inSeconds ~/ intervalSeconds;
      }
      _beginning = !pattern.hasBeginning || position >= _beginningWindow;
    }
    lastCueWasEnd = false;
    if (!_beginning && position >= beginningDelay) {
      _beginning = true;
      return true;
    }
    if (!_end && position >= _endPosition(duration, speed)) {
      _end = true;
      if (pattern.hasEnd) {
        _middle = true;
        lastCueWasEnd = true;
        return true;
      }
    }
    if (pattern.hasMiddle &&
        !_middle &&
        position >= duration ~/ 2 &&
        position < duration) {
      _middle = true;
      return true;
    }
    if (intervalSeconds > 0) {
      final ticks = position.inSeconds ~/ intervalSeconds;
      // Skip tick 0 — the beginning cue covers it.
      if (ticks > _intervalTicksFired && ticks > 0) {
        _intervalTicksFired = ticks;
        return true;
      }
    }
    return false;
  }
}
