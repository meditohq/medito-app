import '../models/personal_audio/personal_audio_track.dart';
import '../models/timer/timer_session.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/types/type_constants.dart';
import '../constants/strings/shared_preference_constants.dart';
import '../providers/notification/reminder_provider.dart';
import '../services/reminders/daily_reminders_service.dart';
import '../providers/stats_provider.dart';
import '../providers/settings/settings_providers.dart';
import '../routes/routes.dart';
import '../l10n/app_localizations.dart';
import 'audio_session_tracker.dart';
import 'completed_tracks_storage.dart';
import 'health_kit_manager.dart';
import 'stats_manager.dart';
import '../models/local_audio_completed.dart';
import 'logger.dart';
import 'pending_end_screen.dart';
import '../services/home_widget_service.dart';
import '../services/analytics/firebase_analytics_service.dart';
import '../constants/strings/analytics_event_constants.dart';

export 'consistency_score_history.dart';

// Export the key for backward compatibility if needed
const String completedTracksKey = CompletedTracksStorage.completedTracksKey;

/// Local hour-of-day at which manual sessions are anchored. Noon keeps the
/// entry unambiguously inside its calendar day regardless of the user's
/// day-boundary offset. Public so the calendar's streak preview matches.
const int manualSessionAnchorHour = 12;

// Static flag to prevent concurrent processing
bool _isProcessingPendingTracks = false;

/// Refreshes the stats provider from local storage so the UI picks up the
/// just-completed session. The up-next surface rebuilds reactively from
/// statsProvider via packProvider, so no explicit upNext invalidation is
/// needed here.
Future<void> _refreshStatsAndUpNext() async {
  final context = navigatorKey.currentContext;
  if (context == null) {
    AppLogger.w(
      'STATS',
      'No navigator context available, skipping provider refresh',
    );
    return;
  }

  try {
    final container = ProviderScope.containerOf(context);
    try {
      await container.read(statsProvider.notifier).refreshFromLocal();
      AppLogger.d('STATS', 'Stats provider refreshed from local');
    } catch (refreshError) {
      AppLogger.e('STATS', 'Failed to refresh stats provider', refreshError);
    }
  } catch (_) {
    AppLogger.w(
      'STATS',
      'No ProviderScope available, skipping provider refresh',
    );
  }
}

/// Test seam: when set, [_rescheduleReminders] delegates to this function
/// instead of constructing a real [DailyRemindersScheduler] +
/// [ReminderProvider]. Lets unit tests assert that the reschedule path is
/// taken (and with which anchor) without touching platform notification
/// channels.
@visibleForTesting
Future<void> Function({required int endMs, required int durationMs})?
reminderReschedulerOverride;

/// Reschedules the Daily reminder series so its anchor and the streak /
/// consistency values baked into each day's copy reflect the latest session
/// state. For a session that just happened (a real completion, or one from
/// the watch); manual adds, edits and deletes go through
/// [_rescheduleRemindersAfterHistoryChange]. No-ops when Daily reminders are
/// disabled.
Future<void> _rescheduleReminders({
  required int endMs,
  required int durationMs,
}) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final hasSaved =
        prefs.getInt(SharedPreferenceConstants.savedHours) != null &&
        prefs.getInt(SharedPreferenceConstants.savedMinutes) != null;
    final enabled =
        prefs.getBool(SharedPreferenceConstants.dailyReminderEnabled) ??
        hasSaved;

    if (!enabled) {
      AppLogger.d('STATS', 'Daily reminders disabled; skipping scheduling');
      return;
    }

    final override = reminderReschedulerOverride;
    if (override != null) {
      await override(endMs: endMs, durationMs: durationMs);
      AppLogger.d('STATS', 'Daily reminder series scheduled (override)');
      return;
    }

    final scheduler = DailyRemindersScheduler(
      prefs: prefs,
      reminders: ReminderProvider(),
    );
    final context = navigatorKey.currentContext;
    await scheduler.rescheduleAfterSession(
      endMs: endMs,
      durationMs: durationMs,
      l10n: context != null && context.mounted
          ? AppLocalizations.of(context)
          : null,
    );
    AppLogger.d('STATS', 'Daily reminder series scheduled');

    if (context != null && context.mounted) {
      try {
        final container = ProviderScope.containerOf(context);
        container.read(reminderTimeProvider.notifier).refreshFromPrefs();
      } catch (e) {
        AppLogger.w('STATS', 'Failed to refresh reminder time provider: $e');
      }
    }
  } catch (reminderError) {
    AppLogger.e('STATS', 'Failed to schedule Daily reminder', reminderError);
  }
}

