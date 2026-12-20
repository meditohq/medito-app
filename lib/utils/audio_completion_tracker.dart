import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/timer/timer_session.dart';
import 'package:medito/utils/day_boundary.dart';

class AudioCompletionTracker {
  /// Checks if a track crossed the user-perceived day boundary.
  ///
  /// With `dayBoundaryOffset = Duration.zero` (default) this is the legacy
  /// midnight check. A positive offset (e.g. +4h) shifts the boundary later,
  /// so a late-night session no longer counts as "crossing".
  static bool checkTrackCrossedMidnight({
    required int endTimestamp,
    required int duration,
    Duration dayBoundaryOffset = Duration.zero,
  }) {
    var endTime = DateTime.fromMillisecondsSinceEpoch(endTimestamp);
    var startTime = DateTime.fromMillisecondsSinceEpoch(
      endTimestamp - duration,
    );

    final startDay = dayOf(startTime, dayBoundaryOffset);
    final endDay = dayOf(endTime, dayBoundaryOffset);

    return startDay.isBefore(endDay);
  }

  /// Whether [audioCompleted] is already part of [stats]'s history.
  ///
  /// A session's identity here is its id plus its timestamp (the same pair
  /// `removeAudioCompleted` and `replaceAudioCompleted` match on). The
  /// platform replays a completion that it still has on disk when the process
  /// died before acknowledging it, so the same pair arrives again in a fresh
  /// process and must not be recorded twice.
  static bool isAlreadyRecorded(
    LocalAllStats? stats,
    LocalAudioCompleted audioCompleted,
  ) => (stats?.audioCompleted ?? const <LocalAudioCompleted>[]).any(
    (entry) =>
        entry.id == audioCompleted.id &&
        entry.timestamp == audioCompleted.timestamp,
  );

  /// Updates stats with a new completed audio track. Callers that must not
  /// record the same session twice check [isAlreadyRecorded] first.
  static LocalAllStats updateStatsWithCompletedAudio({
    required LocalAllStats? stats,
    required LocalAudioCompleted audioCompleted,
    required int duration,
  }) {
    // tracksChecked marks catalogue tracks as done. Timer and personal audio
    // ids carry their length, so each one would be a new, meaningless entry.
    final checksTrack =
        !isTimerSessionId(audioCompleted.id) &&
        !isPersonalAudioSessionId(audioCompleted.id);
    if (stats == null) {
      return LocalAllStats.empty().copyWith(
        audioCompleted: [audioCompleted],
        tracksChecked: [if (checksTrack) audioCompleted.id],
        totalTracksCompleted: 1,
        totalTimeListened: duration,
        updated: DateTime.now().toUtc().millisecondsSinceEpoch,
      );
    }

    final newDuration = duration + (stats.totalTimeListened);
    final newTotalTracks = 1 + (stats.totalTracksCompleted);

    var updatedTracksCompleted = [...?stats.tracksChecked];
    if (checksTrack && !updatedTracksCompleted.contains(audioCompleted.id)) {
      updatedTracksCompleted.add(audioCompleted.id);
    }

    return stats.copyWith(
      tracksChecked: updatedTracksCompleted,
      audioCompleted: [...?stats.audioCompleted, audioCompleted],
      totalTracksCompleted: newTotalTracks,
      updated: DateTime.now().toUtc().millisecondsSinceEpoch,
      totalTimeListened: newDuration,
    );
  }

  /// Adds the minutes of a repeated play-through (repeat once / forever).
  /// The first play-through is already recorded as the session via
  /// [updateStatsWithCompletedAudio]; repetitions only add listening time so
  /// looping one track does not inflate the session count.
  static LocalAllStats addRepeatListeningTime({
    required LocalAllStats? stats,
    required int duration,
  }) {
    return (stats ?? LocalAllStats.empty()).copyWith(
      totalTimeListened: (stats?.totalTimeListened ?? 0) + duration,
      updated: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
  }
}
