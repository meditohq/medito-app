import 'package:medito/models/player/playback_request.dart';

/// Prefix for synthetic stats IDs recorded when a user finishes playing an
/// imported personal audio track (`personal-<seconds>`).
///
/// Mirrors [kTimerSessionIdPrefix] (`timer-<seconds>`): encodes the session
/// length in the ID so history can show "Personal audio · 15 min" without ever
/// storing a user filename, title, or per-file identifier in stats or analytics.
const kPersonalAudioSessionIdPrefix = 'personal-';

/// Fixed, privacy-preserving analytics `file_id` and `guide` values for
/// personal audio sessions. User titles, filenames, UUIDs, and file paths must
/// never be sent to analytics or crash reporting.
const kPersonalAudioAnalyticsFileId = 'personal';
const kPersonalAudioAnalyticsGuide = 'personal';

/// Whether personal audio completions are included in remote stats uploads.
///
/// Kept `false` until the backend stats API is confirmed to accept
/// `personal-<seconds>` IDs and reconcile repeated same-day sessions cleanly.
/// Local stats, streaks, consistency score, calendar history, home widgets, and
/// Apple Health / Health Connect export still record personal sessions.
const kSyncPersonalSessions = false;

/// Cross-platform audio extensions supported identically by Android Media3 and
/// iOS AVFoundation (`just_audio`).
const kSupportedPersonalAudioExtensions = {'mp3', 'm4a', 'aac', 'wav'};

/// Maximum size accepted when importing a single personal audio file (250 MB).
const kMaxPersonalAudioFileBytes = 250 * 1024 * 1024;

final _safeStoredFileNamePattern = RegExp(
  r'^[a-zA-Z0-9_-]+\.(mp3|m4a|aac|wav)$',
);

/// Builds the synthetic stats ID for a personal audio session of [duration].
String personalAudioSessionId(Duration duration) {
  final seconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  return '$kPersonalAudioSessionIdPrefix$seconds';
}

/// Whether [id] is a synthetic personal audio session ID (`personal-<seconds>`).
bool isPersonalAudioSessionId(String id) =>
    id.startsWith(kPersonalAudioSessionIdPrefix);

/// Extracts the recorded duration from a personal audio session ID, or `null`
/// for any other ID.
Duration? personalAudioSessionDuration(String id) {
  if (!isPersonalAudioSessionId(id)) return null;
  final seconds = int.tryParse(
    id.substring(kPersonalAudioSessionIdPrefix.length),
  );
  if (seconds == null || seconds < 0) return null;
  return Duration(seconds: seconds);
}

/// Synthetic file ID for [PendingEndScreen] matching without exposing any UUID
/// or filename.
String personalAudioFileId(Duration duration) =>
    '$kPersonalAudioSessionIdPrefix${duration.inMilliseconds}';

/// Returns `true` when [fileName] is a safe leaf filename under the private
/// personal-audio directory (no path separators, traversal, or foreign ext).
bool isValidStoredPersonalAudioFileName(String fileName) =>
    _safeStoredFileNamePattern.hasMatch(fileName);

/// Normalizes a raw file extension (with or without leading dot) to lowercase,
/// returning `null` when it is not in [kSupportedPersonalAudioExtensions].
String? normalizeSupportedAudioExtension(String? rawExtension) {
  if (rawExtension == null) return null;
  final cleaned = rawExtension.trim().replaceFirst(RegExp(r'^\.+'), '').toLowerCase();
  return kSupportedPersonalAudioExtensions.contains(cleaned) ? cleaned : null;
}

/// Extracts a normalized supported extension from [fileNameOrPath], or `null`.
String? extractSupportedAudioExtension(String? fileNameOrPath) {
  if (fileNameOrPath == null || fileNameOrPath.isEmpty) return null;
  final dot = fileNameOrPath.lastIndexOf('.');
  if (dot < 0 || dot == fileNameOrPath.length - 1) return null;
  return normalizeSupportedAudioExtension(fileNameOrPath.substring(dot + 1));
}