/// Test seam for [_rescheduleRemindersAfterHistoryChange], as
/// [reminderReschedulerOverride] is for [_rescheduleReminders].
@visibleForTesting
Future<void> Function({required bool meditatedToday, required DateTime now})?
reminderHistoryReschedulerOverride;

/// Rebuilds the Daily reminder series after the history was changed by hand
/// (a manual add, an edit or a delete), so the streak / consistency values in
/// each day's copy are current.
///
/// Unlike [_rescheduleReminders] this does not anchor on a session: the entry
/// that changed can be on any past day and says nothing about when the next
/// reminder is due. The anchor comes from whether there is a session today —
/// see [anchorAfterHistoryChange].
Future<void> _rescheduleRemindersAfterHistoryChange(
  StatsManager statsManager,
) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final hasSaved =
        prefs.getInt(SharedPreferenceConstants.savedHours) != null &&
        prefs.getInt(SharedPreferenceConstants.savedMinutes) != null;
    final enabled =
        prefs.getBool(SharedPreferenceConstants.dailyReminderEnabled) ??
        hasSaved;

    if (!enabled) {
      AppLogger.d('STATS', 'Daily reminders disabled; skipping scheduling');
      return;
    }

    final now = statsManager.currentDate;
    final stats = await statsManager.localAllStats;
    // A streak freeze covers a missed day; it is not a session.
    final meditatedToday = (stats.audioCompleted ?? []).any((session) {
      if (isFreezeSession(session)) return false;
      final at = DateTime.fromMillisecondsSinceEpoch(session.timestamp);
      return at.year == now.year && at.month == now.month && at.day == now.day;
    });

    final override = reminderHistoryReschedulerOverride;
    if (override != null) {
      await override(meditatedToday: meditatedToday, now: now);
      return;
    }

    final context = navigatorKey.currentContext;
    await DailyRemindersScheduler(
      prefs: prefs,
      reminders: ReminderProvider(),
    ).rescheduleAfterHistoryChange(
      meditatedToday: meditatedToday,
      now: now,
      l10n: context != null && context.mounted
          ? AppLocalizations.of(context)
          : null,
    );
    AppLogger.d('STATS', 'Daily reminder series rebuilt after history change');
  } catch (e) {
    AppLogger.e('STATS', 'Failed to rebuild daily reminders', e);
  }
}

// Live callbacks and replays for the same session share the result, so neither
// can acknowledge delivery before the write completes. After a restart,
// StatsManager deduplicates against the persisted history.
final _completionWrites = <String, Future<bool>>{};

/// Test seam: lets a test simulate the empty guard of a new process, which is
/// what makes a platform replay reach the stats manager again.
@visibleForTesting
void clearRecordedCompletionsForTesting() => _completionWrites.clear();

Future<bool> handleStats(
  Map<String, dynamic> payload, {
  StatsManager? statsManager, // For testing
}) {
  final completionKey =
      '${payload[TypeConstants.trackIdKey]}@${payload[TypeConstants.timestampIdKey]}';
  return _completionWrites.putIfAbsent(
    completionKey,
    () => _recordCompletion(payload, statsManager ?? StatsManager()).then((
      success,
    ) {
      if (!success) _completionWrites.remove(completionKey);
      return success;
    }),
  );
}

