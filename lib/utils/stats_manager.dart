import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/constants/types/type_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/services/network/http_api_service.dart';
import 'package:medito/services/stats_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/utils/audio_completion_tracker.dart';
import 'package:medito/services/home_widget_service.dart';
import 'package:medito/utils/consistency_score_history.dart';
import 'package:medito/utils/day_boundary.dart';
import 'package:medito/utils/logger.dart';

// Key Rules for a Normal Streak (Without Streak Freezes)
// 1.	Meditating every day increases the streak by 1. Each consecutive day of meditation adds to the streak.
// 2.	Missing a day resets the streak to 0. If the user skips meditation for a full calendar day, the next time they open the app, the streak will be reset.
// 3.	The streak only updates when the app is opened. If the user misses a day but does not open the app, the streak does not reset until they next launch it.
// 4.	Meditation must be completed before midnight. The streak is based on calendar days, so meditating after midnight will count as the next day's session.
// 5.	A new streak starts from 1 after a reset. If the streak is broken, meditating again starts a fresh streak from 1.

// Key Rules for Streak Freezes
// 	1.	Streak freezes prevent a reset but must be activated manually. If a user opens the app after missing a day, they will have the option to use a streak freeze before the streak resets.
// 	2.	Each streak freeze covers only one missed day. If a user misses multiple days, they need an equal number of streak freezes to restore their streak.
// 	3.	Streak freezes apply to specific missed days. If a freeze is used, it bridges the gap so the streak is not broken, but does not add to the streak counter since no meditation was completed.
// 	4.	The app only suggests a streak restoration if the user has enough streak freezes. If a user misses multiple days but does not have enough streak freezes to cover all of them, the app does not offer a partial restoration.
// 	5.	Streak freezes do not apply automatically. Users must choose to use them when they open the app after missing a day.
// 	6.	After using a streak freeze, meditating that day continues the streak. If a streak freeze is applied and the user meditates, the streak progresses as if no days were missed.
//  7. The streak applies to the days before today. The user can use multiple streak freezes to cover multiple days, but it will never restore a previously broken streak, only the current streak can be restored.

class StatsManager {
  static final StatsManager _instance = StatsManager._internal();
  factory StatsManager() => _instance;

  static const _syncLockKey = 'stats_sync_lock';
  static const _syncLockTimeout = Duration(seconds: 30);
  static const _syncTtl = Duration(seconds: 60);
  static const _localPersonalRepeatTimeKey =
      'local_personal_repeat_listening_time_ms';

  late StatsService _statsService;
  late SharedPreferences _prefs;
  LocalAllStats? _allStats;
  bool _isInitialized = false;
  Completer<void>? _initCompleter;
  DateTime? _testDate;
  DateTime? _lastSyncedAt;
  bool _dirty = false;
  Future<void>? _pendingPost;
  Duration _dayBoundaryOffset = Duration.zero;
  int _localPersonalRepeatListeningTimeMs = 0;

  // Bumped by clearAllStats. A sync that was already fetching when the stats
  // were cleared (sign-out, account deletion) drops its result instead of
  // writing the old account's history back.
  int _clearGeneration = 0;

  StatsManager._internal();

  Future<bool> _acquireLock() async {
    var prefs = _prefs;
    var lastLockTime = prefs.getInt(_syncLockKey) ?? 0;
    var now = _getCurrentDate().millisecondsSinceEpoch;

    if (now - lastLockTime > _syncLockTimeout.inMilliseconds) {
      var success = await prefs.setInt(_syncLockKey, now);
      if (!success) return false;

      var checkLock = prefs.getInt(_syncLockKey);
      return checkLock == now;
    }
    return false;
  }

  Future<void> _releaseLock() async {
    await _prefs.remove(_syncLockKey);
  }

  Future<void> initialize() async {
    if (_isInitialized) return;
    if (_initCompleter != null) {
      await _initCompleter!.future;
      return;
    }
    _initCompleter = Completer<void>();
    try {
      _prefs = await SharedPreferences.getInstance();
      _statsService = StatsService(
        httpApiService: HttpApiService(),
        prefs: _prefs,
      );
      await _loadLastSyncedAt(_prefs);
      _loadDayBoundaryOffset(_prefs);
      _localPersonalRepeatListeningTimeMs =
          _prefs.getInt(_localPersonalRepeatTimeKey) ?? 0;
      _isInitialized = true;
      _initCompleter!.complete();
    } catch (e) {
      AppLogger.e('STATS_MANAGER', 'Initialization failed', e);
      _initCompleter!.completeError(e);
      _initCompleter = null;
      rethrow;
    }
  }

  Future<void> _loadLastSyncedAt([SharedPreferences? prefsArg]) async {
    try {
      var prefs = prefsArg ?? _prefs;
      var lastSyncedTimestamp = prefs.getInt(
        SharedPreferenceConstants.statsLastSyncedAt,
      );
      if (lastSyncedTimestamp != null && lastSyncedTimestamp > 0) {
        _lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(
          lastSyncedTimestamp,
        );
      } else {
        _lastSyncedAt = null;
      }
    } catch (e) {
      // Handle case where SharedPreferences isn't initialized (e.g., in some tests)
      // In this case, we just leave _lastSyncedAt as null
      _lastSyncedAt = null;
    }
  }

  Future<void> _saveLastSyncedAt() async {
    try {
      var prefs = _prefs;
      if (_lastSyncedAt != null) {
        await prefs.setInt(
          SharedPreferenceConstants.statsLastSyncedAt,
          _lastSyncedAt!.millisecondsSinceEpoch,
        );
      } else {
        await prefs.remove(SharedPreferenceConstants.statsLastSyncedAt);
      }
    } catch (e) {
      // Handle case where SharedPreferences isn't initialized (e.g., in some tests)
      // Silently fail - this is OK in test scenarios
    }
  }

