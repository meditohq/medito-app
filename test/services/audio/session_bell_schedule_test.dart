import 'package:medito/models/background_sounds/session_bell_pattern.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medito/services/audio/session_bell_schedule.dart';

void main() {
  const duration = Duration(minutes: 10);
  const start = SessionBellSchedule.beginningDelay;
  late SessionBellSchedule cues;
  setUp(() => cues = SessionBellSchedule());

  test('start and midpoint ring only once, based on media position', () {
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(start, duration), isTrue);
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(const Duration(minutes: 4), duration), isFalse);
    expect(cues.update(const Duration(minutes: 5), duration), isTrue);
    expect(cues.update(const Duration(minutes: 5), duration), isFalse);
    expect(cues.update(duration, duration), isFalse);
  });

  test('unknown duration does not consume the opening cue', () {
    expect(cues.update(Duration.zero, Duration.zero), isFalse);
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(start, duration), isTrue);
  });

  test('opening bell waits two seconds, then rings once', () {
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(const Duration(milliseconds: 1900), duration), isFalse);
    expect(cues.update(start, duration), isTrue);
    expect(cues.update(const Duration(seconds: 3), duration), isFalse);
  });

  test('bells switched on a few seconds in have missed the opening bell', () {
    expect(cues.update(const Duration(seconds: 5), duration), isFalse);
    expect(cues.update(const Duration(seconds: 6), duration), isFalse);
  });

  test('selection late in a session skips elapsed cues', () {
    expect(cues.update(const Duration(minutes: 6), duration), isFalse);
    expect(cues.update(const Duration(minutes: 7), duration), isFalse);
  });

  test('seek forward skips midpoint and rewind rearms it', () {
    cues.update(Duration.zero, duration);
    cues.update(start, duration);
    cues.seek(const Duration(minutes: 6), duration);
    expect(cues.update(const Duration(minutes: 6), duration), isFalse);
    cues.seek(const Duration(minutes: 4), duration);
    expect(cues.update(const Duration(minutes: 4), duration), isFalse);
    expect(cues.update(const Duration(minutes: 5), duration), isTrue);
  });

  test('restart or repeat rearms opening and midpoint', () {
    cues.update(Duration.zero, duration);
    cues.update(start, duration);
    cues.update(const Duration(minutes: 5), duration);
    cues.seek(Duration.zero, duration);
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(start, duration), isTrue);
    expect(cues.update(const Duration(minutes: 5), duration), isTrue);
    cues.reset();
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(start, duration), isTrue);
  });

  test('final bell starts eight wall-clock seconds before completion', () {
    cues.update(Duration.zero, duration);
    cues.update(start, duration);
    cues.update(const Duration(minutes: 5), duration);
    expect(cues.update(const Duration(seconds: 591), duration), isFalse);
    expect(cues.update(const Duration(seconds: 592), duration), isTrue);
    expect(cues.update(const Duration(seconds: 593), duration), isFalse);
    expect(cues.update(duration, duration), isFalse);
  });

  test('only the final bell is marked as the end, among minute bells', () {
    final cues = SessionBellSchedule(intervalSeconds: 60);
    cues.update(Duration.zero, duration);
    expect(cues.update(start, duration), isTrue);
    expect(cues.lastCueWasEnd, isFalse);
    expect(cues.update(const Duration(minutes: 5), duration), isTrue);
    expect(cues.lastCueWasEnd, isFalse);
    expect(cues.update(const Duration(minutes: 9), duration), isTrue);
    expect(cues.lastCueWasEnd, isFalse);
    expect(cues.update(const Duration(seconds: 592), duration), isTrue);
    expect(cues.lastCueWasEnd, isTrue);
  });

  test('final cue allows eight seconds at double and half speed', () {
    for (final speed in [.5, 2.0]) {
      cues.reset();
      cues.update(Duration.zero, duration, speed: speed);
      cues.update(start, duration, speed: speed);
      cues.update(const Duration(minutes: 5), duration, speed: speed);
      final cue = duration - Duration(milliseconds: (8000 * speed).round());
      expect(
        cues.update(
          cue - const Duration(milliseconds: 1),
          duration,
          speed: speed,
        ),
        isFalse,
      );
      expect(cues.update(cue, duration, speed: speed), isTrue);
    }
  });

  test('seeking past final cue skips it; rewinding rearms it', () {
    cues.seek(const Duration(seconds: 598), duration);
    expect(cues.update(const Duration(seconds: 598), duration), isFalse);
    cues.seek(const Duration(seconds: 590), duration);
    expect(cues.update(const Duration(seconds: 592), duration), isTrue);
  });

  test('very short sessions merge middle and final cues', () {
    const short = Duration(seconds: 10);
    expect(cues.update(Duration.zero, short), isFalse);
    expect(cues.update(start, short), isTrue);
    expect(cues.update(const Duration(seconds: 5), short), isTrue);
    expect(cues.update(const Duration(seconds: 6), short), isFalse);
    expect(cues.update(short, short), isFalse);
  });

  test('beginning and end omits the midpoint', () {
    cues = SessionBellSchedule(pattern: SessionBellPattern.beginningEnd);
    expect(cues.update(Duration.zero, duration), isFalse);
    expect(cues.update(start, duration), isTrue);
    expect(cues.update(const Duration(minutes: 5), duration), isFalse);
    expect(cues.update(const Duration(seconds: 592), duration), isTrue);
    expect(cues.update(const Duration(seconds: 593), duration), isFalse);
  });

  test('every combination rings only its selected cues', () {
    for (final pattern in SessionBellPattern.values) {
      cues = SessionBellSchedule(pattern: pattern);
      expect(cues.update(Duration.zero, duration), isFalse);
      expect(
        cues.update(start, duration),
        pattern.hasBeginning,
        reason: pattern.name,
      );
      expect(cues.update(const Duration(minutes: 1), duration), isFalse);
      expect(
        cues.update(const Duration(minutes: 5), duration),
        pattern.hasMiddle,
        reason: pattern.name,
      );
      expect(cues.update(const Duration(minutes: 5), duration), isFalse);
      expect(
        cues.update(const Duration(seconds: 592), duration),
        pattern.hasEnd,
        reason: pattern.name,
      );
      expect(cues.update(const Duration(seconds: 593), duration), isFalse);
    }
  });

  test(
    'middle only survives seeking and restarting without an opening bell',
    () {
      cues = SessionBellSchedule(pattern: SessionBellPattern.middle);
      expect(cues.update(Duration.zero, duration), isFalse);
      cues.seek(const Duration(minutes: 6), duration);
      expect(cues.update(const Duration(minutes: 6), duration), isFalse);
      cues.seek(const Duration(minutes: 4), duration);
      expect(cues.update(const Duration(minutes: 5), duration), isTrue);
      cues.seek(Duration.zero, duration);
      expect(cues.update(Duration.zero, duration), isFalse);
      expect(cues.update(const Duration(minutes: 5), duration), isTrue);
      expect(cues.update(const Duration(seconds: 592), duration), isFalse);
    },
  );

  test('a short middle-only session still rings without an end bell', () {
    cues = SessionBellSchedule(pattern: SessionBellPattern.middle);
    const short = Duration(seconds: 10);
    expect(cues.update(Duration.zero, short), isFalse);
    expect(cues.update(const Duration(seconds: 5), short), isTrue);
    expect(cues.update(const Duration(seconds: 6), short), isFalse);
  });
}
