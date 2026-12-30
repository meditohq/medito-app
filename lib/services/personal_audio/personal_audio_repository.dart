import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  static const corruptIndexFileName = 'index.json.corrupt';
  static const indexSchemaVersion = 1;
  static const _stalePartMaxAge = Duration(hours: 1);
  static const defaultFallbackTitle = 'Personal meditation';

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
    var normalized = dir.absolute.path;
    while (normalized.length > 1 &&
        normalized.endsWith(Platform.pathSeparator)) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    _cachedStorageDir = normalized;
    return normalized;
  }

  String _childPath(String dir, String leaf) =>
      '$dir${Platform.pathSeparator}$leaf';

  /// Loads all saved personal audio entries, ordered newest first, and sweeps
  /// any stale `.part` staging files or orphaned audio copies left by a crash.
  Future<List<PersonalAudioEntry>> loadEntries({
    String fallbackTitle = defaultFallbackTitle,
  }) => _enqueue(() async {
    final dir = await _storageDir();
    final tracks = await _readIndexOrRecover(dir, fallbackTitle: fallbackTitle);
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
    String fallbackTitle = defaultFallbackTitle,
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
        : File('$targetBasePath.part.$ext').absolute.path;
    final normalizedPicked = File(picked.stagedPath).absolute.path;
    final stagedFile =
        expectedStagedPath != null && normalizedPicked == expectedStagedPath
        ? File(normalizedPicked)
        : null;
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
      if (stagedFile == null) {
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
        final current = await _readIndexOrRecover(
          dir,
          fallbackTitle: fallbackTitle,
        );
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
  Future<void> renameTrack(
    String id,
    String newTitle, {
    String fallbackTitle = defaultFallbackTitle,
  }) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) {
      throw const PersonalAudioException(PersonalAudioErrorCode.invalidTitle);
    }
    final dir = await _storageDir();
    await _enqueue(() async {
      final current = await _readIndexOrRecover(
        dir,
        fallbackTitle: fallbackTitle,
      );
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
  Future<void> deleteTrack(
    String id, {
    String fallbackTitle = defaultFallbackTitle,
  }) async {
    final dir = await _storageDir();
    await _enqueue(() async {
      final current = await _readIndexOrRecover(
        dir,
        fallbackTitle: fallbackTitle,
      );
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

  Future<List<PersonalAudioTrack>> _readIndexOrRecover(
    String dir, {
    String fallbackTitle = defaultFallbackTitle,
  }) async {
    final indexFile = File(_childPath(dir, indexFileName));
    if (!indexFile.existsSync()) {
      // If index.json was lost (e.g., partial crash or manual removal) while
      // saved audio files remain on disk, rebuild the index before cleanup can
      // treat them as orphans.
      final recovered = await _rebuildTracksFromSavedFiles(
        dir,
        fallbackTitle: fallbackTitle,
      );
      if (recovered.isNotEmpty) {
        try {
          await _writeIndexAtomically(dir, recovered);
        } catch (_) {
          throw const PersonalAudioException(
            PersonalAudioErrorCode.storageUnavailable,
          );
        }
      }
      return recovered;
    }

    final Uint8List rawBytes;
    try {
      rawBytes = await indexFile.readAsBytes();
    } catch (_) {
      // Transient/permission I/O failure — do not quarantine or overwrite.
      throw const PersonalAudioException(
        PersonalAudioErrorCode.storageUnavailable,
      );
    }

    try {
      final rawContents = utf8.decode(rawBytes);
      final decoded = jsonDecode(rawContents);
      if (decoded is Map && decoded['tracks'] is List) {
        final rawTracks = decoded['tracks'] as List;
        return [
          for (final raw in rawTracks) ?PersonalAudioTrack.tryFromJson(raw),
        ];
      }
    } on FormatException {
      // Fall through to quarantine & rebuild.
    }
    return _quarantineAndRebuildIndex(
      dir,
      indexFile,
      fallbackTitle: fallbackTitle,
    );
  }

  /// Copies an unreadable or corrupt `index.json` aside as `index.json.corrupt`
  /// and atomically replaces `index.json` with a rebuilt list from valid saved
  /// audio files in [dir] so loading, Retry, and future imports recover without
  /// ever leaving `index.json` missing on a failed write.
  Future<List<PersonalAudioTrack>> _quarantineAndRebuildIndex(
    String dirPath,
    File indexFile, {
    required String fallbackTitle,
  }) async {
    try {
      final recovered = await _rebuildTracksFromSavedFiles(
        dirPath,
        fallbackTitle: fallbackTitle,
      );
      final quarantine = File(_childPath(dirPath, corruptIndexFileName));
      if (indexFile.existsSync()) {
        await indexFile.copy(quarantine.path);
      }
      // Atomically replaces index.json via tmp rename; if this throws, the
      // original index.json stays in place so the next Retry can recover again.
      await _writeIndexAtomically(dirPath, recovered);
      return recovered;
    } catch (_) {
      throw const PersonalAudioException(
        PersonalAudioErrorCode.storageUnavailable,
      );
    }
  }

  Stream<({File file, String leaf})> _listCandidateFiles(String dirPath) async* {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (_inFlightPaths.contains(entity.absolute.path)) continue;
      final leaf = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      yield (file: entity, leaf: leaf);
    }
  }

  Future<List<PersonalAudioTrack>> _rebuildTracksFromSavedFiles(
    String dirPath, {
    required String fallbackTitle,
  }) async {
    final effectiveFallback = fallbackTitle.trim().isEmpty
        ? defaultFallbackTitle
        : fallbackTitle.trim();
    final recovered = <PersonalAudioTrack>[];

    await for (final entry in _listCandidateFiles(dirPath)) {
      final leaf = entry.leaf;
      if (!isValidStoredPersonalAudioFileName(leaf)) continue;

      try {
        final stat = await entry.file.stat();
        if (stat.size <= 0 || stat.size > kMaxPersonalAudioFileBytes) continue;
        final duration = await durationProber.probeDuration(entry.file.path);
        if (duration == null || duration <= Duration.zero) continue;
        final dot = leaf.lastIndexOf('.');
        final id = dot > 0 ? leaf.substring(0, dot) : leaf;
        if (id.isEmpty) continue;
        recovered.add(
          PersonalAudioTrack(
            id: id,
            title: effectiveFallback,
            fileName: leaf,
            durationMs: duration.inMilliseconds,
            addedAtMs: stat.modified.toUtc().millisecondsSinceEpoch,
          ),
        );
      } catch (_) {
        // Skip unreadable individual files so one bad file does not block recovery.
      }
    }

    recovered.sort((a, b) {
      final byTime = b.addedAtMs.compareTo(a.addedAtMs);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return recovered;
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
    final indexedNames = {for (final t in indexedTracks) t.fileName};
    final cutoff = _clock().toUtc().subtract(_stalePartMaxAge);
    await for (final entry in _listCandidateFiles(dirPath)) {
      final leaf = entry.leaf;
      if (leaf == indexFileName ||
          leaf == '$indexFileName.tmp' ||
          leaf == corruptIndexFileName) {
        continue;
      }
      final isPart = leaf.contains('.part.') || leaf.endsWith('.part');
      final isOrphanAudio =
          isValidStoredPersonalAudioFileName(leaf) &&
          !indexedNames.contains(leaf);
      if (!isPart && !isOrphanAudio) continue;
      try {
        final modified = (await entry.file.stat()).modified.toUtc();
        if (modified.isBefore(cutoff)) {
          await _safeDelete(entry.file);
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