Future<bool> _recordCompletion(
  Map<String, dynamic> payload,
  StatsManager statsManager,
) async {
  try {
    var newAudioCompleted = LocalAudioCompleted(
      id: payload[TypeConstants.trackIdKey],
      timestamp: payload[TypeConstants.timestampIdKey],
    );

    var duration = payload[TypeConstants.durationIdKey];

    final recordedHere = await statsManager.addAudioCompleted(
      newAudioCompleted,
      duration,
      deferUpload: true,
    );

    // Recorded sessions should appear even while a server request is stalled.
    await _refreshStatsAndUpNext();
    unawaited(
      statsManager.flushPendingPost().catchError((Object error) {
        AppLogger.w('STATS', 'Completed session upload deferred: $error');
      }),
    );

    final trackIdStr = '${payload[TypeConstants.trackIdKey]}';
    final isPersonal = isPersonalAudioSessionId(trackIdStr);

    // Log Firebase analytics event for audio session completion. A replayed
    // completion reaches here again with the history already holding it, so
    // the event would be counted twice; everything below still runs, because
    // the replay is also what rebuilds the end screen the user never saw.
    if (recordedHere) {
      AppLogger.d(
        'STATS',
        'Stats updated successfully for track ${newAudioCompleted.id}',
      );
      try {
        final fileId = isPersonal
            ? kPersonalAudioAnalyticsFileId
            : payload[TypeConstants.fileIdKey] as String?;
        // Timer and personal sessions report fixed guide/file tokens so private
        // titles never reach analytics and narrator stats stay clean.
        final guide = isTimerSessionId(trackIdStr)
            ? AnalyticsEventConstants.timerGuide
            : isPersonal
            ? kPersonalAudioAnalyticsGuide
            : payload[TypeConstants.guideIdKey] as String?;

        await FirebaseAnalyticsService().logEvent(
          name: AnalyticsEventConstants.audioSessionCompleted,
          parameters: {
            AnalyticsEventConstants.paramAudioFileId: fileId ?? 'unknown',
            AnalyticsEventConstants.paramAudioFileGuide: guide ?? 'unknown',
            AnalyticsEventConstants.paramAudioFileDuration: duration,
          },
        );
        AppLogger.d(
          'STATS',
          'Logged audio_session_completed event to Firebase',
        );
      } catch (analyticsError) {
        AppLogger.e('STATS', 'Failed to log analytics event', analyticsError);
      }
    } else {
      AppLogger.d(
        'STATS',
        'Completion ${newAudioCompleted.id} was already in the history; '
            'skipping the duplicate analytics event',
      );
    }

    // Tell the session tracker this session completed so it clears the
    // in-progress record and does not also fire audio_session_abandoned.
    await AudioSessionTracker.instance.onCompleted(
      fileId: isPersonal
          ? kPersonalAudioAnalyticsFileId
          : payload[TypeConstants.fileIdKey] as String?,
    );

    // After the refresh, so an end screen rebuilt from this completion (the
    // app was killed before it could show) animates to the new stats.
    try {
      await PendingEndScreen.markCompleted(
        await SharedPreferences.getInstance(),
        fileId: payload[TypeConstants.fileIdKey] as String?,
        timestampMs: payload[TypeConstants.timestampIdKey] as int,
      );
    } catch (e) {
      AppLogger.w('STATS', 'Could not mark pending end screen: $e');
    }

    // Update home widget with latest stats (fire-and-forget to avoid blocking)
    try {
      final updatedStats = await statsManager.localAllStats;
      HomeWidgetService.updateWidgetFromStats(updatedStats).catchError((e) {
        AppLogger.e('STATS', 'Failed to update home widget', e);
      });
      AppLogger.d('STATS', 'Home widget update initiated');
    } catch (widgetError) {
      // Don't fail the whole operation if widget update fails
      AppLogger.e(
        'STATS',
        'Failed to get stats for widget update',
        widgetError,
      );
    }

    await _rescheduleReminders(
      endMs: payload[TypeConstants.timestampIdKey] as int,
      durationMs: payload[TypeConstants.durationIdKey] as int,
    );

    // Last: the first sync can show the Health permission sheet, and nothing
    // above (recording and posting the session) should wait for the user to
    // answer it.
    await _syncHealthKit(payload).catchError((e) {
      AppLogger.e('STATS', 'HealthKit sync error', e);
    });

    return true;
  } catch (e) {
    AppLogger.e('STATS', 'Failed to update stats', e);
    return false;
  }
}

// Timestamps of repeat play-throughs already recorded by this engine. Android
// persists each repeat and replays it on resume, so a replay can race the live
// callback for the same play-through.
final Set<int> _recordedRepeatTimestamps = {};

