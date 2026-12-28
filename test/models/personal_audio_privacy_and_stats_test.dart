import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/analytics_event_constants.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/constants/types/type_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/timer/timer_session.dart';
import 'package:medito/providers/player/player_provider.dart';
import 'package:medito/services/network/http_api_service.dart';
import 'package:medito/services/stats_backup_service.dart';
import 'package:medito/services/stats_service.dart';
import 'package:medito/utils/audio_completion_tracker.dart';
import 'package:medito/utils/audio_session_tracker.dart';
import 'package:medito/utils/pending_end_screen.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _PostedCall {
  _PostedCall(
    this.stats, {
    required this.force,
    required this.requireUpload,
  });

  final LocalAllStats stats;
  final bool force;
  final bool requireUpload;
}

class _RecordingStatsService extends StatsService {
  _RecordingStatsService(SharedPreferences prefs)
    : super(httpApiService: HttpApiService(), prefs: prefs);

  final List<_PostedCall> calls = [];
  List<LocalAllStats> get posted => [for (final c in calls) c.stats];
  final List<bool> fetchRequireServerCalls = [];
  LocalAllStats remoteStats = LocalAllStats.empty();
  Future<void> Function(
    LocalAllStats stats, {
    required bool force,
    required bool requireUpload,
  })?
  onPost;
  Future<LocalAllStats> Function({required bool requireServer})? onFetch;

  @override
  Future<LocalAllStats> fetchAllStats({bool requireServer = false}) async {
    fetchRequireServerCalls.add(requireServer);
    if (onFetch != null) {
      return onFetch!(requireServer: requireServer);
    }
    return remoteStats;
  }

  @override
  Future<void> postStats(
    LocalAllStats stats, {
    bool force = false,
    bool requireUpload = false,
  }) async {
    if (onPost != null) {
      await onPost!(stats, force: force, requireUpload: requireUpload);
    }
    calls.add(_PostedCall(stats, force: force, requireUpload: requireUpload));
  }
}

class _FailingWritePrefsStore extends InMemorySharedPreferencesStore {
  _FailingWritePrefsStore() : super.empty();

