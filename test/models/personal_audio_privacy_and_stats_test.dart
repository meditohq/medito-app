import 'package:flutter_test/flutter_test.dart';
import 'package:medito/constants/strings/analytics_event_constants.dart';
import 'package:medito/constants/types/type_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/timer/timer_session.dart';
import 'package:medito/providers/player/player_provider.dart';
import 'package:medito/services/network/http_api_service.dart';
import 'package:medito/services/stats_service.dart';
import 'package:medito/utils/audio_completion_tracker.dart';
import 'package:medito/utils/audio_session_tracker.dart';
import 'package:medito/utils/pending_end_screen.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingStatsService extends StatsService {
  _RecordingStatsService(SharedPreferences prefs)
    : super(httpApiService: HttpApiService(), prefs: prefs);

  final List<LocalAllStats> posted = [];

  @override
  Future<void> postStats(LocalAllStats stats, {bool force = false}) async {
    posted.add(stats);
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
        manager.resetForTesting();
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