/// Records a repeated play-through (repeat once / forever) of a track whose
/// first play-through was already recorded by [handleStats]. Adds its minutes
/// to total time listened and writes it to Health, but does not count as a new
/// session. Takes the same payload shape as [handleStats].
Future<bool> handleRepeatPlaythrough(
  Map<String, dynamic> payload, {
  StatsManager? statsManager, // For testing
}) async {
  final timestamp = payload[TypeConstants.timestampIdKey] as int;
  if (!_recordedRepeatTimestamps.add(timestamp)) return true;
  try {
    await _syncHealthKit(payload).catchError((e) {
      AppLogger.e('STATS', 'HealthKit sync error', e);
    });

    statsManager ??= StatsManager()..initialize();
    final isPersonal = isPersonalAudioSessionId(
      '${payload[TypeConstants.trackIdKey]}',
    );
    await statsManager.addRepeatListeningTime(
      payload[TypeConstants.durationIdKey] as int,
      isPersonalAudio: isPersonal,
    );
    AppLogger.d(
      'STATS',
      'Repeat play-through recorded for track ${payload[TypeConstants.trackIdKey]}',
    );

    await _refreshStatsAndUpNext();
    return true;
  } catch (e) {
    _recordedRepeatTimestamps.remove(timestamp);
    AppLogger.e('STATS', 'Failed to record repeat play-through', e);
    return false;
  }
}

/// Process any pending track completions that were stored while the app was in the background.
/// This is typically called when the app starts or returns to the foreground.
///
/// Returns the number of successfully processed tracks.
///
/// Example:
/// ```dart
/// processPendingCompletedTracks().then((count) {
///   if (count > 0) print('Processed $count tracks');
/// });
/// ```
Future<int> processPendingCompletedTracks([SharedPreferences? prefs]) async {
  // If already processing, skip this call
  if (_isProcessingPendingTracks) {
    AppLogger.d(
      'STATS',
      'Already processing pending tracks, skipping this call',
    );
    return 0;
  }

  try {
    _isProcessingPendingTracks = true;

    // Use the provided SharedPreferences or create a new storage
    final storage = prefs != null
        ? CompletedTracksStorage(prefs)
        : await CompletedTracksStorage.create();

    final pendingTracksJson = storage.getPendingTracks();
    if (pendingTracksJson.isEmpty) {
      _isProcessingPendingTracks = false;
      return 0;
    }

    int successCount = 0;
    final processed = <String>[];

    // Process each pending track
    for (var trackJson in pendingTracksJson) {
      try {
        final payload = Map<String, dynamic>.from(
          jsonDecode(trackJson) as Map<dynamic, dynamic>,
        );

        final success = await handleStats(payload);
        if (success) {
          successCount++;
          processed.add(trackJson);
        }
      } catch (e) {
        AppLogger.e('STATS', 'Error processing track', e);
      }
    }

    await storage.removePendingTracks(processed);

    return successCount;
  } catch (e) {
    AppLogger.e('STATS', 'Error processing pending tracks', e);
    return 0;
  } finally {
    _isProcessingPendingTracks = false;
  }
}

/// Reschedules the Daily reminder series after a session recorded elsewhere
/// (the Apple Watch), as [handleStats] does for sessions played on the phone
/// — so today's reminder doesn't still fire, and the copy's streak is current.
Future<void> rescheduleRemindersAfterSession({
  required int endMs,
  required int durationMs,
}) => _rescheduleReminders(endMs: endMs, durationMs: durationMs);

/// Writes a session recorded elsewhere (the Apple Watch) to Health, exactly
/// as [handleStats] does for sessions played on the phone. Takes the same
/// payload shape (timestamp = end, duration in ms).
Future<bool> syncSessionToHealth(Map<String, dynamic> payload) async {
  await _syncHealthKit(payload);
  return HealthKitManager().isSessionSynced(
    payload[TypeConstants.timestampIdKey],
  );
}

Future<void> _syncHealthKit(Map<String, dynamic> payload) async {
  var healthKitManager = HealthKitManager();

  if (!await healthKitManager.isSessionSynced(
    payload[TypeConstants.timestampIdKey],
  )) {
    var success = await _updateHealthKit(payload);
    if (success) {
      await healthKitManager.markSessionAsSynced(
        payload[TypeConstants.timestampIdKey],
      );
    }
  }
}

