import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/analytics_event_constants.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/constants/types/type_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/stats/all_stats_model.dart';
import 'package:medito/models/timer/timer_session.dart';
import 'package:medito/providers/player/player_provider.dart';
import 'package:medito/services/network/http_api_service.dart';
import 'package:medito/services/stats_service.dart';
import 'package:medito/utils/audio_completion_tracker.dart';
import 'package:medito/utils/audio_session_tracker.dart';
import 'package:medito/utils/pending_end_screen.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:medito/utils/stats_updater.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _FakeCloudStatsService extends StatsService {
  _FakeCloudStatsService(SharedPreferences prefs)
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
    // Round-trip through the wire AllStats JSON contract (encode + decode),
    // matching what the backend stores and returns on sign-in or device switch.
    final wire = jsonDecode(jsonEncode(stats.toAllStats().toJson()))
        as Map<String, dynamic>;
    remoteStats = LocalAllStats.fromAllStats(
      AllStats.fromJson(wire),
    );
    calls.add(_PostedCall(stats, force: force, requireUpload: requireUpload));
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

  group('Personal audio stats sync', () {
    setUp(() => clearRecordedCompletionsForTesting());
    tearDown(() => StatsManager().resetForTesting());

    test('records personal completion without polluting tracksChecked', () {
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

    test(
      'syncs personal sessions and repeat listening time (date and length only, never title or path)',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cloud = _FakeCloudStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(now);

        const entry = PersonalAudioEntry(
          track: PersonalAudioTrack(
            id: 'secret-uuid-sync',
            title: 'Private Grief Meditation',
            fileName: 'secret-uuid-sync.mp3',
            durationMs: 600000,
            addedAtMs: 1700000000000,
          ),
          filePath: '/data/user/0/app/no_backup/personal_audio/secret-uuid-sync.mp3',
          fileExists: true,
        );
        final request = personalAudioPlaybackRequest(
          entry,
          systemTitle: 'Personal meditation',
        );

        final first = LocalAudioCompleted(
          id: request.trackId,
          timestamp: DateTime(2026, 12, 29, 9).millisecondsSinceEpoch,
        );
        final secondSameDay = LocalAudioCompleted(
          id: request.trackId,
          timestamp: DateTime(2026, 12, 29, 11).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(first, request.duration);
        await manager.addRepeatListeningTime(request.duration);
        await manager.addAudioCompleted(secondSameDay, request.duration);

        expect(cloud.posted, hasLength(3));
        final uploaded = cloud.posted.last;
        expect(uploaded.totalTracksCompleted, 2);
        expect(uploaded.totalTimeListened, 1800000);
        expect(uploaded.tracksChecked, isEmpty);
        expect(uploaded.audioCompleted, [first, secondSameDay]);

        final wireJson = uploaded.toAllStats().toJson().toString();
        expect(wireJson, contains('personal-600'));
        expect(wireJson, isNot(contains('Private Grief Meditation')));
        expect(wireJson, isNot(contains('secret-uuid-sync')));
        expect(wireJson, isNot(contains('no_backup')));
      },
    );

    test(
      'streak with personal-only days survives signing out and signing back in',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cloud = _FakeCloudStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setStatsForTesting(LocalAllStats.empty());
        final day3 = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(day3);

        final catalogueDay1 = LocalAudioCompleted(
          id: 'cat_day_1',
          timestamp: DateTime(2026, 12, 27, 9).millisecondsSinceEpoch,
        );
        final personalDay2 = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 28, 9).millisecondsSinceEpoch,
        );
        final personalDay3 = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 15)),
          timestamp: DateTime(2026, 12, 29, 9).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(catalogueDay1, 300000);
        await manager.addAudioCompleted(personalDay2, 600000);
        await manager.addAudioCompleted(personalDay3, 900000);
        await manager.addRepeatListeningTime(300000);

        final beforeSignOut = await manager.readLocalStats();
        expect(beforeSignOut.streakCurrent, 3);
        expect(beforeSignOut.streakLongest, 3);
        expect(beforeSignOut.totalTracksCompleted, 3);
        expect(beforeSignOut.totalTimeListened, 2100000);

        // Sign out clears all local stats and simulates a fresh process / device.
        await manager.clearAllStats();
        expect((await manager.readLocalStats()).streakCurrent, 0);
        expect((await manager.readLocalStats()).audioCompleted, isEmpty);

        // Sign back in on a clean StatsManager instance and sync from server.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setCurrentDateForTesting(day3);
        await manager.sync(force: true);

        final afterSignIn = await manager.readLocalStats();
        expect(afterSignIn.streakCurrent, 3);
        expect(afterSignIn.streakLongest, 3);
        expect(afterSignIn.totalTracksCompleted, 3);
        expect(afterSignIn.totalTimeListened, 2100000);
        expect(afterSignIn.tracksChecked, ['cat_day_1']);
        expect(
          afterSignIn.audioCompleted!.map((s) => '${s.id}@${s.timestamp}'),
          unorderedEquals([
            '${catalogueDay1.id}@${catalogueDay1.timestamp}',
            '${personalDay2.id}@${personalDay2.timestamp}',
            '${personalDay3.id}@${personalDay3.timestamp}',
          ]),
        );
      },
    );

    test(
      'preserves #940 durable upload retries for offline personal completions across restarts',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cloud = _FakeCloudStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(now);

        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 29, 10).millisecondsSinceEpoch,
        );

        // Personal completion finishes offline -> saved locally with pending upload.
        cloud.onPost = (_, {required force, required requireUpload}) async {
          throw Exception('offline');
        };
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await expectLater(manager.flushPendingPost(), throwsException);
        expect(cloud.calls, isEmpty);

        // Simulate app restart and coming back online; sync() retries with
        // requireServer=true and requireUpload=true (the #940 contract).
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setCurrentDateForTesting(now);
        cloud.onPost = null;
        await manager.sync();

        expect(cloud.fetchRequireServerCalls, [true]);
        expect(cloud.calls, hasLength(1));
        expect(cloud.calls.single.requireUpload, isTrue);
        expect(cloud.calls.single.force, isFalse);
        expect(cloud.calls.single.stats.totalTracksCompleted, 1);
        expect(cloud.calls.single.stats.totalTimeListened, 600000);
        expect(
          cloud.calls.single.stats.audioCompleted!.single.toJson(),
          personal.toJson(),
        );

        // Pending obligation is cleared after confirmation; next restart sync
        // within TTL skips fetch & upload entirely, and a forced sync does not
        // requireServer or requireUpload.
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setCurrentDateForTesting(now);
        await manager.sync();
        expect(cloud.fetchRequireServerCalls, [true]);
        expect(cloud.calls, hasLength(1));

        await manager.sync(force: true);
        expect(cloud.fetchRequireServerCalls, [true, false]);
        expect(cloud.calls.last.requireUpload, isFalse);
      },
    );

    test(
      'deleting the only personal session while upload is pending force-uploads empty history',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cloud = _FakeCloudStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(now);

        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 29, 10).millisecondsSinceEpoch,
        );

        cloud.onPost = (_, {required force, required requireUpload}) async {
          throw Exception('offline');
        };
        await manager.addAudioCompleted(personal, 600000, deferUpload: true);
        await manager.removeAudioCompleted(personal);

        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setCurrentDateForTesting(now);
        cloud.onPost = null;
        await manager.sync();

        expect(cloud.calls, hasLength(1));
        expect(cloud.calls.single.force, isTrue);
        expect(cloud.calls.single.requireUpload, isTrue);
        expect(cloud.calls.single.stats.audioCompleted, isEmpty);
        expect(cloud.calls.single.stats.totalTracksCompleted, 0);
      },
    );

    test(
      'handleStats and handleRepeatPlaythrough sync personal audio sessions end-to-end',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final cloud = _FakeCloudStatsService(prefs);
        final manager = StatsManager();
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setStatsForTesting(LocalAllStats.empty());
        final now = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(now);

        final trackId = personalAudioSessionId(const Duration(minutes: 10));
        final payload = {
          TypeConstants.trackIdKey: trackId,
          TypeConstants.durationIdKey: 600000,
          TypeConstants.fileIdKey: personalAudioFileId(
            const Duration(minutes: 10),
          ),
          TypeConstants.timestampIdKey: DateTime(
            2026,
            12,
            29,
            10,
          ).millisecondsSinceEpoch,
          TypeConstants.titleKey: 'Personal meditation',
        };

        expect(await handleStats(payload, statsManager: manager), isTrue);
        await manager.flushPendingPost();
        expect(cloud.posted, hasLength(1));
        expect(cloud.posted.last.audioCompleted!.single.id, trackId);
        expect(cloud.posted.last.totalTimeListened, 600000);

        final repeatPayload = {
          ...payload,
          TypeConstants.timestampIdKey: DateTime(
            2026,
            12,
            29,
            10,
            10,
          ).millisecondsSinceEpoch,
        };
        expect(
          await handleRepeatPlaythrough(repeatPayload, statsManager: manager),
          isTrue,
        );
        expect(cloud.posted, hasLength(2));
        expect(cloud.posted.last.totalTracksCompleted, 1);
        expect(cloud.posted.last.totalTimeListened, 1200000);
      },
    );

    test(
      'real StatsService keeps personal session pending while logged out and uploads after sign-in',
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
        final now = DateTime(2026, 12, 29, 12);
        manager.setCurrentDateForTesting(now);

        final personal = LocalAudioCompleted(
          id: personalAudioSessionId(const Duration(minutes: 10)),
          timestamp: DateTime(2026, 12, 29, 10).millisecondsSinceEpoch,
        );

        await manager.addAudioCompleted(personal, 600000, deferUpload: true);

        await expectLater(manager.flushPendingPost(), throwsStateError);
        await expectLater(manager.sync(), throwsStateError);

        await prefs.setBool(SharedPreferenceConstants.isLoggedIn, true);
        final cloud = _FakeCloudStatsService(prefs);
        manager.resetForTesting();
        await manager.initializeForTesting(statsService: cloud);
        manager.setCurrentDateForTesting(now);
        await manager.sync();

        expect(cloud.fetchRequireServerCalls, [true]);
        expect(cloud.calls, hasLength(1));
        expect(cloud.calls.single.requireUpload, isTrue);
        expect(cloud.calls.single.stats.totalTimeListened, 600000);
        expect(
          cloud.calls.single.stats.audioCompleted!.single.toJson(),
          personal.toJson(),
        );
      },
    );
  });
}