  bool failLocalStatsWrite = false;
  Future<bool> Function(String key, Object value)? onSetLocalStats;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.endsWith(SharedPreferenceConstants.localAllStatsKey)) {
      if (onSetLocalStats != null) {
        final allow = await onSetLocalStats!(key, value);
        if (!allow) return false;
      }
      if (failLocalStatsWrite) {
        return false;
      }
    }
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Personal audio synthetic session IDs', () {
    test('round-trips duration and never collides with timer IDs', () {
      final id = personalAudioSessionId(const Duration(minutes: 15, seconds: 30));
      expect(id, 'personal-930');
      expect(isPersonalAudioSessionId(id), isTrue);
      expect(isTimerSessionId(id), isFalse);
      expect(
        personalAudioSessionDuration(id),
        const Duration(minutes: 15, seconds: 30),
      );
      expect(personalAudioSessionDuration('timer-930'), isNull);
      expect(personalAudioSessionDuration('regular_track_id'), isNull);
    });

    test('preserves valid durations longer than 24 hours without clamping', () {
      const longDuration = Duration(hours: 25, minutes: 5);
      final id = personalAudioSessionId(longDuration);
      expect(id, 'personal-90300');
      expect(personalAudioSessionDuration(id), longDuration);
      expect(
        personalAudioSessionId(const Duration(hours: 26)),
        isNot(equals(id)),
      );
    });
  });

  group('Personal audio privacy & routing', () {
    test('system media metadata never exposes user title, UUID, or file path', () {
      const entry = PersonalAudioEntry(
        track: PersonalAudioTrack(
          id: 'secret-local-uuid-42',
          title: 'Private CBT Anxiety Session',
          fileName: 'secret-local-uuid-42.m4a',
          durationMs: 600000,
          addedAtMs: 1700000000000,
        ),
        filePath: '/data/user/0/app/no_backup/personal_audio/secret-local-uuid-42.m4a',
        fileExists: true,
      );

      final request = personalAudioPlaybackRequest(
        entry,
        systemTitle: 'Personal meditation',
      );

      expect(request.isPersonalAudio, isTrue);
      expect(request.isTimer, isFalse);
      expect(request.remoteUrl, isEmpty);
      expect(request.localFilePath, entry.filePath);
      expect(request.hasBackgroundSound, isTrue);
      expect(request.trackId, 'personal-600');
      expect(request.trackId, isNot(contains('secret-local-uuid-42')));
      expect(request.fileId, isNot(contains('secret-local-uuid-42')));
      expect(request.title, 'Private CBT Anxiety Session');

      final systemMeta = PlayerProvider.buildSystemTrackMetadata(request);
      expect(systemMeta.title, 'Personal meditation');
      expect(systemMeta.artist, isEmpty);
      expect(systemMeta.description, isEmpty);
      expect(systemMeta.imageUrl, isEmpty);
      expect(systemMeta.id, 'personal-600');
      expect(systemMeta.title, isNot(contains('CBT')));
      expect(systemMeta.fileId, isNot(contains('secret-local-uuid-42')));
    });
  });

  group('Personal audio stats integration', () {
    tearDown(() => StatsManager().resetForTesting());

    test('records personal completion locally without polluting tracksChecked', () {
      final completed = LocalAudioCompleted(
        id: personalAudioSessionId(const Duration(minutes: 10)),
        timestamp: 1700000000000,
      );

      final updated = AudioCompletionTracker.updateStatsWithCompletedAudio(
        stats: LocalAllStats.empty(),
        audioCompleted: completed,
        duration: 600000,
      );

      expect(updated.totalTracksCompleted, 1);
      expect(updated.totalTimeListened, 600000);
      expect(updated.audioCompleted, [completed]);
      expect(updated.tracksChecked, isEmpty);
    });

    test('statsForServerUpload withholds personal sessions while flag is off', () {
      final catalogue = LocalAudioCompleted(id: 'cat_track_1', timestamp: 1000);
      final freeze = LocalAudioCompleted(
        id: TypeConstants.streakFreeze,
        timestamp: 2000,
      );
      final personal = LocalAudioCompleted(
        id: personalAudioSessionId(const Duration(minutes: 10)),
        timestamp: 3000,
      );
      final local = LocalAllStats.empty().copyWith(
        audioCompleted: [catalogue, freeze, personal],
        totalTracksCompleted: 2,
        totalTimeListened: 900000,
      );

      final upload = StatsManager.statsForServerUpload(local);
      expect(kSyncPersonalSessions, isFalse);
      expect(upload.audioCompleted, [catalogue, freeze]);
      expect(upload.totalTracksCompleted, 1);
      expect(upload.totalTimeListened, 300000);
      // Original local snapshot remains intact.
      expect(local.audioCompleted!.length, 3);
      expect(local.totalTracksCompleted, 2);
    });

    test('PendingEndScreen.start redacts private title and file path', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const entry = PersonalAudioEntry(
        track: PersonalAudioTrack(
          id: 'secret-uuid-99',
          title: 'Private Therapy Recording',
          fileName: 'secret-uuid-99.m4a',
          durationMs: 60999,
          addedAtMs: 1700000000000,
        ),
        filePath: '/data/user/0/app/no_backup/personal_audio/secret-uuid-99.m4a',
        fileExists: true,
      );
      final request = personalAudioPlaybackRequest(
        entry,
        systemTitle: 'Personal meditation',
      );

      await PendingEndScreen.start(prefs, request, null);
      final raw = prefs.getString(PendingEndScreen.prefsKey);
      expect(raw, isNotNull);
      expect(raw, isNot(contains('Private Therapy Recording')));
      expect(raw, isNot(contains('secret-uuid-99')));
      expect(raw, isNot(contains('no_backup')));
      expect(raw, contains('Personal meditation'));
    });

    test('sub-second personal durations leave zero residual in server upload', () {
      const rawMs = 60999;
      final id = personalAudioSessionId(const Duration(milliseconds: rawMs));
      expect(id, 'personal-60');
      final alignedMs = personalAudioSessionDuration(id)!.inMilliseconds;
      expect(alignedMs, 60000);

      final local = AudioCompletionTracker.updateStatsWithCompletedAudio(
        stats: LocalAllStats.empty(),
        audioCompleted: LocalAudioCompleted(id: id, timestamp: 1700000000000),
        duration: alignedMs,
      );
      final upload = StatsManager.statsForServerUpload(local);
      expect(upload.audioCompleted, isEmpty);
      expect(upload.totalTracksCompleted, 0);
      expect(upload.totalTimeListened, 0);
    });

    test(
      'repeated personal listening time stays local and is withheld from server uploads',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);

        // 1. Catalogue session (5 min) -> uploaded.
        await manager.addAudioCompleted(
          LocalAudioCompleted(id: 'cat_track_1', timestamp: 1000),
          300000,
        );
        final postsAfterFirst = recorder.posted.length;
        expect(postsAfterFirst, greaterThanOrEqualTo(1));
        expect(recorder.posted.last.totalTimeListened, 300000);

        // 2. Personal completion (10 min) + repeated personal playthrough (10 min).
        await manager.addAudioCompleted(
          LocalAudioCompleted(
            id: personalAudioSessionId(const Duration(minutes: 10)),
            timestamp: 2000,
          ),
          600000,
          skipPost: true,
        );
        await manager.addRepeatListeningTime(600000, isPersonalAudio: true);
        // Repeat personal time did not trigger an upload of personal duration.
        expect(recorder.posted.length, postsAfterFirst);

        // Local total reflects catalogue (5m) + personal (10m) + repeat (10m) = 25m.
        final localStats = await manager.localAllStats;
        expect(localStats.totalTimeListened, 1500000);

        // 3. Simulate app restart and verify repeat exclusion persists on next upload.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        await manager.addAudioCompleted(
          LocalAudioCompleted(id: 'cat_track_2', timestamp: 3000),
          180000,
        );
        expect(recorder.posted.length, greaterThan(postsAfterFirst));
        // Only catalogue durations (300000 + 180000) reach the server.
        expect(recorder.posted.last.totalTimeListened, 480000);
        expect(recorder.posted.last.totalTracksCompleted, 2);
      },
    );

    test(
      'deleting a personal session from history keeps its listening time out of server uploads across restarts',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catalogue = LocalAudioCompleted(
          id: 'cat_track_1',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catalogue, 300000);
        final postsAfterCatalogue = recorder.posted.length;
        expect(recorder.posted.last.totalTimeListened, 300000);

        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.flushPendingPost();
        expect(recorder.posted.length, postsAfterCatalogue);

        // Deleting the personal session does not POST and transfers its duration
        // to the local-only exclusion offset while keeping local total time (15m).
        await manager.removeAudioCompleted(personal);
        expect(recorder.posted.length, postsAfterCatalogue);
        final afterDelete = await manager.readLocalStats();
        expect(afterDelete.audioCompleted, [catalogue]);
        expect(afterDelete.totalTracksCompleted, 1);
        expect(afterDelete.totalTimeListened, 900000);

        // Re-deleting an absent personal session is a no-op (no double exclusion).
        await manager.removeAudioCompleted(personal);

        // Restart and trigger a server sync: only the 5m catalogue time uploads.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        recorder.remoteStats = LocalAllStats.empty().copyWith(
          audioCompleted: [catalogue],
          totalTracksCompleted: 1,
          totalTimeListened: 300000,
          updated: catalogue.timestamp,
        );
        await manager.sync(force: true);

        expect(recorder.posted.length, postsAfterCatalogue + 1);
        expect(recorder.posted.last.totalTimeListened, 300000);
        expect(recorder.posted.last.totalTracksCompleted, 1);
        expect(recorder.posted.last.audioCompleted, [catalogue]);

        // Local total still reflects 15m after merge.
        final reloaded = await manager.readLocalStats();
        expect(reloaded.totalTimeListened, 900000);
      },
    );

    test(
      'editing a personal or catalogue session timestamp preserves excluded personal repeat time',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        final now = DateTime(2026, 12, 28, 15);
        manager.setCurrentDateForTesting(now);

        final catalogue = LocalAudioCompleted(
          id: 'cat_track_1',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        // 5m catalogue + 10m personal + 10m personal repeat = 25m local.
        await manager.addAudioCompleted(catalogue, 300000);
        final postsAfterCatalogue = recorder.posted.length;
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.addRepeatListeningTime(600000, isPersonalAudio: true);
        expect(recorder.posted.length, postsAfterCatalogue);

        // 1. Edit the personal session timestamp: stays local, preserves repeat offset.
        final movedPersonal = personal.copyWith(
          timestamp: DateTime(2026, 12, 28, 11).millisecondsSinceEpoch,
        );
        expect(
          await manager.replaceAudioCompleted(
            original: personal,
            replacement: movedPersonal,
          ),
          isTrue,
        );
        expect(recorder.posted.length, postsAfterCatalogue);

        // 2. Edit the catalogue session timestamp: uploads ONLY 5m catalogue time.
        final movedCatalogue = catalogue.copyWith(
          timestamp: DateTime(2026, 12, 28, 8).millisecondsSinceEpoch,
        );
        expect(
          await manager.replaceAudioCompleted(
            original: catalogue,
            replacement: movedCatalogue,
          ),
          isTrue,
        );
        expect(recorder.posted.length, postsAfterCatalogue + 1);
        expect(recorder.posted.last.totalTimeListened, 300000);
        expect(recorder.posted.last.totalTracksCompleted, 1);
        expect(recorder.posted.last.audioCompleted, [movedCatalogue]);

        // Local stats keep full 25m and both edited timestamps across restart.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        final reloaded = await manager.readLocalStats();
        expect(reloaded.totalTimeListened, 1500000);
        expect(
          reloaded.audioCompleted!.map((e) => e.timestamp),
          unorderedEquals([movedCatalogue.timestamp, movedPersonal.timestamp]),
        );
      },
    );

    test(
      'personal-only completion and deletion never create pending uploads or POSTs',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.flushPendingPost();
        expect(recorder.calls, isEmpty);

        // Replayed personal completion also stays strictly local.
        final recordedAgain = await manager.addAudioCompleted(
          personal,
          600000,
          deferUpload: true,
        );
        expect(recordedAgain, isFalse);
        await manager.flushPendingPost();
        expect(recorder.calls, isEmpty);

        // Deleting the only personal session makes no server POST either.
        await manager.removeAudioCompleted(personal);
        expect(recorder.calls, isEmpty);

        // Restart and sync: requireServer must stay false (no stuck pending debt).
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        await manager.sync(force: true);
        expect(recorder.fetchRequireServerCalls, [false]);
      },
    );

    test(
      'preserves #940 pending catalogue retry across personal activity and restarts',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catalogue = LocalAudioCompleted(
          id: 'cat_offline_1',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        // Catalogue session completes offline with deferUpload (durable #940 retry).
        recorder.onPost = (_, {required force, required requireUpload}) async {
          throw StateError('Stats upload requires an account');
        };
        await manager.addAudioCompleted(catalogue, 300000, deferUpload: true);
        await expectLater(manager.flushPendingPost(), throwsStateError);

        // Personal session + repeat + edit happen while catalogue upload is pending.
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.addRepeatListeningTime(600000, isPersonalAudio: true);
        await manager.replaceAudioCompleted(
          original: personal,
          replacement: personal.copyWith(
            timestamp: DateTime(2026, 12, 28, 10, 30).millisecondsSinceEpoch,
          ),
        );

        // Restart, come back online, sync -> #940 retries with requireServer/requireUpload
        // and uploads only the 5m catalogue session.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        recorder.onPost = null;
        await manager.sync();

        expect(recorder.fetchRequireServerCalls, contains(true));
        expect(recorder.calls, hasLength(1));
        expect(recorder.calls.single.requireUpload, isTrue);
        expect(recorder.calls.single.force, isFalse);
        expect(recorder.calls.single.stats.totalTimeListened, 300000);
        expect(recorder.calls.single.stats.totalTracksCompleted, 1);
        expect(
          recorder.calls.single.stats.audioCompleted!.single.toJson(),
          catalogue.toJson(),
        );
      },
    );

    test(
      'deleting the last catalogue session while personal sessions remain force-posts empty filtered history',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catalogue = LocalAudioCompleted(
          id: 'cat_last',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        // Pending upload fails while offline, user deletes last catalogue
        // session leaving only personal session -> restart + sync force-uploads
        // empty filtered history while keeping personal time out of the payload.
        recorder.onPost = (_, {required force, required requireUpload}) async {
          throw Exception('offline');
        };
        await manager.addAudioCompleted(catalogue, 300000, deferUpload: true);
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.removeAudioCompleted(catalogue);

        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        recorder.onPost = null;
        await manager.sync();

        expect(recorder.calls, hasLength(1));
        expect(recorder.calls.single.force, isTrue);
        expect(recorder.calls.single.requireUpload, isTrue);
        expect(recorder.calls.single.stats.audioCompleted, isEmpty);
        expect(recorder.calls.single.stats.totalTracksCompleted, 0);
        // Catalogue delete keeps prior catalogue listening time (5m) and still
        // withholds the 10m personal session from the upload payload.
        expect(recorder.calls.single.stats.totalTimeListened, 300000);

        // Local personal session survives untouched alongside the 15m local total.
        final local = await manager.readLocalStats();
        expect(local.audioCompleted!.single.toJson(), personal.toJson());
        expect(local.totalTracksCompleted, 1);
        expect(local.totalTimeListened, 900000);
      },
    );

    test(
      'merge reconciles catalogue totals cleanly in both normal and dummy-track reduction branches',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catLocal = LocalAudioCompleted(
          id: 'cat_1',
          timestamp: DateTime(2026, 12, 28, 8).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final deletedPersonal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 5)),
          timestamp: DateTime(2026, 12, 28, 9, 30).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catLocal, 300000);
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.addAudioCompleted(
          deletedPersonal,
          300000,
          deferUpload: true,
        );
        await manager.removeAudioCompleted(deletedPersonal);

        // 1. Normal merge: remote has 20m catalogue across 2 sessions.
        final catRemote = LocalAudioCompleted(
          id: 'cat_2',
          timestamp: DateTime(2026, 12, 27, 8).millisecondsSinceEpoch,
        );
        recorder.remoteStats = LocalAllStats.empty().copyWith(
          audioCompleted: [catLocal, catRemote],
          totalTracksCompleted: 2,
          totalTimeListened: 1200000,
          updated: now.millisecondsSinceEpoch,
        );
        await manager.sync(force: true);

        // Local = 20m cat + 10m personal + 5m deleted personal = 35m; upload = 20m.
        var local = await manager.readLocalStats();
        expect(local.totalTimeListened, 2100000);
        expect(local.totalTracksCompleted, 3);
        expect(recorder.posted.last.totalTimeListened, 1200000);
        expect(recorder.posted.last.totalTracksCompleted, 2);

        // 2. Authoritative dummy-track remote edit *reduces* catalogue time to 2m.
        final dummy = LocalAudioCompleted(
          id: 'dummy-track-edit',
          timestamp: DateTime(2026, 12, 28, 11).millisecondsSinceEpoch,
        );
        recorder.remoteStats = LocalAllStats.empty().copyWith(
          audioCompleted: [dummy],
          totalTracksCompleted: 1,
          totalTimeListened: 120000,
          updated: now.millisecondsSinceEpoch,
        );
        await manager.sync(force: true);

        // Local preserves personal row (10m) + excluded deleted personal (5m) + 2m = 17m.
        local = await manager.readLocalStats();
        expect(local.totalTimeListened, 1020000);
        expect(local.totalTracksCompleted, 2);
        expect(local.audioCompleted!.map((e) => e.id), unorderedEquals([
          dummy.id,
          personal.id,
        ]));
        // Upload reflects the authoritative 2m reduction without personal leakage.
        expect(recorder.posted.last.totalTimeListened, 120000);
        expect(recorder.posted.last.totalTracksCompleted, 1);
        expect(recorder.posted.last.audioCompleted, [dummy]);
      },
    );

    test(
      'restoreFromBackup preserves local personal history and pending upload while uploading only catalogue time',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final cat = LocalAudioCompleted(
          id: 'cat_1',
          timestamp: DateTime(2026, 12, 28, 8).millisecondsSinceEpoch,
        );
        recorder.onPost = (_, {required force, required requireUpload}) async {
          throw Exception('offline');
        };
        await manager.addAudioCompleted(cat, 300000, deferUpload: true);
        await manager.addRepeatListeningTime(600000, isPersonalAudio: true);

        // Restore an older catalogue-only backup snapshot (5m) while offline.
        final backup = LocalAllStats.empty().copyWith(
          audioCompleted: [cat],
          totalTracksCompleted: 1,
          totalTimeListened: 300000,
        );
        await manager.restoreFromBackup(backup);

        // Restart, come online: pending upload and local personal repeat time
        // survived restore, and the upload payload is the full 5m catalogue time.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        recorder.onPost = null;
        await manager.sync();

        expect(recorder.calls, hasLength(1));
        expect(recorder.calls.single.requireUpload, isTrue);
        expect(recorder.calls.single.stats.totalTimeListened, 300000);
        expect((await manager.readLocalStats()).totalTimeListened, 900000);
      },
    );

    test(
      'migrates legacy repeat-time preference into stats JSON and rolls back on write failure',
      () async {
        final store = _FailingWritePrefsStore();
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        final cat = LocalAudioCompleted(id: 'cat_1', timestamp: 1000);
        final legacyStats = LocalAllStats.empty().copyWith(
          audioCompleted: [cat],
          totalTracksCompleted: 1,
          totalTimeListened: 900000,
        );
        await store.setValue(
          'String',
          'flutter.${SharedPreferenceConstants.localAllStatsKey}',
          jsonEncode(legacyStats.toJson()),
        );
        await store.setValue(
          'Int',
          'flutter.local_personal_repeat_listening_time_ms',
          600000,
        );

        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);

        // Write failure during repeat rolls back both stats and excluded offset.
        store.failLocalStatsWrite = true;
        await expectLater(
          manager.addRepeatListeningTime(300000, isPersonalAudio: true),
          throwsStateError,
        );
        expect(manager.currentStats!.totalTimeListened, 900000);
        store.failLocalStatsWrite = false;

        // Next catalogue completion migrates the legacy 600000ms into stats JSON,
        // removes the legacy key, and uploads only catalogue time (300000 + 180000).
        await manager.addAudioCompleted(
          LocalAudioCompleted(id: 'cat_2', timestamp: 2000),
          180000,
        );
        expect(recorder.posted.last.totalTimeListened, 480000);
        expect(
          prefs.containsKey('local_personal_repeat_listening_time_ms'),
          isFalse,
        );
        final savedJson =
            jsonDecode(
                  prefs.getString(SharedPreferenceConstants.localAllStatsKey)!,
                )
                as Map<String, dynamic>;
        expect(savedJson['_localPersonalExcludedTimeMs'], 600000);
      },
    );

    test(
      'in-flight POST does not clear pending upload when a newer catalogue session completes',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final firstStarted = Completer<void>();
        final releaseFirst = Completer<void>();
        var postCount = 0;
        recorder.onPost = (_, {required force, required requireUpload}) async {
          postCount++;
          if (postCount == 1) {
            firstStarted.complete();
            await releaseFirst.future;
          }
        };

        final catA = LocalAudioCompleted(
          id: 'cat_a',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final catB = LocalAudioCompleted(
          id: 'cat_b',
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catA, 300000, deferUpload: true);
        final flushFuture = manager.flushPendingPost();
        await firstStarted.future;

        // Catalogue B arrives while POST(A) is still in flight.
        await manager.addAudioCompleted(catB, 180000, deferUpload: true);
        releaseFirst.complete();
        await flushFuture;

        expect(recorder.calls, hasLength(2));
        expect(recorder.calls.first.stats.audioCompleted, [catA]);
        expect(recorder.calls.last.stats.audioCompleted, [catA, catB]);
        expect(recorder.calls.last.stats.totalTimeListened, 480000);
      },
    );

    test(
      'StatsBackupService snapshots and offline fallback syncs stay catalogue-only without double-counting',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final backupService = StatsBackupService(prefs: prefs);
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        // Mirror real StatsService.postStats: every POST backs up the exact
        // payload it receives (already filtered by statsForServerUpload).
        recorder.onPost = (
          stats, {
          required force,
          required requireUpload,
        }) async {
          await backupService.backupStats(stats, 'user-1', force: force);
        };
        // Mirror real StatsService.fetchAllStats offline fallback: reads the
        // latest backup written by StatsBackupService.
        recorder.onFetch = ({required requireServer}) async {
          return await backupService.getLatestBackup('user-1') ??
              LocalAllStats.empty();
        };

        final catalogue = LocalAudioCompleted(
          id: 'cat_1',
          timestamp: DateTime(2026, 12, 28, 8).millisecondsSinceEpoch,
        );
        final personalKeep = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personalDel = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 4)),
          timestamp: DateTime(2026, 12, 28, 9, 30).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catalogue, 300000);
        await manager.addAudioCompleted(personalKeep, 600000, deferUpload: true);
        await manager.addRepeatListeningTime(600000, isPersonalAudio: true);
        await manager.addAudioCompleted(personalDel, 240000, deferUpload: true);
        await manager.removeAudioCompleted(personalDel);
        // Local = 5m cat + 10m personal + 10m repeat + 4m deleted personal = 29m.
        expect((await manager.readLocalStats()).totalTimeListened, 1740000);

        // Two consecutive fallback syncs must NOT double-count excluded time.
        await manager.sync(force: true);
        await manager.sync(force: true);
        expect((await manager.readLocalStats()).totalTimeListened, 1740000);
        expect(recorder.posted.last.totalTimeListened, 300000);
        expect(recorder.posted.last.totalTracksCompleted, 1);

        // Restoring the real StatsBackupService snapshot captured above preserves
        // local personal history and uploads only the 5m catalogue time.
        final savedBackup = await backupService.getLatestBackup('user-1');
        expect(savedBackup, isNotNull);
        expect(savedBackup!.totalTimeListened, 300000);
        await manager.restoreFromBackup(savedBackup);
        final afterRestore = await manager.readLocalStats();
        expect(
          afterRestore.audioCompleted!.map((e) => e.id),
          unorderedEquals([catalogue.id, personalKeep.id]),
        );
        expect(afterRestore.totalTimeListened, 1740000);
        expect(afterRestore.totalTracksCompleted, 2);
        expect(recorder.posted.last.totalTimeListened, 300000);
        expect(recorder.posted.last.totalTracksCompleted, 1);
      },
    );

    test(
      'failed duplicate replay across clearAllStats cannot resurrect pending upload',
      () async {
        final store = _FailingWritePrefsStore();
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final cat = LocalAudioCompleted(
          id: 'cat_old_account',
          timestamp: DateTime(2026, 12, 28, 8).millisecondsSinceEpoch,
        );
        await manager.addAudioCompleted(cat, 300000, deferUpload: true);

        // Suspend the duplicate replay right inside its prefs write, run
        // clearAllStats() while suspended, then fail the suspended write.
        final replayWriteStarted = Completer<void>();
        final releaseReplayWrite = Completer<bool>();
        store.onSetLocalStats = (key, value) {
          if (!replayWriteStarted.isCompleted) {
            replayWriteStarted.complete();
            return releaseReplayWrite.future;
          }
          return Future.value(true);
        };
        final replayFuture = manager.addAudioCompleted(
          cat,
          300000,
          deferUpload: true,
        );
        await replayWriteStarted.future;
        await manager.clearAllStats();
        releaseReplayWrite.complete(false);
        await expectLater(replayFuture, throwsStateError);
        store.onSetLocalStats = null;

        // Next sync on a new account must NOT requireServer or force-post empty.
        recorder.remoteStats = LocalAllStats.empty().copyWith(
          audioCompleted: [
            LocalAudioCompleted(
              id: 'cat_new_account',
              timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
            ),
          ],
          totalTracksCompleted: 1,
          totalTimeListened: 300000,
          updated: now.millisecondsSinceEpoch,
        );
        await manager.sync(force: true);
        expect(recorder.fetchRequireServerCalls, [false]);
        expect(recorder.calls.last.force, isFalse);
        expect(recorder.calls.last.stats.totalTracksCompleted, 1);
      },
    );

    test(
      'real StatsService enforces logged-out requireUpload failure and succeeds after sign-in',
      () async {
        SharedPreferences.setMockInitialValues({
          SharedPreferenceConstants.isLoggedIn: false,
        });
        final prefs = await SharedPreferences.getInstance();
        final realService = StatsService(
          httpApiService: HttpApiService(),
          prefs: prefs,
        );
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: realService);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final cat = LocalAudioCompleted(
          id: 'cat_logged_out',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(cat, 300000, deferUpload: true);
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);

        // Real StatsService throws StateError when requireUpload is true and logged out.
        await expectLater(manager.flushPendingPost(), throwsStateError);
        // Real StatsService also throws on fetchAllStats(requireServer: true) while logged out.
        await expectLater(manager.sync(), throwsStateError);

        // After restart and sign-in, pending obligation is still durable and
        // uploads only the 5m catalogue session.
        await prefs.setBool(SharedPreferenceConstants.isLoggedIn, true);
        final recorder = _RecordingStatsService(prefs);
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        await manager.sync();

        expect(recorder.fetchRequireServerCalls, [true]);
        expect(recorder.calls, hasLength(1));
        expect(recorder.calls.single.requireUpload, isTrue);
        expect(recorder.calls.single.stats.totalTimeListened, 300000);
        expect(
          recorder.calls.single.stats.audioCompleted!.single.toJson(),
          cat.toJson(),
        );
      },
    );

    test(
      'overlapping failed catalogue or personal write never clears another completion pending upload',
      () async {
        final store = _FailingWritePrefsStore();
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesStorePlatform.instance = store;
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catA = LocalAudioCompleted(
          id: 'cat_overlap_a',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final catB = LocalAudioCompleted(
          id: 'cat_overlap_b',
          timestamp: DateTime(2026, 12, 28, 9, 30).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        // 1. Suspend catA's write; let catB overlap and succeed while catA is in
        //    flight, then fail catA's write. catB's pending upload must survive.
        final catAWriteStarted = Completer<void>();
        final releaseCatAWrite = Completer<bool>();
        var writeCalls = 0;
        store.onSetLocalStats = (key, value) {
          writeCalls++;
          if (writeCalls == 1) {
            catAWriteStarted.complete();
            return releaseCatAWrite.future;
          }
          return Future.value(true);
        };

        final catAFuture = manager.addAudioCompleted(
          catA,
          300000,
          deferUpload: true,
        );
        await catAWriteStarted.future;
        await manager.addAudioCompleted(catB, 180000, deferUpload: true);
        releaseCatAWrite.complete(false);
        await expectLater(catAFuture, throwsStateError);
        store.onSetLocalStats = null;

        // 2. A subsequent failing personal write must also preserve pending upload.
        store.failLocalStatsWrite = true;
        await expectLater(
          manager.addAudioCompleted(personal, 600000, deferUpload: true),
          throwsStateError,
        );
        store.failLocalStatsWrite = false;

        // 3. Reload preferences from the backing store to simulate a real
        //    process restart and verify the failed personal session is absent
        //    while catB's durable pending upload survived on disk.
        await prefs.reload();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);
        final diskStats = await manager.readLocalStats();
        expect(
          diskStats.audioCompleted!.map((e) => e.id),
          isNot(contains(personal.id)),
        );
        await manager.sync();
        expect(recorder.fetchRequireServerCalls, [true]);
        expect(recorder.calls, hasLength(1));
        expect(recorder.calls.single.requireUpload, isTrue);
      },
    );

    test(
      'corrupt local stats JSON with nonzero exclusion offset resets offset and recovers from remote',
      () async {
        SharedPreferences.setMockInitialValues({
          SharedPreferenceConstants.localAllStatsKey: jsonEncode({
            'totalTracksCompleted': 'not-an-int',
            '_localPersonalExcludedTimeMs': 600000,
          }),
        });
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final now = DateTime(2026, 12, 28, 12);
        final remoteCat = LocalAudioCompleted(
          id: 'cat_remote_recovered',
          timestamp: DateTime(2026, 12, 27, 9).millisecondsSinceEpoch,
        );
        recorder.remoteStats = LocalAllStats.empty().copyWith(
          audioCompleted: [remoteCat],
          totalTracksCompleted: 1,
          totalTimeListened: 300000,
          updated: remoteCat.timestamp,
        );

        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setCurrentDateForTesting(now);

        final newCat = LocalAudioCompleted(
          id: 'cat_new',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        await manager.addAudioCompleted(newCat, 300000);

        // Remote history was recovered and the stale 600s offset was cleared.
        expect(recorder.posted.last.totalTracksCompleted, 2);
        expect(recorder.posted.last.totalTimeListened, 600000);
        expect(
          recorder.posted.last.audioCompleted!.map((e) => e.id),
          unorderedEquals([remoteCat.id, newCat.id]),
        );
      },
    );

    test(
      'stale in-flight sync GET cannot resurrect a catalogue session deleted concurrently',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final recorder = _RecordingStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: recorder);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 28, 12);
        manager.setCurrentDateForTesting(now);

        final catalogue = LocalAudioCompleted(
          id: 'cat_del_race',
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catalogue, 300000);
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);

        final fetchStarted = Completer<void>();
        final releaseFetch = Completer<LocalAllStats>();
        recorder.onFetch = ({required requireServer}) {
          fetchStarted.complete();
          return releaseFetch.future;
        };

        final syncFuture = manager.sync(force: true);
        await fetchStarted.future;

        // While GET is in flight, user deletes the last catalogue session.
        await manager.removeAudioCompleted(catalogue);
        final postsAfterDelete = recorder.calls.length;
        expect(recorder.calls.last.force, isTrue);
        expect(recorder.calls.last.stats.audioCompleted, isEmpty);

        // Now the stale GET returns containing the deleted catalogue session.
        releaseFetch.complete(
          LocalAllStats.empty().copyWith(
            audioCompleted: [catalogue],
            totalTracksCompleted: 1,
            totalTimeListened: 300000,
            updated: catalogue.timestamp,
          ),
        );
        await syncFuture;

        // Stale sync must neither resurrect the deleted session nor re-post it.
        expect(recorder.calls.length, postsAfterDelete);
        final local = await manager.readLocalStats();
        expect(local.audioCompleted!.single.toJson(), personal.toJson());
      },
    );

    test(
      'AudioSessionTracker completion suppresses launch_replay abandon for personal audio',
      () async {
        SharedPreferences.setMockInitialValues({});
        final events = <String>[];
        final prevSink = AudioSessionTracker.logSink;
        AudioSessionTracker.logSink = (name, params) async {
          events.add(name);
        };
        addTearDown(() {
          AudioSessionTracker.logSink = prevSink;
          AudioSessionTracker.instance.resetForTesting();
        });

        AudioSessionTracker.instance.resetForTesting();
        await AudioSessionTracker.instance.onStarted(
          fileId: kPersonalAudioAnalyticsFileId,
          guide: kPersonalAudioAnalyticsGuide,
          durationMs: 600000,
          startSource: 'personal_audio',
        );
        expect(events, [AnalyticsEventConstants.audioSessionStarted]);

        // Simulate app restart while persisted in-progress session exists and
        // native completion replays during the launch grace window.
        AudioSessionTracker.instance.resetForTesting();
        final replayFuture = AudioSessionTracker.instance.replayIfAbandoned(
          completionGrace: const Duration(milliseconds: 80),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await AudioSessionTracker.instance.onCompleted(
          fileId: kPersonalAudioAnalyticsFileId,
        );
        await replayFuture;

        expect(
          events,
          isNot(contains(AnalyticsEventConstants.audioSessionAbandoned)),
        );
      },
    );
  });
}