/// Derives a readable default title from an imported file's display name.
String derivePersonalAudioTitle(
  String rawDisplayName, {
  String fallback = 'Personal meditation',
}) {
  final leaf = rawDisplayName.split(RegExp(r'[/\\]')).last.trim();
  if (leaf.isEmpty) return fallback;
  final dot = leaf.lastIndexOf('.');
  final stem = dot > 0 ? leaf.substring(0, dot) : leaf;
  final cleaned = stem
      .replaceAll(RegExp(r'[_-]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned.isEmpty ? fallback : cleaned;
}

/// Opaque error codes for personal audio operations so user filenames and paths
/// never appear in logs, UI alerts, or crash reports.
enum PersonalAudioErrorCode {
  unsupportedFormat,
  fileTooLarge,
  corruptAudio,
  copyFailed,
  storageUnavailable,
  fileUnavailable,
  invalidTitle,
}

/// Domain exception carrying only an opaque [PersonalAudioErrorCode].
class PersonalAudioException implements Exception {
  const PersonalAudioException(this.code);

  final PersonalAudioErrorCode code;

  @override
  String toString() => 'PersonalAudioException(${code.name})';
}

/// Persisted metadata for one locally imported personal audio track.
class PersonalAudioTrack {
  const PersonalAudioTrack({
    required this.id,
    required this.title,
    required this.fileName,
    required this.durationMs,
    required this.addedAtMs,
  });

  /// Local-only UUID. Never sent to analytics, crash reporting, or remote APIs.
  final String id;

  /// User-facing display title (shown only inside Medito UI).
  final String title;

  /// Leaf filename inside the private backup-excluded `personal_audio` folder.
  final String fileName;

  /// Probed playback duration in milliseconds.
  final int durationMs;

  /// Import timestamp in UTC milliseconds since epoch.
  final int addedAtMs;

  PersonalAudioTrack copyWith({
    String? id,
    String? title,
    String? fileName,
    int? durationMs,
    int? addedAtMs,
  }) => PersonalAudioTrack(
    id: id ?? this.id,
    title: title ?? this.title,
    fileName: fileName ?? this.fileName,
    durationMs: durationMs ?? this.durationMs,
    addedAtMs: addedAtMs ?? this.addedAtMs,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'fileName': fileName,
    'durationMs': durationMs,
    'addedAtMs': addedAtMs,
  };

  static PersonalAudioTrack? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    final fileName = raw['fileName'];
    final durationMs = raw['durationMs'];
    final addedAtMs = raw['addedAtMs'];
    if (id is! String ||
        id.isEmpty ||
        title is! String ||
        title.trim().isEmpty ||
        fileName is! String ||
        !isValidStoredPersonalAudioFileName(fileName) ||
        durationMs is! num ||
        durationMs <= 0 ||
        addedAtMs is! num) {
      return null;
    }
    return PersonalAudioTrack(
      id: id,
      title: title.trim(),
      fileName: fileName,
      durationMs: durationMs.toInt(),
      addedAtMs: addedAtMs.toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PersonalAudioTrack &&
          id == other.id &&
          title == other.title &&
          fileName == other.fileName &&
          durationMs == other.durationMs &&
          addedAtMs == other.addedAtMs;

  @override
  int get hashCode => Object.hash(id, title, fileName, durationMs, addedAtMs);
}

/// View entry pairing persisted metadata with its resolved on-device path and
/// current presence check.
class PersonalAudioEntry {
  const PersonalAudioEntry({
    required this.track,
    required this.filePath,
    required this.fileExists,
  });

  final PersonalAudioTrack track;
  final String filePath;
  final bool fileExists;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PersonalAudioEntry &&
          track == other.track &&
          filePath == other.filePath &&
          fileExists == other.fileExists;

  @override
  int get hashCode => Object.hash(track, filePath, fileExists);
}

/// Builds a [PlaybackRequest] for a local personal audio entry.
///
/// Uses an explicit [PlaybackRequest.isPersonalAudio] discriminator and
/// [PlaybackRequest.localFilePath] instead of overloading timer sessions or
/// stuffing a `file://` path into [PlaybackRequest.remoteUrl].
PlaybackRequest personalAudioPlaybackRequest(
  PersonalAudioEntry entry, {
  required String systemTitle,
}) {
  final duration = Duration(milliseconds: entry.track.durationMs);
  return PlaybackRequest(
    trackId: personalAudioSessionId(duration),
    fileId: personalAudioFileId(duration),
    title: entry.track.title,
    description: '',
    coverUrl: '',
    remoteUrl: '',
    duration: entry.track.durationMs,
    hasBackgroundSound: true,
    isPersonalAudio: true,
    localFilePath: entry.filePath,
    systemTitle: systemTitle,
  );
}
