import 'dart:convert';
import 'dart:io';

import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/services/personal_audio/personal_audio_platform.dart';
import 'package:uuid/uuid.dart';

/// Stores imported personal audio tracks and their versioned index inside a
/// private, backup-excluded application directory.
///
/// All index mutations serialize through a single write queue and commit via
/// temporary-file rename so interrupted writes never corrupt the index or leave
/// unreferenced `.part` staging files behind.
class PersonalAudioRepository {
  PersonalAudioRepository({
    required this.platform,
    required this.durationProber,
    String Function()? idGenerator,
    DateTime Function()? clock,
  }) : _idGenerator = idGenerator ?? const Uuid().v4,
       _clock = clock ?? DateTime.now;

  static const indexFileName = 'index.json';
  static const indexSchemaVersion = 1;
  static const _stalePartMaxAge = Duration(hours: 1);

  final PersonalAudioPlatform platform;
  final AudioDurationProber durationProber;
  final String Function() _idGenerator;
  final DateTime Function() _clock;

  Future<void> _writes = Future<void>.value();
  String? _cachedStorageDir;
  final Set<String> _inFlightPaths = <String>{};

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final next = _writes.then((_) => action());
    _writes = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String> _storageDir() async {
    final cached = _cachedStorageDir;
    if (cached != null) return cached;
    final path = await platform.getStorageDirectory();
    final dir = Directory(path);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    _cachedStorageDir = dir.path;
    return dir.path;
  }

  String _childPath(String dir, String leaf) =>
      '$dir${Platform.pathSeparator}$leaf';

  /// Loads all saved personal audio entries, ordered newest first, and sweeps
  /// any stale `.part` staging files or orphaned audio copies left by a crash.
  Future<List<PersonalAudioEntry>> loadEntries() => _enqueue(() async {
    final dir = await _storageDir();
    final tracks = await _readIndex(dir);
    await _cleanupStaleAndOrphanFiles(dir, tracks);
    tracks.sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    return [
      for (final track in tracks)
        PersonalAudioEntry(
          track: track,
          filePath: _childPath(dir, track.fileName),
          fileExists: File(_childPath(dir, track.fileName)).existsSync(),
        ),
    ];
  });

  /// Prompts the user to pick one audio file, validates format and playability,
  /// promotes the staged `.part.<ext>` file atomically, and persists the
  /// updated index. Returns `null` when the user cancels the picker.
  Future<PersonalAudioEntry?> importTrack({
    String fallbackTitle = 'Personal meditation',
  }) async {
    final dir = await _storageDir();
    final id = _idGenerator();
    final targetBasePath = _childPath(dir, id);

    final picked = await platform.pickAndStageAudio(
      targetBasePath: targetBasePath,
      allowedExtensions: kSupportedPersonalAudioExtensions,
      maxBytes: kMaxPersonalAudioFileBytes,
    );
    if (picked == null) return null;

    final ext = normalizeSupportedAudioExtension(picked.extension);
    final expectedStagedPath = ext == null
        ? null
        : '$targetBasePath.part.$ext';
    final normalizedPicked = File(picked.stagedPath).absolute.path;
    final normalizedDirPrefix =
        '${Directory(dir).absolute.path}${Platform.pathSeparator}';
    final isContained = normalizedPicked.startsWith(normalizedDirPrefix);
    final stagedFile = isContained ? File(normalizedPicked) : null;
    if (stagedFile != null) {
      _inFlightPaths.add(stagedFile.path);
    }

    File? committedFile;
    try {
      if (ext == null) {
        throw const PersonalAudioException(
          PersonalAudioErrorCode.unsupportedFormat,
        );
      }
      if (stagedFile == null ||
          expectedStagedPath == null ||
          normalizedPicked != File(expectedStagedPath).absolute.path) {
        throw const PersonalAudioException(PersonalAudioErrorCode.copyFailed);
      }
      if (!stagedFile.existsSync()) {
        throw const PersonalAudioException(PersonalAudioErrorCode.copyFailed);
      }
      final length = await stagedFile.length();
      if (length <= 0) {
        throw const PersonalAudioException(PersonalAudioErrorCode.corruptAudio);
      }
      if (length > kMaxPersonalAudioFileBytes) {
        throw const PersonalAudioException(PersonalAudioErrorCode.fileTooLarge);
      }

      final duration = await durationProber.probeDuration(stagedFile.path);
      if (duration == null || duration <= Duration.zero) {
        throw const PersonalAudioException(PersonalAudioErrorCode.corruptAudio);
      }

      final fileName = '$id.$ext';
      if (!isValidStoredPersonalAudioFileName(fileName)) {
        throw const PersonalAudioException(PersonalAudioErrorCode.copyFailed);
      }
      final finalPath = _childPath(dir, fileName);
      _inFlightPaths.add(File(finalPath).absolute.path);
      committedFile = await stagedFile.rename(finalPath);

      final track = PersonalAudioTrack(
        id: id,
        title: derivePersonalAudioTitle(
          picked.displayName,
          fallback: fallbackTitle,
        ),
        fileName: fileName,
        durationMs: duration.inMilliseconds,
        addedAtMs: _clock().toUtc().millisecondsSinceEpoch,
      );

      await _enqueue(() async {
        final current = await _readIndex(dir);
        current.removeWhere((item) => item.id == track.id);
        current.insert(0, track);
        await _writeIndexAtomically(dir, current);
      });

      return PersonalAudioEntry(
        track: track,
        filePath: committedFile.path,
        fileExists: true,
      );
    } catch (_) {
      if (stagedFile != null) {
        await _safeDelete(stagedFile);
      }
      if (committedFile != null) {
        await _safeDelete(committedFile);
      }
      rethrow;
    } finally {
      if (stagedFile != null) {
        _inFlightPaths.remove(stagedFile.path);
      }
      if (committedFile != null) {
        _inFlightPaths.remove(committedFile.absolute.path);
      }
    }
  }

