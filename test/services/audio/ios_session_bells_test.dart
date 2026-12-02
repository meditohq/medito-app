import 'package:medito/models/background_sounds/session_bell_pattern.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mocktail/mocktail.dart';
import 'package:medito/models/background_sounds/background_sounds_model.dart';
import 'package:medito/services/audio/ios_session_bells.dart';
import 'package:medito/services/audio/session_bell_schedule.dart';

class _Player extends Mock implements AudioPlayer {}

void main() {
  late _Player primary;
  late _Player bell;
  late StreamController<Duration> positions;
  late IosSessionBells controller;
  var position = Duration.zero;
  var playing = false;
  var processing = ProcessingState.ready;
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  setUp(() {
    primary = _Player();
    bell = _Player();
    positions = StreamController<Duration>.broadcast(sync: true);
    // Where the opening bell is due.
    position = SessionBellSchedule.beginningDelay;
    playing = false;
    processing = ProcessingState.ready;
    when(() => primary.positionStream).thenAnswer((_) => positions.stream);
    when(() => primary.playerStateStream)
        .thenAnswer((_) => const Stream.empty());
    when(() => primary.positionDiscontinuityStream)
        .thenAnswer((_) => const Stream.empty());
    when(() => primary.position).thenAnswer((_) => position);
    when(() => primary.speed).thenReturn(1.0);
    when(() => primary.playing).thenAnswer((_) => playing);
    when(() => primary.processingState).thenAnswer((_) => processing);
    when(() => primary.duration).thenReturn(const Duration(minutes: 10));
    when(() => bell.setAsset(any()))
        .thenAnswer((_) async => const Duration(seconds: 6));
    when(() => bell.setAsset(kSessionBellEndAsset))
        .thenAnswer((_) async => const Duration(seconds: 6));
    when(() => bell.setVolume(any())).thenAnswer((_) async {});
    when(() => bell.seek(Duration.zero)).thenAnswer((_) async {});
    when(() => bell.play()).thenAnswer((_) async {});
    when(() => bell.pause()).thenAnswer((_) async {});
    when(() => bell.stop()).thenAnswer((_) async {});
    when(() => bell.processingState).thenReturn(ProcessingState.ready);
    when(() => bell.playing).thenReturn(false);
    when(() => bell.position).thenReturn(Duration.zero);
    controller = IosSessionBells(primary, bell: bell);
  });

  tearDown(() async {
    await controller.disable();
    await positions.close();
  });

  test(
    'paused selection waits for playback and resume does not duplicate cue',
    () async {
      await controller.enable(.5);
      verifyNever(() => bell.play());
      playing = true;
      positions.add(position);
      await flush();
      verify(() => bell.play()).called(1);
      playing = false;
      positions.add(position);
      playing = true;
      positions.add(position);
      await flush();
      verifyNever(() => bell.play());
      position = const Duration(minutes: 5);
      positions.add(position);
      await flush();
      verify(() => bell.play()).called(1);
    },
  );

  test(
    'completion pauses the bell without starting or awaiting a final ring',
    () async {
      await controller.enable(.5);
      processing = ProcessingState.completed;
      positions.add(const Duration(minutes: 10));
      await flush();
      verifyNever(() => bell.play());
      verify(() => bell.pause()).called(greaterThanOrEqualTo(1));
    },
  );

  test('deselecting while asset loads prevents stale playback', () async {
    playing = true;
    final loading = Completer<Duration?>();
    when(() => bell.setAsset(kSessionBellAsset))
        .thenAnswer((_) => loading.future);
    final enabling = controller.enable(.5);
    await controller.disable();
    loading.complete(const Duration(seconds: 6));
    await enabling;
    verifyNever(() => bell.play());
  });

  test('a full session rings at beginning, middle and end', () async {
    await controller.enable(.5);
    playing = true;
    positions.add(Duration.zero);
    await flush();
    verify(() => bell.play()).called(1);
    position = const Duration(minutes: 5);
    positions.add(position);
    await flush();
    verify(() => bell.play()).called(1);
    verifyNever(() => bell.setAsset(kSessionBellEndAsset));
    position = const Duration(seconds: 592);
    positions.add(position);
    await flush();
    // The closing bell is its own three-strike sound.
    verify(() => bell.setAsset(kSessionBellEndAsset)).called(1);
    verify(() => bell.play()).called(1);
    position = const Duration(minutes: 10);
    processing = ProcessingState.completed;
    positions.add(position);
    await flush();
    verifyNever(() => bell.play());
  });

  test('an interval bell after the end bell goes back to one strike', () async {
    await controller.enable(.5, intervalSeconds: 60);
    playing = true;
    position = const Duration(minutes: 8);
    positions.add(position);
    await flush();
    clearInteractions(bell);
    position = const Duration(seconds: 592);
    positions.add(position);
    await flush();
    verify(() => bell.setAsset(kSessionBellEndAsset)).called(1);
    // Repeated: the next minute bell must not reuse the closing sound.
    controller.reset();
    position = const Duration(seconds: 30);
    positions.add(position);
    position = const Duration(minutes: 1);
    positions.add(position);
    await flush();
    final strike = verify(() => bell.setAsset(captureAny())).captured.single;
    expect(kSessionBellAssets, contains(strike));
    verify(() => bell.play()).called(2);
  });

  test('each bell is a different strike from the one before', () async {
    await controller.enable(.5, intervalSeconds: 60);
    playing = true;
    position = const Duration(seconds: 30);
    positions.add(position);
    // The first bell is the strike that is already loaded.
    position = const Duration(minutes: 1);
    positions.add(position);
    await flush();
    verify(() => bell.seek(Duration.zero)).called(1);
    clearInteractions(bell);
    String? previous = kSessionBellAsset;
    for (var minute = 2; minute <= 9; minute++) {
      position = Duration(minutes: minute);
      positions.add(position);
      await flush();
      // A new strike is loaded every time: never the previous one again.
      final strike =
          verify(() => bell.setAsset(captureAny())).captured.single as String;
      expect(kSessionBellAssets, contains(strike));
      expect(strike, isNot(previous));
      previous = strike;
    }
    verify(() => bell.play()).called(8);
  });

  test('preloading while paused keeps the opening cue ready', () async {
    final loading = Completer<Duration?>();
    when(() => bell.setAsset(kSessionBellAsset))
        .thenAnswer((_) => loading.future);
    final preparing = controller.enable(
      .5,
      pattern: SessionBellPattern.beginningEnd,
    );
    positions.add(Duration.zero);
    await flush();
    verifyNever(() => bell.play());
    loading.complete(const Duration(seconds: 6));
    await preparing;
    playing = true;
    positions.add(Duration.zero);
    await flush();
    verify(() => bell.play()).called(1);
    position = const Duration(minutes: 5);
    positions.add(position);
    await flush();
    verifyNever(() => bell.play());
    position = const Duration(seconds: 592);
    positions.add(position);
    await flush();
    verify(() => bell.play()).called(1);
  });

  test(
    'a cue interrupted by a momentary stall still rings once playback resumes',
    () async {
      await controller.enable(.5, pattern: SessionBellPattern.beginningEnd);
      // The primary stalls while the bell is still seeking to its start.
      final seeking = Completer<void>();
      when(() => bell.seek(Duration.zero)).thenAnswer((_) => seeking.future);
      playing = true;
      positions.add(Duration.zero);
      processing = ProcessingState.buffering;
      positions.add(Duration.zero);
      seeking.complete();
      await flush();
      verifyNever(() => bell.play());

      when(() => bell.seek(Duration.zero)).thenAnswer((_) async {});
      processing = ProcessingState.ready;
      position = const Duration(milliseconds: 2400);
      positions.add(position);
      await flush();
      verify(() => bell.play()).called(1);
      // Rung once only.
      position = const Duration(seconds: 3);
      positions.add(position);
      await flush();
      verifyNever(() => bell.play());
    },
  );

  test(
    'a failed bell load is retried instead of silencing the session',
    () async {
      var loads = 0;
      when(() => bell.setAsset(kSessionBellAsset)).thenAnswer((_) async {
        if (loads++ == 0) throw PlayerInterruptedException('interrupted');
        return const Duration(seconds: 6);
      });
      await controller.enable(.5);
      playing = true;
      positions.add(Duration.zero);
      await flush();
      expect(loads, 2);
      verify(() => bell.play()).called(1);
    },
  );

  test(
    'changing to middle only during playback skips the opening cue',
    () async {
      await controller.enable(.5);
      playing = true;
      position = const Duration(seconds: 130);
      await controller.enable(.5, pattern: SessionBellPattern.middle);
      await flush();
      verifyNever(() => bell.play());
      position = const Duration(minutes: 5);
      positions.add(position);
      await flush();
      verify(() => bell.play()).called(1);
    },
  );
}