Future<bool> _updateHealthKit(Map<String, dynamic> payload) async {
  final end = DateTime.fromMillisecondsSinceEpoch(
    payload[TypeConstants.timestampIdKey],
  );
  final start = end.subtract(
    Duration(milliseconds: payload[TypeConstants.durationIdKey]),
  );

  return await HealthKitManager().writeMindfulnessData(
    start,
    end,
    title: payload[TypeConstants.titleKey] as String?,
    trackId: payload[TypeConstants.trackIdKey] as String?,
    fileId: payload[TypeConstants.fileIdKey] as String?,
  );
}

/// Checks if a session was manually added (not from a track)
bool isManualSession(LocalAudioCompleted session) {
  return session.id == TypeConstants.manual1 ||
      session.id == TypeConstants.manual2 ||
      session.id == TypeConstants.manual3 ||
      session.id == TypeConstants.manual4;
}

bool isFreezeSession(LocalAudioCompleted session) {
  return session.id == TypeConstants.streakFreeze;
}

/// Gets the display title for a manual session based on its ID
String getManualSessionTitle(String id, AppLocalizations l10n) {
  switch (id) {
    case TypeConstants.manual1:
      return l10n.morningMeditation;
    case TypeConstants.manual2:
      return l10n.afternoonMeditation;
    case TypeConstants.manual3:
      return l10n.eveningMeditation;
    case TypeConstants.manual4:
      return l10n.nightMeditation;
    default:
      return l10n.manuallyAddedSession;
  }
}

/// Gets the manual session ID based on the time of day
String _getManualSessionId(DateTime dateTime) {
  final hour = dateTime.hour;
  if (hour >= 5 && hour < 12) {
    return TypeConstants.manual1; // Morning
  } else if (hour >= 12 && hour < 18) {
    return TypeConstants.manual2; // Afternoon
  } else if (hour >= 18 && hour < 23) {
    return TypeConstants.manual3; // Evening
  } else {
    return TypeConstants.manual4; // Night
  }
}

/// Corrects a history entry while preserving listening totals.
Future<bool> editSessionDateTime({
  required LocalAudioCompleted session,
  required DateTime dateTime,
  StatsManager? statsManager,
}) async {
  if (dateTime.isAfter(DateTime.now()) || isFreezeSession(session)) {
    return false;
  }
  try {
    statsManager ??= StatsManager();
    final updated = session.copyWith(
      timestamp: dateTime.millisecondsSinceEpoch,
      id: isManualSession(session) ? _getManualSessionId(dateTime) : session.id,
    );
    final success = await statsManager.replaceAudioCompleted(
      original: session,
      replacement: updated,
    );
    if (!success) return false;
    await _refreshStatsAndUpNext();
    await _rescheduleRemindersAfterHistoryChange(statsManager);
    return true;
  } catch (e) {
    AppLogger.e('STATS', 'Failed to edit session', e);
    return false;
  }
}

/// Removes a previously recorded session from stats.
///
/// Matches on id + timestamp so that duplicate ids on different days are
/// unaffected. Recalculates streak + consistency, refreshes providers, and
/// updates the home widget.
Future<bool> deleteSession({
  required LocalAudioCompleted session,
  StatsManager? statsManager,
}) async {
  try {
    statsManager ??= StatsManager()..initialize();
    await statsManager.removeAudioCompleted(session);

    await _refreshStatsAndUpNext();

    await _rescheduleRemindersAfterHistoryChange(statsManager);

    try {
      final updatedStats = await statsManager.localAllStats;
      HomeWidgetService.updateWidgetFromStats(updatedStats).catchError((e) {
        AppLogger.e('STATS', 'Failed to update home widget', e);
      });
    } catch (widgetError) {
      AppLogger.e(
        'STATS',
        'Failed to get stats for widget update',
        widgetError,
      );
    }

    return true;
  } catch (e) {
    AppLogger.e('STATS', 'Failed to delete session', e);
    return false;
  }
}