  /// Renames an existing track in the local index.
  Future<void> renameTrack(String id, String newTitle) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) {
      throw const PersonalAudioException(PersonalAudioErrorCode.invalidTitle);
    }
    final dir = await _storageDir();
    await _enqueue(() async {
      final current = await _readIndex(dir);
      final updated = [
        for (final track in current)
          if (track.id == id) track.copyWith(title: trimmed) else track,
      ];
      await _writeIndexAtomically(dir, updated);
    });
  }

  /// Removes a track's private audio copy and removes it from the local index.
  ///
  /// Deletes the audio file before updating the index so a filesystem failure
  /// never silently leaves a private recording behind while reporting removal.
  Future<void> deleteTrack(String id) async {
    final dir = await _storageDir();
    await _enqueue(() async {
      final current = await _readIndex(dir);
      PersonalAudioTrack? removed;
      final remaining = <PersonalAudioTrack>[];
      for (final track in current) {
        if (track.id == id) {
          removed = track;
        } else {
          remaining.add(track);
        }
      }
      final target = removed;
      if (target != null && isValidStoredPersonalAudioFileName(target.fileName)) {
        final audioFile = File(_childPath(dir, target.fileName));
        if (audioFile.existsSync()) {
          try {
            await audioFile.delete();
          } catch (_) {
            throw const PersonalAudioException(
              PersonalAudioErrorCode.copyFailed,
            );
          }
        }
      }
      await _writeIndexAtomically(dir, remaining);
    });
  }

  Future<List<PersonalAudioTrack>> _readIndex(String dir) async {
    final indexFile = File(_childPath(dir, indexFileName));
    if (!indexFile.existsSync()) return <PersonalAudioTrack>[];
    try {
      final decoded = jsonDecode(await indexFile.readAsString());
      if (decoded is! Map) {
        throw const PersonalAudioException(
          PersonalAudioErrorCode.storageUnavailable,
        );
      }
      final rawTracks = decoded['tracks'];
      if (rawTracks is! List) {
        throw const PersonalAudioException(
          PersonalAudioErrorCode.storageUnavailable,
        );
      }
      return [
        for (final raw in rawTracks) ?PersonalAudioTrack.tryFromJson(raw),
      ];
    } on PersonalAudioException {
      rethrow;
    } catch (_) {
      throw const PersonalAudioException(
        PersonalAudioErrorCode.storageUnavailable,
      );
    }
  }

  Future<void> _writeIndexAtomically(
    String dir,
    List<PersonalAudioTrack> tracks,
  ) async {
    final indexFile = File(_childPath(dir, indexFileName));
    final tmpFile = File(_childPath(dir, '$indexFileName.tmp'));
    final payload = jsonEncode({
      'schemaVersion': indexSchemaVersion,
      'tracks': [for (final t in tracks) t.toJson()],
    });
    await tmpFile.writeAsString(payload, flush: true);
    await tmpFile.rename(indexFile.path);
  }

  Future<void> _cleanupStaleAndOrphanFiles(
    String dirPath,
    List<PersonalAudioTrack> indexedTracks,
  ) async {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;
    final indexedNames = {for (final t in indexedTracks) t.fileName};
    final cutoff = _clock().toUtc().subtract(_stalePartMaxAge);
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final absPath = entity.absolute.path;
      if (_inFlightPaths.contains(absPath)) continue;
      final leaf = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      if (leaf == indexFileName || leaf == '$indexFileName.tmp') continue;
      final isPart = leaf.contains('.part.') || leaf.endsWith('.part');
      final isOrphanAudio =
          isValidStoredPersonalAudioFileName(leaf) &&
          !indexedNames.contains(leaf);
      if (!isPart && !isOrphanAudio) continue;
      try {
        final modified = (await entity.stat()).modified.toUtc();
        if (modified.isBefore(cutoff)) {
          await _safeDelete(entity);
        }
      } catch (_) {
        // Ignore transient filesystem errors during opportunistic cleanup.
      }
    }
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }
}
