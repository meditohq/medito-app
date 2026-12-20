import 'dart:io';

import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:path_provider/path_provider.dart';

/// Result returned by the native picker after staging a private copy of the
/// user's selected audio file at [stagedPath] (a `.part` file inside the
/// backup-excluded personal audio storage directory).
class StagedPersonalAudioPick {
  const StagedPersonalAudioPick({
    required this.stagedPath,
    required this.displayName,
    required this.extension,
  });

  final String stagedPath;
  final String displayName;
  final String extension;
}

/// Platform seam for private backup-excluded storage and system audio picking.
///
/// Implemented via a small native MethodChannel on Android (SAF `OpenDocument`
/// + `noBackupFilesDir`) and iOS (`UIDocumentPickerViewController` +
/// `Application Support` with `isExcludedFromBackup`), with no broad storage
/// permissions or third-party picker plugins.
abstract class PersonalAudioPlatform {
  /// Returns the absolute path to the private backup-excluded directory where
  /// personal audio files and their index live, creating it if needed.
  Future<String> getStorageDirectory();

  /// Opens the native audio document picker and streams the selected file to
  /// `<targetBasePath>.part.<ext>`, returning `null` if the user cancels.
  Future<StagedPersonalAudioPick?> pickAndStageAudio({
    required String targetBasePath,
    required Set<String> allowedExtensions,
    required int maxBytes,
  });
}

/// Probes decoded playback duration for a staged local audio file.
abstract class AudioDurationProber {
  /// Returns the decoded audio duration, or `null` if the file cannot be
  /// decoded as playable audio.
  Future<Duration?> probeDuration(String filePath);
}

class JustAudioDurationProber implements AudioDurationProber {
  const JustAudioDurationProber();

  @override
  Future<Duration?> probeDuration(String filePath) async {
    final player = AudioPlayer();
    try {
      final duration = await player.setFilePath(filePath);
      if (duration != null && duration > Duration.zero) {
        return duration;
      }
      final fallback = player.duration;
      if (fallback != null && fallback > Duration.zero) {
        return fallback;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      await player.dispose();
    }
  }
}

class MethodChannelPersonalAudioPlatform implements PersonalAudioPlatform {
  MethodChannelPersonalAudioPlatform({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'medito.app/personal_audio';

  final MethodChannel _channel;

  @override
  Future<String> getStorageDirectory() async {
    try {
      final path = await _channel.invokeMethod<String>('getStorageDirectory');
      if (path != null && path.isNotEmpty) {
        return path;
      }
    } on MissingPluginException {
      // Fallback for non-mobile test hosts.
    } on PlatformException {
      throw const PersonalAudioException(
        PersonalAudioErrorCode.storageUnavailable,
      );
    }

    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}${Platform.pathSeparator}personal_audio');
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  @override
  Future<StagedPersonalAudioPick?> pickAndStageAudio({
    required String targetBasePath,
    required Set<String> allowedExtensions,
    required int maxBytes,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'pickAndStageAudio',
        {
          'targetBasePath': targetBasePath,
          'allowedExtensions': allowedExtensions.toList(growable: false),
          'maxBytes': maxBytes,
        },
      );
      if (raw == null) return null;

      final stagedPath = raw['stagedPath'] as String?;
      final displayName = raw['displayName'] as String? ?? '';
      final extension = normalizeSupportedAudioExtension(
        raw['extension'] as String?,
      );
      if (stagedPath == null || stagedPath.isEmpty || extension == null) {
        throw const PersonalAudioException(
          PersonalAudioErrorCode.unsupportedFormat,
        );
      }
      return StagedPersonalAudioPick(
        stagedPath: stagedPath,
        displayName: displayName,
        extension: extension,
      );
    } on PlatformException catch (e) {
      throw PersonalAudioException(_mapPlatformErrorCode(e.code));
    } on MissingPluginException {
      throw const PersonalAudioException(
        PersonalAudioErrorCode.storageUnavailable,
      );
    }
  }

  static PersonalAudioErrorCode _mapPlatformErrorCode(String code) =>
      switch (code) {
        'unsupported_format' => PersonalAudioErrorCode.unsupportedFormat,
        'file_too_large' => PersonalAudioErrorCode.fileTooLarge,
        'storage_unavailable' => PersonalAudioErrorCode.storageUnavailable,
        _ => PersonalAudioErrorCode.copyFailed,
      };
}