  Future<void> sync({bool force = false}) async {
    //dev.log'StatsManager: Starting sync (force: $force)');
    if (!_isInitialized) {
      await initialize();
    }

    // Early return if not forced and not dirty and within TTL
    if (!force) {
      final now = _getCurrentDate();
      final withinTtl =
          _lastSyncedAt != null && now.difference(_lastSyncedAt!) < _syncTtl;
      if (!_dirty && withinTtl) {
        //dev.log'StatsManager: Skipping sync - within TTL and not dirty');
        // Callers use sync() to populate _allStats. Skipping the network
        // round-trip must not leave the in-memory copy empty, otherwise the
        // next mutation starts from scratch and wipes the local history.
        _allStats ??= await _loadLocalAllStats();
        return;
      }
    }

    for (var i = 0; i < 3; i++) {
      if (await _acquireLock()) {
        try {
          await _doSync();
          return;
        } finally {
          await _releaseLock();
        }
      }
      if (i < 2) await Future.delayed(Duration(milliseconds: 100));
    }

    //dev.log'StatsManager: Failed to acquire sync lock after retries');
  }

  Future<void> _doSync() async {
    final generation = _clearGeneration;
    //dev.log'StatsManager: Fetching remote stats');
    var remoteStats = await _statsService.fetchAllStats();
    if (generation != _clearGeneration) return;

    // If we got empty stats but have valid local stats, keep the local stats
    // but still recalculate streak against current date
    if (remoteStats.totalTracksCompleted == 0 &&
        (remoteStats.audioCompleted?.isEmpty ?? true) &&
        _allStats != null &&
        _allStats!.totalTracksCompleted > 0) {
      //dev.log'StatsManager: Keeping local stats instead of empty remote stats');
      _allStats = calculateStreak(_allStats!);
      final newConsistencyScore = calculateConsistencyScore(_allStats!);
      _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);
      await _saveLocalAllStatsToSharedPrefs();
      return;
    }

    // Save the remote stats to a temporary variable instead of immediately
    // overwriting _allStats
    var tempRemoteStats = remoteStats;

    // Pass the remote stats to merge instead of overwriting first
    await _merge(tempRemoteStats);
    if (generation != _clearGeneration) {
      _allStats = LocalAllStats.empty();
      return;
    }

    if (_allStats != null) {
      // Store the current streak values before recalculating
      var currentStreak = _allStats!.streakCurrent;
      var longestStreak = _allStats!.streakLongest;

      // Only recalculate streak in production, not during tests
      try {
        //dev.log'StatsManager: Calculating streak');
        _allStats = calculateStreak(_allStats!);
      } catch (_) {
        _allStats = _allStats!.copyWith(
          streakCurrent: currentStreak,
          streakLongest: longestStreak,
        );
      }

      final newConsistencyScore = calculateConsistencyScore(_allStats!);
      _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);

      await saveConsistencyScoreHistory(newConsistencyScore);
      await _saveLocalAllStatsToSharedPrefs();
      await _postStatsForSync(_allStats!);
      // Mark as synced and clear dirty flag after successful POST
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;