/// Skips HealthKit sync as manual sessions shouldn't sync to HealthKit
Future<bool> addManualSession({
  required DateTime dateTime,
  required int durationMinutes,
  StatsManager? statsManager,
}) async {
  try {
    // Validate inputs
    if (dateTime.isAfter(DateTime.now())) {
      AppLogger.e('STATS', 'Cannot add session in the future');
      return false;
    }

    // Allow 0 duration (empty field defaults to 0)
    // Convert duration from minutes to milliseconds
    final durationMs = durationMinutes * 60 * 1000;
    final timestamp = dateTime.millisecondsSinceEpoch;

    // Get the appropriate manual session ID based on time of day
    final manualId = _getManualSessionId(dateTime);

    // Create manual session entry
    final manualSession = LocalAudioCompleted(
      id: manualId,
      timestamp: timestamp,
    );

    // Initialize stats manager if not provided
    statsManager ??= StatsManager()..initialize();

    // Add the manual session (this will update streaks, consistency score, etc.)
    // A manual entry may repeat a date + time the history already has: the
    // sheet filters the filled days, so an identical entry is intentional.
    await statsManager.addAudioCompleted(
      manualSession,
      durationMs,
      allowDuplicate: true,
    );
    AppLogger.d(
      'STATS',
      'Manual session added successfully for ${dateTime.toString()}',
    );

    // Refresh stats from local; upNextProvider rebuilds reactively.
    await _refreshStatsAndUpNext();

    await _rescheduleRemindersAfterHistoryChange(statsManager);

    // Update home widget with latest stats (fire-and-forget to avoid blocking)
    try {
      final updatedStats = await statsManager.localAllStats;
      HomeWidgetService.updateWidgetFromStats(updatedStats).catchError((e) {
        AppLogger.e('STATS', 'Failed to update home widget', e);
      });
      AppLogger.d('STATS', 'Home widget update initiated');
    } catch (widgetError) {
      // Don't fail the whole operation if widget update fails
      AppLogger.e(
        'STATS',
        'Failed to get stats for widget update',
        widgetError,
      );
    }

    return true;
  } catch (e) {
    AppLogger.e('STATS', 'Failed to add manual session', e);
    return false;
  }
}

/// Adds a manual session to each date in [dates] at noon, with the same
/// [durationMinutes] applied to every day. Stats are recalculated after every
/// insert (StatsManager requires it for streak math), but provider refresh and
/// home-widget update happen once at the end so the UI doesn't thrash.
///
/// Returns the count of dates successfully added. Future-dated entries are
/// silently skipped.
Future<int> addManualSessions({
  required List<DateTime> dates,
  required int durationMinutes,
  StatsManager? statsManager,
}) async {
  statsManager ??= StatsManager()..initialize();
  final durationMs = durationMinutes * 60 * 1000;
  // Read "now" from the manager so test clock injection
  // (setCurrentDateForTesting) flows through here too.
  final now = statsManager.currentDate;
  var added = 0;

  for (final date in dates) {
    // Anchor at the shared manual-session hour so the calendar's streak
    // preview agrees with how this entry will actually be bucketed.
    final dateTime = DateTime(
      date.year,
      date.month,
      date.day,
      manualSessionAnchorHour,
    );
    if (dateTime.isAfter(now)) continue;

    try {
      final manualId = _getManualSessionId(dateTime);
      final entry = LocalAudioCompleted(
        id: manualId,
        timestamp: dateTime.millisecondsSinceEpoch,
      );
      await statsManager.addAudioCompleted(
        entry,
        durationMs,
        skipPost: true,
        allowDuplicate: true,
      );
      added++;
    } catch (e) {
      AppLogger.e('STATS', 'Failed to add manual session in bulk for $date', e);
    }
  }

  if (added > 0) {
    // Post the batched result once, instead of once per day.
    try {
      await statsManager.flushPendingPost();
    } catch (e) {
      AppLogger.e('STATS', 'Failed to post batched manual sessions', e);
    }
    await _refreshStatsAndUpNext();
    try {
      final updatedStats = await statsManager.localAllStats;
      HomeWidgetService.updateWidgetFromStats(updatedStats).catchError((e) {
        AppLogger.e('STATS', 'Failed to update home widget', e);
      });
    } catch (widgetError) {
      AppLogger.e(
        'STATS',
        'Failed to get stats for widget update',
        widgetError,
      );
    }

    await _rescheduleRemindersAfterHistoryChange(statsManager);
  }

  return added;
}
