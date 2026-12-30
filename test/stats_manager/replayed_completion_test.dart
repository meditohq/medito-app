import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/constants/types/type_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/utils/audio_completion_tracker.dart';
import 'package:medito/utils/completed_tracks_storage.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:medito/utils/stats_updater.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../stats_manager_test.mocks.dart';

class _DelayedRemovalStore extends InMemorySharedPreferencesStore {
  _DelayedRemovalStore() : super.empty();

  final removalStarted = Completer<void>();
  final finishRemoval = Completer<void>();

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.endsWith(CompletedTracksStorage.completedTracksKey) &&
        value is List &&
        value.isEmpty) {
      removalStarted.complete();
      await finishRemoval.future;
    }
    return super.setValue(type, key, value);
  }
}

/// A completion the platform still has on disk is replayed on the next launch
/// (Android persists it natively, iOS keeps a pending payload). By then the
/// process-local guard in [handleStats] is gone, so the replay used to be
/// appended to the history a second time: one session counted twice in the
/// counters, the calendar and the streak.
///
/// The durable record is the identity of a session, so recording it twice must
/// be a no-op.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const durationMs = 10 * 60 * 1000;
  final completedAt = DateTime(2026, 9, 6, 9, 15);
  final trackId = 'track-replayed-1';

  late StatsManager statsManager;
  late MockStatsService mockStatsService;

  Future<void> boot() async {
    mockStatsService = MockStatsService();
    when(mockStatsService.postStats(any)).thenAnswer((_) async {});
    when(
      mockStatsService.fetchAllStats(requireServer: anyNamed('requireServer')),
    ).thenAnswer((_) async => LocalAllStats.empty());

    statsManager = StatsManager();
    statsManager.resetForTesting();
    statsManager.setStatsServiceForTesting(mockStatsService);
    await statsManager.initializeForTesting(statsService: mockStatsService);
    statsManager.setCurrentDateForTesting(completedAt);
  }

  /// Drops every in-memory copy, the way a process death would: the next read
  /// comes from SharedPreferences and the platform replays its own record.
  Future<void> restartProcess() async {
    statsManager.resetForTesting();
    await statsManager.initializeForTesting(statsService: mockStatsService);
    statsManager.setCurrentDateForTesting(completedAt);
  }

  setUp(() async {
    clearRecordedCompletionsForTesting();
    SharedPreferences.setMockInitialValues({});
    await boot();
  });

  tearDown(() => statsManager.resetForTesting());

  group('a replayed completion is recorded once', () {
    test('the tracker reports a session it already holds', () async {
      final recorded = LocalAudioCompleted(
        id: trackId,
        timestamp: completedAt.millisecondsSinceEpoch,
      );

      final stats = AudioCompletionTracker.updateStatsWithCompletedAudio(
        stats: null,
        audioCompleted: recorded,
        duration: durationMs,
      );

      expect(AudioCompletionTracker.isAlreadyRecorded(stats, recorded), isTrue);
      expect(AudioCompletionTracker.isAlreadyRecorded(null, recorded), isFalse);
      expect(
        AudioCompletionTracker.isAlreadyRecorded(
          stats,
          recorded.copyWith(
            timestamp:
                recorded.timestamp + const Duration(hours: 1).inMilliseconds,
          ),
        ),
        isFalse,
      );
    });

    test(
      'StatsManager ignores the same id + timestamp after a restart',
      () async {
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        );

        await statsManager.addAudioCompleted(recorded, durationMs);
        var stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);

        // The platform replays the persisted completion in the next process.
        await restartProcess();
        await statsManager.addAudioCompleted(recorded, durationMs);

        stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);
        expect(stats.totalTimeListened, durationMs);
      },
    );

    test(
      'a replayed cross-midnight session keeps its re-anchored identity',
      () async {
        // Ends at 00:05, so it is re-anchored to the evening it started: the
        // replay has to match that stored timestamp, not the raw one.
        final end = DateTime(2026, 9, 7, 0, 5);
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: end.millisecondsSinceEpoch,
        );

        await statsManager.addAudioCompleted(recorded, durationMs);
        var stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);

        await restartProcess();
        await statsManager.addAudioCompleted(recorded, durationMs);

        stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);
        expect(stats.totalTimeListened, durationMs);
      },
    );

    test('a genuinely new completion of the same track still counts', () async {
      await statsManager.addAudioCompleted(
        LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        ),
        durationMs,
      );
      await restartProcess();
      await statsManager.addAudioCompleted(
        LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt
              .add(const Duration(hours: 2))
              .millisecondsSinceEpoch,
        ),
        durationMs,
      );

      final stats = await statsManager.localAllStats;
      expect(stats.audioCompleted, hasLength(2));
      expect(stats.totalTracksCompleted, 2);
      expect(stats.totalTimeListened, durationMs * 2);
    });

    test('handleStats records the replayed payload once', () async {
      final payload = {
        TypeConstants.trackIdKey: trackId,
        TypeConstants.durationIdKey: durationMs,
        TypeConstants.fileIdKey: 'file-replayed-1',
        TypeConstants.guideIdKey: 'guide-1',
        TypeConstants.timestampIdKey: completedAt.millisecondsSinceEpoch,
        TypeConstants.titleKey: 'Replayed',
      };

      final recording = handleStats(payload, statsManager: statsManager);
      expect(handleStats(payload, statsManager: statsManager), same(recording));
      expect(await recording, isTrue);
      var stats = await statsManager.localAllStats;
      expect(stats.totalTracksCompleted, 1);

      // Next launch: no navigator, empty in-memory guard, same payload.
      await restartProcess();
      clearRecordedCompletionsForTesting();
      await handleStats(payload, statsManager: statsManager);

      stats = await statsManager.localAllStats;
      expect(stats.audioCompleted, hasLength(1));
      expect(stats.totalTracksCompleted, 1);
      expect(stats.totalTimeListened, durationMs);
    });

    test('a completed session is saved while the upload is stalled', () async {
      final upload = Completer<void>();
      final uploadStarted = Completer<void>();
      when(mockStatsService.postStats(any, requireUpload: true))
          .thenAnswer((_) {
            uploadStarted.complete();
            return upload.future;
          });
      statsManager.setStatsForTesting(LocalAllStats.empty());
      final payload = {
        TypeConstants.trackIdKey: 'downloaded-track',
        TypeConstants.durationIdKey: durationMs,
        TypeConstants.fileIdKey: 'downloaded-file',
        TypeConstants.timestampIdKey: completedAt.millisecondsSinceEpoch,
      };

      final completion = handleStats(payload, statsManager: statsManager);
      try {
        await uploadStarted.future;
        expect(await completion.timeout(const Duration(seconds: 2)), isTrue);
        final prefs = await SharedPreferences.getInstance();
        final stored = prefs.getString(
          SharedPreferenceConstants.localAllStatsKey,
        );
        expect(stored, contains('downloaded-track'));
        final stats = await statsManager.readLocalStats();
        expect(stats.totalTracksCompleted, 1);
        expect(stats.totalTimeListened, durationMs);
        expect(stats.streakCurrent, 1);
      } finally {
        upload.completeError(Exception('offline'));
        await statsManager.flushPendingPost().catchError((Object _) {});
      }
    });

    test('acknowledging a replay keeps newer queued completions', () async {
      final platformStore = _DelayedRemovalStore();
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesStorePlatform.instance = platformStore;
      final replayStorage = await CompletedTracksStorage.create();
      final playbackStorage = await CompletedTracksStorage.create();
      final first = await replayStorage.addCompletedTrack({
        TypeConstants.trackIdKey: 'first',
      });
      final removal = replayStorage.removePendingTracks([first]);
      await platformStore.removalStarted.future;
      final addingNext = playbackStorage.addCompletedTrack({
        TypeConstants.trackIdKey: 'next',
      });

      // Allow the overlapping write to finish, if it was not serialized.
      await Future<void>.delayed(Duration.zero);
      platformStore.finishRemoval.complete();
      await removal;
      final next = await addingNext;

      await (await SharedPreferences.getInstance()).reload();
      expect(replayStorage.getPendingTracks(), [next]);
    });

    test(
      'a failed upload is retried after restart with an empty server',
      () async {
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        );
        statsManager.setStatsForTesting(LocalAllStats.empty());
        await statsManager.addAudioCompleted(
          recorded,
          durationMs,
          deferUpload: true,
        );
        when(mockStatsService.fetchAllStats(requireServer: true))
            .thenAnswer((_) async => LocalAllStats.empty());
        when(mockStatsService.postStats(any, requireUpload: true))
            .thenThrow(Exception('offline'));

        await expectLater(statsManager.sync(), throwsException);

        await restartProcess();
        // Even if the history was already loaded and happened to have a recent
        // sync timestamp, the upload recorded on disk is still owed.
        expect(await statsManager.hasLocalStats(), isTrue);
        await statsManager.setLastSyncedAtForTesting(completedAt);
        when(mockStatsService.postStats(any, requireUpload: true))
            .thenAnswer((_) async {});

        await statsManager.sync();
        final uploads = verify(
          mockStatsService.postStats(captureAny, requireUpload: true),
        ).captured.cast<LocalAllStats>();
        expect(uploads, hasLength(2));
        expect(uploads.last.audioCompleted!.single.toJson(), recorded.toJson());

        await restartProcess();
        await statsManager.sync();
        verifyNever(mockStatsService.postStats(any, requireUpload: true));
      },
    );

    test(
      'retry keeps the saved completion after a remote stats adjustment',
      () async {
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        );
        statsManager.setStatsForTesting(LocalAllStats.empty());
        await statsManager.addAudioCompleted(
          recorded,
          durationMs,
          deferUpload: true,
        );
        final adjustment = LocalAudioCompleted(
          id: 'dummy-track-edit',
          timestamp: completedAt.millisecondsSinceEpoch,
        );
        when(mockStatsService.fetchAllStats(requireServer: true)).thenAnswer(
          (_) async => LocalAllStats.empty().copyWith(
            audioCompleted: [adjustment],
            totalTracksCompleted: 1,
            updated: adjustment.timestamp,
          ),
        );

        await statsManager.sync();

        final uploaded =
            verify(mockStatsService.postStats(captureAny, requireUpload: true))
                    .captured
                    .single
                as LocalAllStats;
        expect(
          uploaded.audioCompleted!.map((session) => session.id),
          unorderedEquals([trackId, adjustment.id]),
        );
      },
    );

    test(
      'a stale upload cannot clear the upload started after reset',
      () async {
        final oldUpload = Completer<void>();
        final newUpload = Completer<void>();
        when(mockStatsService.postStats(any))
            .thenAnswer((_) => oldUpload.future);
        statsManager.setStatsForTesting(LocalAllStats.empty());
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        );
        await statsManager.addAudioCompleted(
          recorded,
          durationMs,
          skipPost: true,
        );
        final oldFlush = statsManager.flushPendingPost();

        await restartProcess();
        when(mockStatsService.postStats(any))
            .thenAnswer((_) => newUpload.future);
        await statsManager.addAudioCompleted(
          recorded.copyWith(id: 'another-track'),
          durationMs,
          skipPost: true,
        );
        final newFlush = statsManager.flushPendingPost();
        expect(newFlush, isNot(same(oldFlush)));

        oldUpload.complete();
        await oldFlush;
        expect(statsManager.flushPendingPost(), same(newFlush));
        newUpload.complete();
        await newFlush;
        verify(mockStatsService.postStats(any)).called(2);
      },
    );

    test(
      'a replay retries the POST that failed after the local save',
      () async {
        final recorded = LocalAudioCompleted(
          id: trackId,
          timestamp: completedAt.millisecondsSinceEpoch,
        );

        // The session reaches the disk, then the server call fails.
        var postAttempts = 0;
        when(mockStatsService.postStats(any)).thenAnswer((_) async {
          postAttempts++;
          if (postAttempts == 1) throw Exception('offline');
        });

        // Seed the in-memory copy so loading does not run a network sync first.
        statsManager.setStatsForTesting(LocalAllStats.empty());

        await expectLater(
          statsManager.addAudioCompleted(recorded, durationMs),
          throwsA(isA<Exception>()),
        );
        expect(postAttempts, 1);

        var stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);

        // The app dies before the platform retries; the replay arrives later.
        await restartProcess();

        final recordedAgain = await statsManager.addAudioCompleted(
          recorded,
          durationMs,
        );

        expect(recordedAgain, isFalse, reason: 'the replay adds no session');
        expect(postAttempts, 2, reason: 'the replay flushed the pending post');

        stats = await statsManager.localAllStats;
        expect(stats.audioCompleted, hasLength(1));
        expect(stats.totalTracksCompleted, 1);
        expect(stats.totalTimeListened, durationMs);

        // The flush cleared the pending state, so nothing is left to push.
        await statsManager.flushPendingPost();
        expect(postAttempts, 2);
      },
    );

    test('a replay whose retry fails again stays pending', () async {
      final recorded = LocalAudioCompleted(
        id: trackId,
        timestamp: completedAt.millisecondsSinceEpoch,
      );

      var postAttempts = 0;
      when(mockStatsService.postStats(any)).thenAnswer((_) async {
        postAttempts++;
        throw Exception('offline');
      });

      // Seed the in-memory copy so loading does not run a network sync first.
      statsManager.setStatsForTesting(LocalAllStats.empty());

      await expectLater(
        statsManager.addAudioCompleted(recorded, durationMs),
        throwsA(isA<Exception>()),
      );

      await restartProcess();

      // The replay throws instead of acknowledging, so handleStats returns
      // false and the native payload is retried again.
      await expectLater(
        statsManager.addAudioCompleted(recorded, durationMs),
        throwsA(isA<Exception>()),
      );
      expect(postAttempts, 2);

      final stats = await statsManager.localAllStats;
      expect(stats.audioCompleted, hasLength(1));
      expect(stats.totalTracksCompleted, 1);
    });
  });
}