      // Update home widget (fire-and-forget to avoid blocking)
      HomeWidgetService.updateWidgetFromStats(_allStats!).catchError((e) {
        // Silently fail - widget updates are not critical
      });
    } else {
      throw Exception("Stats are null");
    }

    //dev.log'StatsManager: Sync completed');
  }

  /// Reads saved progress without attempting a network sync, even when empty.
  Future<LocalAllStats> readLocalStats() async {
    await initialize();
    final generation = _clearGeneration;
    final local = _allStats ?? await _loadLocalAllStats();
    if (generation != _clearGeneration) return LocalAllStats.empty();
    return local;
  }

  /// Current local history for first paint. Unlike localAllStats, this never
  /// starts a network request, even for an empty/new account.
  Future<LocalAllStats> readLocalSnapshot() async {
    await initialize();
    final generation = _clearGeneration;
    final snapshot = _allStats ?? await _loadLocalAllStats();
    if (generation != _clearGeneration) return LocalAllStats.empty();
    final local = calculateStreak(snapshot);
    return local.copyWith(consistencyScore: calculateConsistencyScore(local));
  }

  Future<LocalAllStats> get localAllStats async {
    if (_allStats == null) {
      _allStats = await _loadLocalAllStats();

      // Load last synced time from SharedPreferences (not from stats.updated)
      // This is the actual last sync time, not the last modification time
      await _loadLastSyncedAt();

      // If local stats are empty, sync with server to try to get valid stats
      if (_allStats!.totalTracksCompleted == 0 &&
          (_allStats!.audioCompleted?.isEmpty ?? true)) {
        //dev.log'StatsManager: Local stats are empty, syncing with server');
        await sync();
      }
    }
    return _allStats!;
  }

  Future<void> _merge(LocalAllStats remoteStats) async {
    // Check if remote stats contain recent dummy data
    var now = _getCurrentDate();
    var today = DateTime(now.year, now.month, now.day);

    // Check if any dummy tracks are from today
    var hasRecentDummyTracks =
        remoteStats.audioCompleted?.any((audio) {
          if (!audio.id.startsWith('dummy-track')) return false;

          var trackDate = DateTime.fromMillisecondsSinceEpoch(audio.timestamp);
          var trackDay = DateTime(
            trackDate.year,
            trackDate.month,
            trackDate.day,
          );

          // Consider tracks from today as recent
          return trackDay.isAtSameMomentAs(today);
        }) ??
        false;

    // If remote stats contain recent dummy data, prefer remote data completely
    if (hasRecentDummyTracks) {
      //dev.log
      //'StatsManager: Remote stats contain recent dummy data, using remote stats only');
      _allStats = remoteStats.copyWith(
        updated: _getCurrentDate().millisecondsSinceEpoch,
      );
      return;
    }

    // Use the current _allStats as localAllStats if available
    LocalAllStats? localAllStats = _allStats;

    // If _allStats is null, try to load from SharedPreferences
    if (localAllStats == null) {
      var prefs = _prefs;
      var localAllStatsJson = prefs.getString(
        SharedPreferenceConstants.localAllStatsKey,
      );

      if (localAllStatsJson != null && localAllStatsJson != 'null') {
        localAllStats = LocalAllStats.fromJson(
          jsonDecode(localAllStatsJson) as Map<String, dynamic>,
        );
        //dev.log
        //'StatsManager: Loaded local stats from SharedPreferences: ${localAllStats.totalTracksCompleted}');
      } else {
        //dev.log'StatsManager: No local stats found in SharedPreferences');
      }
    } else {
      //dev.log
      //'StatsManager: Using existing _allStats as local stats: ${localAllStats.totalTracksCompleted}');
    }

    // If we have no remote stats but have local stats, use local
    if (remoteStats.totalTracksCompleted == 0) {
      if (localAllStats != null && localAllStats.totalTracksCompleted > 0) {
        //dev.log'StatsManager: Using local stats');
        _allStats = localAllStats.copyWith(
          updated: _getCurrentDate().millisecondsSinceEpoch,
        );
        return;
      }
    }

    // If we have no local stats but have remote stats, use remote
    if (localAllStats == null || localAllStats.totalTracksCompleted == 0) {
      if (remoteStats.totalTracksCompleted > 0) {
        _allStats = remoteStats.copyWith(
          updated: _getCurrentDate().millisecondsSinceEpoch,
        );
        return;
      }
    }

    // If both exist, merge them properly
    if (localAllStats != null) {
      //dev.log'DEBUG - MERGING:');
      //dev.log
      // 'Local audio: ${localAllStats.audioCompleted?.map((a) => a.id).toList()}');
      //dev.log
      // 'Remote audio: ${remoteStats.audioCompleted?.map((a) => a.id).toList()}');

      // Create a combined list of tracks checked
      var combinedTracksChecked = {
        ...localAllStats.tracksChecked ?? [],
        ...remoteStats.tracksChecked ?? [],
      }.toList();

      // Deduplicate audio completed entries by ID and timestamp
      final audioCompletedMap = <String, LocalAudioCompleted>{};

      // Process local entries first
      for (final audio in localAllStats.audioCompleted ?? []) {
        final key = '${audio.id}_${audio.timestamp}';
        audioCompletedMap[key] = audio;
      }

      // Process remote entries, overwriting local entries if they exist
      for (final audio in remoteStats.audioCompleted ?? []) {
        final key = '${audio.id}_${audio.timestamp}';
        audioCompletedMap[key] = audio;
      }

      // Convert back to list
      final deduplicatedAudioCompleted = audioCompletedMap.values.toList();

      //dev.log
      //'Deduplicated audio: ${deduplicatedAudioCompleted.map((a) => a.id).toList()}');

      // Create a combined list of freeze usage dates, removing duplicates
      var deduplicatedFreezeUsageDates = {
        ...localAllStats.freezeUsageDates,
        ...remoteStats.freezeUsageDates,
      }.toList();

      // Determine which base to use for other properties
      var areRemoteStatsNewer = remoteStats.updated > localAllStats.updated;
      var baseStats = areRemoteStatsNewer ? remoteStats : localAllStats;

      // Lifetime counters are monotonic, so never let a freshly-created copy
      // (e.g. a completion recorded before the local history was loaded)
      // win just because it has the newer `updated` stamp. Take the larger
      // value from either side, and never report fewer completions than we
      // actually hold in the merged history.
      // Legacy streak-freeze entries and the manual-edit form's dummy entries
      // live in the history but are not completed tracks, so they do not
      // count toward the floor.
      final realCompletions = deduplicatedAudioCompleted
          .where(
            (a) =>
                a.id != TypeConstants.streakFreeze &&
                !a.id.startsWith('dummy-track'),
          )
          .length;
      final mergedTotalTracks = [
        localAllStats.totalTracksCompleted,
        remoteStats.totalTracksCompleted,
        realCompletions,
      ].reduce((a, b) => a > b ? a : b);
      final mergedTimeListened =
          localAllStats.totalTimeListened > remoteStats.totalTimeListened
          ? localAllStats.totalTimeListened
          : remoteStats.totalTimeListened;
      final mergedLongestStreak =
          localAllStats.streakLongest > remoteStats.streakLongest
          ? localAllStats.streakLongest
          : remoteStats.streakLongest;

      // Update with combined data
      _allStats = baseStats.copyWith(
        audioCompleted: deduplicatedAudioCompleted,
        freezeUsageDates: deduplicatedFreezeUsageDates,
        tracksChecked: combinedTracksChecked,
        totalTracksCompleted: mergedTotalTracks,
        totalTimeListened: mergedTimeListened,
        streakLongest: mergedLongestStreak,
        updated: _getCurrentDate().millisecondsSinceEpoch,
      );
    } else {
      _allStats = remoteStats;
    }
  }

  // ⚠️ KEEP IN SYNC: ported to Kotlin in
  // android/app/src/main/kotlin/meditofoundation/medito/widget/StreakCalculator.kt
  // so the Android home-screen widget can recompute the current streak
  // on-device (including the day-boundary offset). If this algorithm
  // changes, update that copy too.
  LocalAllStats calculateStreak(LocalAllStats allStats) {
    final offset = _dayBoundaryOffset;
    final now = _getCurrentDate();
    final today = dayOf(now, offset);
    var longestStreak = allStats.streakLongest;

    // Any day with an entry (real session, freeze audio entry, or legacy
    // freeze date) counts toward the streak. The freeze feature is retired, so
    // we no longer distinguish freeze vs real — preserving legacy streaks for
    // users who accrued them under the old "freeze = +1" rule.
    final activityDates = <DateTime>{};

    for (final entry in allStats.audioCompleted ?? []) {
      final date = DateTime.fromMillisecondsSinceEpoch(entry.timestamp);
      final day = dayOf(date, offset);
      if (day.isAfter(today)) continue;
      activityDates.add(day);
    }

    for (final ts in allStats.freezeUsageDates) {
      final date = DateTime.fromMillisecondsSinceEpoch(ts);
      final day = dayOf(date, offset);
      if (!day.isAfter(today)) activityDates.add(day);
    }

    if (activityDates.isEmpty) {
      return allStats.copyWith(streakCurrent: 0, streakLongest: longestStreak);
    }

    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final hasActivityToday = activityDates.contains(today);
    final hasActivityYesterday = activityDates.contains(yesterday);

    if (!hasActivityToday && !hasActivityYesterday) {
      return allStats.copyWith(streakCurrent: 0, streakLongest: longestStreak);
    }

    var streak = hasActivityToday ? 1 : 0;
    var checkDate = yesterday;

    while (activityDates.contains(checkDate)) {
      streak++;
      checkDate = DateTime(checkDate.year, checkDate.month, checkDate.day - 1);
    }

    if (streak > longestStreak) longestStreak = streak;

    return allStats.copyWith(
      streakCurrent: streak,
      streakLongest: longestStreak,
    );
  }

  /// Writes [_allStats] to disk.
  ///
  /// Without [force], an all-zero object is not written: an empty in-memory
  /// copy usually means nothing has loaded yet, and persisting it would wipe
  /// the saved history. Deleting a session is the exception — there the empty
  /// history is what the user asked for, and skipping the write left the old
  /// copy on disk, so the deleted session came back on the next launch.
  Future<void> _saveLocalAllStatsToSharedPrefs({bool force = false}) async {
    final stats = _allStats;
    if (stats == null) return;
    if (!force && stats.totalTracksCompleted == 0) return;

    //dev.log'StatsManager: Saving local stats');

    var prefs = _prefs;
    final saved = await prefs.setString(
      SharedPreferenceConstants.localAllStatsKey,
      jsonEncode(stats.toJson()),
    );
    if (!saved) throw StateError('Could not persist local stats');
  }

  Future<LocalAllStats> _loadLocalAllStats() async {
    try {
      var prefs = _prefs;
      var json = prefs.getString(SharedPreferenceConstants.localAllStatsKey);
      if (json != null) {
        var decodedJson = jsonDecode(json);
        if (decodedJson is Map<String, dynamic>) {
          return LocalAllStats.fromJson(decodedJson);
        }
      }
    } catch (e) {
      if (kDebugMode) {
        //dev.log'Error loading local stats: $e');
      }
    }
    return LocalAllStats.empty();
  }

  /// Makes sure [_allStats] holds the best copy we have *before* anything is
  /// mutated. The on-disk copy is authoritative when the in-memory one is
  /// missing (fresh engine, e.g. Android replaying a completion that
  /// finished while the app was killed). Only if there is nothing on disk do
  /// we fall back to a network sync. Previously this relied on `sync()`,
  /// which can legitimately return without loading anything (TTL
  /// short-circuit, or the sync lock held by a concurrent foreground sync);
  /// a completion arriving in that window then started from an empty stats
  /// object and overwrote a year of history locally and on the server.
  Future<void> _ensureStatsLoaded() async {
    if (_allStats != null) return;
    final fromDisk = await _loadLocalAllStats();
    final diskIsEmpty =
        fromDisk.totalTracksCompleted == 0 &&
        (fromDisk.audioCompleted?.isEmpty ?? true);
    if (!diskIsEmpty) {
      _allStats ??= fromDisk;
      return;
    }
    await sync();
    _allStats ??= fromDisk;
  }

  /// Records one completed session. Returns `false` when this exact session
  /// (id + timestamp) is already in the history, which happens when the
  /// platform replays a completion that was not acknowledged before the
  /// process died; the caller then skips the one-off side effects (analytics)
  /// instead of reporting the session twice.
  ///
  /// [allowDuplicate] keeps user-authored entries repeatable: the manual-add
  /// sheet filters the days it already has, and an identical manual entry is
  /// the caller's decision, not a platform replay.
  Future<bool> addAudioCompleted(
    LocalAudioCompleted audioCompleted,
    int duration, {
    bool skipPost = false,
    bool timestampIsNormalized = false,
    bool allowDuplicate = false,
  }) async {
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();

    if (!timestampIsNormalized &&
        AudioCompletionTracker.checkTrackCrossedMidnight(
          endTimestamp: audioCompleted.timestamp,
          duration: duration,
          dayBoundaryOffset: _dayBoundaryOffset,
        )) {
      audioCompleted = audioCompleted.copyWith(
        timestamp: audioCompleted.timestamp - duration,
      );
    }

    // The durable history is the authority on "already recorded". The
    // in-memory guard in handleStats is gone after a restart, so the replay
    // of a completion that was saved locally but never acknowledged by the
    // platform would otherwise add a second copy of the same session.
    if (!allowDuplicate &&
        AudioCompletionTracker.isAlreadyRecorded(_allStats, audioCompleted)) {
      // A previous attempt may have mutated memory before its disk write failed.
      await _saveLocalAllStatsToSharedPrefs();
      // The session is saved on disk but may not be on the server: the local
      // write runs before the POST, and a failed POST leaves the history
      // dirty. This replay is a second chance to push it. Batched callers
      // flush after publishing the local result.
      if (_needsServerFlush(audioCompleted)) {
        _dirty = true;
        if (!skipPost) await flushPendingPost();
      }
      AppLogger.d(
        'STATS_MANAGER',
        'Completion ${audioCompleted.id} at ${audioCompleted.timestamp} '
            'already recorded; ignoring the replay',
      );
      return false;
    }

    // Mark as dirty since we're about to modify stats
    _dirty = true;

    // Align personal audio duration with the whole-second value encoded in its
    // synthetic ID so statsForServerUpload subtracts the exact millisecond
    // amount without leaving sub-second residuals on the server.
    final effectiveDuration = isPersonalAudioSessionId(audioCompleted.id)
        ? (personalAudioSessionDuration(audioCompleted.id)?.inMilliseconds ??
              duration)
        : duration;

    // Update stats with the completed audio
    final previousStats = _allStats;
    _allStats = AudioCompletionTracker.updateStatsWithCompletedAudio(
      stats: _allStats,
      audioCompleted: audioCompleted,
      duration: effectiveDuration,
    );

    // Calculate streak and consistency score, then save stats
    if (_allStats != null) {
      try {
        _allStats = calculateStreak(_allStats!);
        final newConsistencyScore = calculateConsistencyScore(_allStats!);
        _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);
        await saveConsistencyScoreHistory(newConsistencyScore);
        await _saveLocalAllStatsToSharedPrefs();
      } catch (_) {
        // Never publish/acknowledge a completion whose local write failed.
        _allStats = previousStats;
        rethrow;
      }

      if (skipPost) {
        // Caller is batching multiple inserts and will post + update the
        // widget once at the end. Leave _dirty=true so flushPendingPost()
        // knows there's unsynced state.
        return true;
      }

      await _postStatsForSync(_allStats!);
      // Mark as synced and clear dirty flag after successful POST
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;

      // Update home widget (fire-and-forget to avoid blocking)
      HomeWidgetService.updateWidgetFromStats(_allStats!).catchError((e) {
        // Silently fail - widget updates are not critical
      });
    }

    return true;
  }

  /// True when [audioCompleted] may not have reached the server yet.
  ///
  /// [_dirty] covers a POST that failed in this process. After a restart the
  /// flag is gone, so the durable sync marker is compared with the session
  /// time: a successful POST stamps [_lastSyncedAt] afterwards, and any
  /// session newer than that stamp was never confirmed.
  bool _needsServerFlush(LocalAudioCompleted audioCompleted) {
    if (_dirty) return true;
    final lastSyncedAt = _lastSyncedAt;
    if (lastSyncedAt == null) return true;
    return lastSyncedAt.millisecondsSinceEpoch < audioCompleted.timestamp;
  }

  /// Adds the listening time of a repeated play-through without recording a
  /// new session. See [AudioCompletionTracker.addRepeatListeningTime].
  Future<void> addRepeatListeningTime(
    int duration, {
    bool isPersonalAudio = false,
  }) async {
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();

    final withholdFromServer = isPersonalAudio && !kSyncPersonalSessions;
    if (withholdFromServer && duration > 0) {
      _localPersonalRepeatListeningTimeMs += duration;
      await _prefs.setInt(
        _localPersonalRepeatTimeKey,
        _localPersonalRepeatListeningTimeMs,
      );
    }

    _allStats = AudioCompletionTracker.addRepeatListeningTime(
      stats: _allStats,
      duration: duration,
    );
    await _saveLocalAllStatsToSharedPrefs();

    if (!withholdFromServer) {
      _dirty = true;
      // The local write is the record; don't surface a post failure (the caller
      // would retry and double-count). _dirty stays true so the next sync pushes.
      try {
        await _postStatsForSync(_allStats!);
        _lastSyncedAt = _getCurrentDate();
        await _saveLastSyncedAt();
        _dirty = false;
      } catch (e) {
        AppLogger.e(
          'STATS_MANAGER',
          'addRepeatListeningTime: post failed, will retry on next sync',
          e,
        );
      }
    }

    HomeWidgetService.updateWidgetFromStats(_allStats!).catchError((e) {
      // Silently fail - widget updates are not critical
    });
  }

  /// Posts the current stats once, after a batch of [addAudioCompleted] calls
  /// made with `skipPost: true`. No-op if there's nothing to flush.
  Future<void> flushPendingPost() => _pendingPost ??= _flushPendingPost()
      .whenComplete(() => _pendingPost = null);

  /// Prepares a copy of [stats] safe to upload to the remote stats API.
  ///
  /// When [kSyncPersonalSessions] is `false`, personal audio completions and
  /// repeated personal listening time ([excludedRepeatTimeMs]) stay strictly
  /// local so unknown synthetic IDs and unattributed durations are never posted
  /// to the backend, while remote merges keep local personal sessions intact.
  @visibleForTesting
  static LocalAllStats statsForServerUpload(
    LocalAllStats stats, {
    int excludedRepeatTimeMs = 0,
  }) {
    if (kSyncPersonalSessions) return stats;
    final completed = stats.audioCompleted;
    final hasPersonalCompletions =
        completed != null &&
        completed.any((entry) => isPersonalAudioSessionId(entry.id));
    final safeRepeatExcludedMs =
        excludedRepeatTimeMs > 0 ? excludedRepeatTimeMs : 0;
    if (!hasPersonalCompletions && safeRepeatExcludedMs == 0) {
      return stats;
    }
    var personalCount = 0;
    var personalDurationMs = safeRepeatExcludedMs;
    final filtered = <LocalAudioCompleted>[];
    if (completed != null) {
      for (final entry in completed) {
        if (isPersonalAudioSessionId(entry.id)) {
          personalCount++;
          final personalLength = personalAudioSessionDuration(entry.id);
          if (personalLength != null) {
            personalDurationMs += personalLength.inMilliseconds;
          }
        } else {
          filtered.add(entry);
        }
      }
    }
    final remainingTracks = stats.totalTracksCompleted > personalCount
        ? stats.totalTracksCompleted - personalCount
        : 0;
    final remainingTime = stats.totalTimeListened > personalDurationMs
        ? stats.totalTimeListened - personalDurationMs
        : 0;
    return stats.copyWith(
      audioCompleted: completed == null ? null : filtered,
      totalTracksCompleted: remainingTracks,
      totalTimeListened: remainingTime,
    );
  }

  Future<void> _postStatsForSync(LocalAllStats stats, {bool force = false}) {
    final payload = statsForServerUpload(
      stats,
      excludedRepeatTimeMs: _localPersonalRepeatListeningTimeMs,
    );
    return _statsService.postStats(payload, force: force);
  }

  Future<void> _flushPendingPost() async {
    final generation = _clearGeneration;
    while (_dirty && _allStats != null && generation == _clearGeneration) {
      final snapshot = _allStats!;
      await _postStatsForSync(snapshot);
      if (generation != _clearGeneration) return;
      if (!identical(snapshot, _allStats)) continue;
      _lastSyncedAt = _getCurrentDate();
      _dirty = false;
      await _saveLastSyncedAt();
    }
  }

  /// Replaces the current stats with the given snapshot, recalculates
  /// derived fields, persists locally, and syncs to the server.
  ///
  /// Used by the Settings → Advanced → Restore previous stats flow so a
  /// user who logged into a different account can recover an earlier
  /// snapshot taken from any account on this device.
  Future<void> restoreFromBackup(LocalAllStats snapshot) async {
    if (!_isInitialized) {
      await initialize();
    }

    // Mark dirty *before* persisting so that, if the network post fails,
    // flushPendingPost / the next sync still knows there's unsynced state
    // to push.
    _dirty = true;
    _localPersonalRepeatListeningTimeMs = 0;
    await _prefs.remove(_localPersonalRepeatTimeKey);

    _allStats = snapshot.copyWith(
      updated: _getCurrentDate().millisecondsSinceEpoch,
    );

    _allStats = calculateStreak(_allStats!);
    final newConsistencyScore = calculateConsistencyScore(_allStats!);
    _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);
    await saveConsistencyScoreHistory(newConsistencyScore);
    await _saveLocalAllStatsToSharedPrefs();

    // Local restore is the user-visible operation — don't fail it just
    // because the server sync hiccupped. _dirty stays true so the next
    // sync retries automatically.
    try {
      await _postStatsForSync(_allStats!);
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;
    } catch (e) {
      AppLogger.e(
        'STATS_MANAGER',
        'restoreFromBackup: post failed, will retry on next sync',
        e,
      );
    }

    HomeWidgetService.updateWidgetFromStats(_allStats!).catchError((e) {
      // Silently fail - widget updates are not critical
    });
  }

  /// Corrects one history entry without changing listening totals or counts.
  Future<bool> replaceAudioCompleted({
    required LocalAudioCompleted original,
    required LocalAudioCompleted replacement,
  }) async {
    if (replacement.timestamp > _getCurrentDate().millisecondsSinceEpoch) {
      throw ArgumentError('A session cannot be moved into the future');
    }
    if (!_isInitialized) await initialize();
    await _ensureStatsLoaded();
    if (_allStats == null) return false;
    final sessions = [...?_allStats!.audioCompleted];
    final index = sessions.indexWhere(
      (entry) =>
          entry.id == original.id && entry.timestamp == original.timestamp,
    );
    if (index < 0) return false;
    if (sessions.asMap().entries.any(
      (entry) =>
          entry.key != index &&
          entry.value.id == replacement.id &&
          entry.value.timestamp == replacement.timestamp,
    )) {
      throw StateError('A matching session already exists');
    }
    sessions[index] = replacement;
    await restoreFromBackup(_allStats!.copyWith(audioCompleted: sessions));
    return true;
  }

  Future<void> removeAudioCompleted(LocalAudioCompleted session) async {
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();
    if (_allStats == null) return;

    final currentList = _allStats!.audioCompleted ?? [];
    final updatedList = currentList
        .where((a) => !(a.id == session.id && a.timestamp == session.timestamp))
        .toList();

    if (updatedList.length == currentList.length) {
      // Nothing matched — don't write an update
      return;
    }

    _dirty = true;

    final newTotalTracks = (_allStats!.totalTracksCompleted - 1).clamp(
      0,
      1 << 31,
    );

    _allStats = _allStats!.copyWith(
      audioCompleted: updatedList,
      totalTracksCompleted: newTotalTracks,
      updated: _getCurrentDate().millisecondsSinceEpoch,
    );

    _allStats = calculateStreak(_allStats!);
    final newConsistencyScore = calculateConsistencyScore(_allStats!);
    _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);
    await saveConsistencyScoreHistory(newConsistencyScore);
    // force: removing the last session leaves a legitimately empty history,
    // and it must still be written or the session returns on the next launch.
    await _saveLocalAllStatsToSharedPrefs(force: true);
    // force: the empty history is the user's intent here. Without it the
    // service skips the POST and the server keeps the deleted session.
    await _postStatsForSync(_allStats!, force: true);
    _lastSyncedAt = _getCurrentDate();
    await _saveLastSyncedAt();
    _dirty = false;

    HomeWidgetService.updateWidgetFromStats(_allStats!).catchError((e) {
      // Silently fail - widget updates are not critical
    });
  }

  Future<void> addTrackChecked(String? id) async {
    assert(id != null, 'Track ID cannot be null');
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();

    // Mark as dirty since we're about to modify stats
    _dirty = true;

    var updatedTracksChecked = _allStats?.tracksChecked ?? [];
    if (!updatedTracksChecked.contains(id)) {
      updatedTracksChecked.add(id!);

      _allStats = _allStats?.copyWith(
        tracksChecked: updatedTracksChecked,
        updated: _getCurrentDate().millisecondsSinceEpoch,
      );

      await _saveLocalAllStatsToSharedPrefs();
      await _postStatsForSync(_allStats!);
      // Mark as synced and clear dirty flag after successful POST
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;
    }
  }

  /// Bulk variant of [addTrackChecked]/[removeTrackChecked] used by the
  /// pack screen's "mark all" action. Applies every change in a single save +
  /// POST instead of one network round-trip per track.
  Future<void> setTracksChecked(
    List<String> ids, {
    required bool checked,
  }) async {
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();

    _dirty = true;

    var updatedTracksChecked = _allStats?.tracksChecked ?? [];
    var changed = false;
    if (checked) {
      for (final id in ids) {
        if (!updatedTracksChecked.contains(id)) {
          updatedTracksChecked.add(id);
          changed = true;
        }
      }
    } else {
      for (final id in ids) {
        if (updatedTracksChecked.remove(id)) {
          changed = true;
        }
      }
    }

    if (changed) {
      _allStats = _allStats?.copyWith(
        tracksChecked: updatedTracksChecked,
        updated: _getCurrentDate().millisecondsSinceEpoch,
      );

      await _saveLocalAllStatsToSharedPrefs();
      await _postStatsForSync(_allStats!);
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;
    }
  }

  Future<void> removeTrackChecked(String trackId) async {
    if (!_isInitialized) {
      await initialize();
    }
    await _ensureStatsLoaded();

    // Mark as dirty since we're about to modify stats
    _dirty = true;

    var updatedTracksChecked = _allStats?.tracksChecked ?? [];
    if (updatedTracksChecked.remove(trackId)) {
      _allStats = _allStats?.copyWith(
        tracksChecked: updatedTracksChecked,
        updated: _getCurrentDate().millisecondsSinceEpoch,
      );

      await _saveLocalAllStatsToSharedPrefs();
      await _postStatsForSync(_allStats!);
      // Mark as synced and clear dirty flag after successful POST
      _lastSyncedAt = _getCurrentDate();
      await _saveLastSyncedAt();
      _dirty = false;
    }
  }

  Future<void> clearAllStats() async {
    if (!_isInitialized) {
      await initialize();
    }
    _clearGeneration++;
    _dirty = false;
    _localPersonalRepeatListeningTimeMs = 0;
    var prefs = _prefs;
    await prefs.remove(SharedPreferenceConstants.localAllStatsKey);
    await prefs.remove(_localPersonalRepeatTimeKey);
    _allStats = LocalAllStats.empty();
    // Reset sync timestamp so that sync will run after clearing
    _lastSyncedAt = null;
    await _saveLastSyncedAt();
  }

  bool get isInitialized => _isInitialized;

  Future<bool> hasLocalStats() async {
    if (!_isInitialized) {
      await initialize();
    }
    _allStats ??= await _loadLocalAllStats();

    return _allStats?.audioCompleted?.isNotEmpty == true;
  }

  // ⚠️ KEEP IN SYNC: ported to Kotlin in
  // android/app/src/main/kotlin/meditofoundation/medito/widget/ConsistencyWidget.kt
  // (calculateConsistencyScore) so the Android home-screen widget can recompute
  // the percentage on-device. If this algorithm changes, update that copy too.
  double calculateConsistencyScore(LocalAllStats allStats) {
    // MUST bucket days the same way `calculateStreak` does (via `dayOf` with
    // the day-boundary offset), otherwise the score and the calendar disagree
    // with the streak for users with a nonzero offset who meditate inside the
    // offset window.
    final offset = _dayBoundaryOffset;
    var now = _getCurrentDate();
    var today = dayOf(now, offset);

    if (allStats.audioCompleted == null || allStats.audioCompleted!.isEmpty) {
      return 0.0;
    }

    var audioDates = allStats.audioCompleted!.map((audio) {
      var date = DateTime.fromMillisecondsSinceEpoch(audio.timestamp);
      return dayOf(date, offset);
    }).toList();

    audioDates = audioDates
        .where((date) => !date.isAfter(today))
        .toSet()
        .toList();

    var freezeDates = allStats.freezeUsageDates.map((timestamp) {
      var date = DateTime.fromMillisecondsSinceEpoch(timestamp);
      return dayOf(date, offset);
    }).toList();

    freezeDates = freezeDates
        .where((date) => !date.isAfter(today) && !audioDates.contains(date))
        .toSet()
        .toList();

    var allActivityDates = {...audioDates, ...freezeDates}.toList();

    if (allActivityDates.isEmpty) {
      return 0.0;
    }

    allActivityDates.sort();
    var firstSessionDate = allActivityDates.first;
    var daysSinceFirstSession = today.difference(firstSessionDate).inDays + 1;

    if (daysSinceFirstSession == 1) {
      return allActivityDates.any((date) => date.isAtSameMomentAs(today))
          ? 1.0
          : 0.0;
    }

    // Bootstrap phase: simple ratio for the first 30 days
    if (daysSinceFirstSession < 30) {
      return (allActivityDates.length / daysSinceFirstSession).clamp(0.0, 1.0);
    }

    // EMA phase: replay history day by day starting from day 30,
    // seeding with the ratio at day 29.
    const alpha = 0.1;
    const gracePenalty = 0.5; // value used for a single isolated missed day

    var day29 = firstSessionDate.add(const Duration(days: 28));
    var activeDaysAtDay29 = allActivityDates
        .where((d) => !d.isAfter(day29))
        .length;
    var ema = activeDaysAtDay29 / 29.0;

    var day30 = firstSessionDate.add(const Duration(days: 29));
    var currentDay = day30;

    while (!currentDay.isAfter(today)) {
      var hadActivity = allActivityDates.any(
        (d) =>
            d.year == currentDay.year &&
            d.month == currentDay.month &&
            d.day == currentDay.day,
      );

      double dayValue;
      if (hadActivity) {
        dayValue = 1.0;
      } else {
        var prevDay = currentDay.subtract(const Duration(days: 1));
        var nextDay = currentDay.add(const Duration(days: 1));
        var prevActive = allActivityDates.any(
          (d) =>
              d.year == prevDay.year &&
              d.month == prevDay.month &&
              d.day == prevDay.day,
        );
        var nextActive = nextDay.isAfter(today)
            ? false
            : allActivityDates.any(
                (d) =>
                    d.year == nextDay.year &&
                    d.month == nextDay.month &&
                    d.day == nextDay.day,
              );
        // Single isolated miss gets half penalty; consecutive misses get full penalty
        dayValue = (prevActive || nextActive) ? gracePenalty : 0.0;
      }

      ema = alpha * dayValue + (1 - alpha) * ema;
      currentDay = currentDay.add(const Duration(days: 1));
    }

    return ema.clamp(0.0, 1.0);
  }

  // Test helpers
  @visibleForTesting
  void setStatsForTesting(LocalAllStats stats) {
    _allStats = stats;
  }

  @visibleForTesting
  void setStatsServiceForTesting(StatsService service) {
    _statsService = service;
  }

  @visibleForTesting
  LocalAllStats? get currentStats => _allStats;

  void setCurrentDateForTesting(DateTime date) {
    _testDate = date;
  }

  /// Sets the day-boundary offset used by `calculateStreak` and persists it.
  /// `Duration.zero` (default) preserves legacy midnight behaviour.
  ///
  /// If stats are already loaded and the offset actually changed, the streak
  /// and consistency score are recomputed straight away. The calendar
  /// re-buckets from the raw sessions as soon as the offset changes, so
  /// leaving the stored streak until the next sync made the two disagree.
  Future<void> setDayBoundaryOffset(Duration offset) async {
    final changed = offset != _dayBoundaryOffset;
    _dayBoundaryOffset = offset;
    try {
      await _prefs.setInt(
        SharedPreferenceConstants.dayBoundaryOffsetHours,
        offset.inHours,
      );
    } catch (e) {
      AppLogger.e('STATS_MANAGER', 'Failed to persist day boundary offset', e);
    }

    if (!changed || _allStats == null) return;

    _dirty = true;
    _allStats = calculateStreak(_allStats!);
    final newConsistencyScore = calculateConsistencyScore(_allStats!);
    _allStats = _allStats!.copyWith(consistencyScore: newConsistencyScore);
    await _saveLocalAllStatsToSharedPrefs();
  }

  void _loadDayBoundaryOffset(SharedPreferences prefs) {
    try {
      final hours = prefs.getInt(
        SharedPreferenceConstants.dayBoundaryOffsetHours,
      );
      if (hours != null) _dayBoundaryOffset = Duration(hours: hours);
    } catch (e) {
      _dayBoundaryOffset = Duration.zero;
    }
  }

  Duration get dayBoundaryOffset => _dayBoundaryOffset;

  @visibleForTesting
  void setDayBoundaryOffsetForTesting(Duration offset) {
    _dayBoundaryOffset = offset;
  }

  @visibleForTesting
  void resetForTesting() {
    _allStats = null;
    _isInitialized = false;
    _initCompleter = null;
    _testDate = null;
    _lastSyncedAt = null;
    _dirty = false;
    _dayBoundaryOffset = Duration.zero;
    _localPersonalRepeatListeningTimeMs = 0;
  }

  @visibleForTesting
  Future<void> setLastSyncedAtForTesting(DateTime? dateTime) async {
    _lastSyncedAt = dateTime;
    if (dateTime != null) {
      await _prefs.setInt(
        SharedPreferenceConstants.statsLastSyncedAt,
        dateTime.millisecondsSinceEpoch,
      );
    } else {
      await _prefs.remove(SharedPreferenceConstants.statsLastSyncedAt);
    }
  }

  DateTime _getCurrentDate() {
    return _testDate ?? DateTime.now();
  }

  /// Honours [setCurrentDateForTesting]. Callers outside of StatsManager
  /// should prefer this over `DateTime.now()` for any logic that interacts
  /// with stats (streak math, manual-session backfills, etc.) so tests can
  /// pin the clock.
  DateTime get currentDate => _getCurrentDate();

  // Test helpers
  @visibleForTesting
  Future<void> initializeForTesting({StatsService? statsService}) async {
    if (!_isInitialized) {
      _prefs = await SharedPreferences.getInstance();
      _statsService =
          statsService ??
          StatsService(httpApiService: HttpApiService(), prefs: _prefs);
      await _loadLastSyncedAt(_prefs);
      _loadDayBoundaryOffset(_prefs);
      _localPersonalRepeatListeningTimeMs =
          _prefs.getInt(_localPersonalRepeatTimeKey) ?? 0;
      _isInitialized = true;
    }
  }
}
