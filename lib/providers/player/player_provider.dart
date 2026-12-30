import '../background_sounds/background_sounds_notifier.dart';

import 'package:medito/constants/strings/analytics_event_constants.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medito/models/models.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/timer/timer_session.dart';

import '../../models/player/repeat_mode.dart' as app_repeat;
import '../../src/audio_pigeon.g.dart' as pigeon;
import '../../utils/utils.dart';
import 'audio_state_provider.dart';
import 'download/audio_downloader_provider.dart';
import 'ios_audio_handler.dart';
import 'repeat_state_provider.dart';
import '../../utils/audio_session_tracker.dart';
import '../../utils/logger.dart';
import 'package:medito/utils/session_origin.dart';

final _api = pigeon.MeditoAudioServiceApi();
final _androidServiceApi = pigeon.MeditoAndroidAudioServiceManager();
late IosAudioHandler iosAudioHandler;

final playerProvider = NotifierProvider<PlayerProvider, PlaybackRequest?>(() {
  return PlayerProvider();
});

class PlayerProvider extends Notifier<PlaybackRequest?> {
  @override
  PlaybackRequest? build() => null;

  /// Starts (or restarts) playback for [request]. The provider's state holds
  /// the same [PlaybackRequest] for the lifetime of the session so the player
  /// UI never has to inspect a nested track graph to know what is playing.
  ///
  /// Throws on failure to start playback (e.g. native audio service didn't
  /// start, ExoPlayer threw, iOS audio session couldn't be configured).
  /// Callers MUST wrap in try/catch and surface the failure to the user —
  /// otherwise we end up navigating to a player screen with no audio (silent
  /// failure that looks like a broken app).
  Future<void> play(PlaybackRequest request) async {
    AppLogger.d(
      'PLAYER',
      request.isPersonalAudio
          ? 'Loading personal audio track'
          : 'Loading track: ${request.title}, fileId: ${request.fileId}',
    );

    // The audio state outlives sessions; drop the previous track's (possibly
    // completed, full-position) values so nothing reads them as this one's.
    ref.read(audioStateProvider.notifier).resetState();
    await _playTrack(request);
    state = request;

    // Analytics: playback actually started. Fired after _playTrack so a failed
    // start (which rethrows above) does not count as a started session. Also
    // abandons any prior session that never completed (track switch).
    final origin = SessionOrigin.instance.originFor(request.trackId);
    unawaited(
      AudioSessionTracker.instance.onStarted(
        fileId: request.isPersonalAudio
            ? kPersonalAudioAnalyticsFileId
            : request.fileId,
        guide: request.isTimer
            ? AnalyticsEventConstants.timerGuide
            : request.isPersonalAudio
            ? kPersonalAudioAnalyticsGuide
            : request.guideName,
        durationMs: request.duration,
        startSource: request.isTimer
            ? SessionOrigin.timer
            : request.isPersonalAudio
            ? SessionOrigin.personalAudio
            : origin.source,
        packId: request.isTimer || request.isPersonalAudio
            ? null
            : origin.packId,
      ),
    );
  }

  /// Sets the current request WITHOUT starting playback, so the player screen
  /// can be pushed immediately and render its title/cover/duration from this
  /// request while the audio loads. [PlayerView] then calls [play] itself.
  /// Also used to warm-prepare next-up tracks.
  ///
  /// Compares the whole request (not just trackId) so switching voice or
  /// duration on the same track still updates the pending file.
  void prepare(PlaybackRequest request) {
    if (state == request) return;
    state = request;
  }

  /// Builds the OS media-session / lock-screen metadata for [request].
  ///
  /// Personal audio tracks always publish a generic system title so private
  /// filenames and session titles never leak to lock screens, watches, or car
  /// displays.
  static pigeon.Track buildSystemTrackMetadata(PlaybackRequest request) {
    if (request.isPersonalAudio) {
      return pigeon.Track(
        id: request.trackId,
        title: request.systemTitle ?? 'Personal meditation',
        fileId: request.fileId,
        artist: '',
        artistUrl: null,
        description: '',
        imageUrl: '',
      );
    }
    return pigeon.Track(
      id: request.trackId,
      title: request.title,
      fileId: request.fileId,
      artist: request.guideName ?? '',
      artistUrl: request.artist?.path,
      description: request.description,
      imageUrl: request.coverUrl,
    );
  }

  Future<void> _playTrack(PlaybackRequest request) async {
    AppLogger.d(
      'PLAYER',
      request.isPersonalAudio
          ? '_playTrack called for personal audio session'
          : '_playTrack called for track: ${request.trackId}, file: ${request.fileId}',
    );

    String? downloadPath;
    String url;
    if (request.isPersonalAudio) {
      final path = request.localFilePath;
      if (path == null || path.isEmpty || !File(path).existsSync()) {
        throw const PersonalAudioException(
          PersonalAudioErrorCode.fileUnavailable,
        );
      }
      downloadPath = path;
      url = Uri.file(path).toString();
    } else {
      // Timer playback sources are local and don't go through the downloader.
      downloadPath = request.isTimer
          ? null
          : await ref
                .read(audioDownloaderProvider.notifier)
                .getTrackPath(_constructFileName(request));
      url = downloadPath ?? request.remoteUrl;
      AppLogger.d('PLAYER', 'Will use path: $url');
    }

    // Both engines outlive the player screen and keep their last repeat mode
    // and speed across tracks, while each player screen starts at repeat off /
    // 1.0x. Reset them so a leftover "repeat forever" can't loop a session
    // (and block the end screen) and a slowed-down speed doesn't carry over.
    // A timer has no repeat control; its length is the session.
    final repeatMode = request.isTimer
        ? app_repeat.RepeatMode.none
        : ref.read(repeatStateProvider);

    final trackData = buildSystemTrackMetadata(request);

    if (Platform.isAndroid) {
      AppLogger.d(
        'PLAYER',
        'On Android - starting service and checking readiness',
      );
      // NOTE: errors here intentionally propagate to play() and onwards to the
      // caller. Previously this was a swallow ('catch (e) { log; }') which
      // resolved play() successfully despite playback never starting, leading
      // to a silent-fail player screen. See P0-4 in the audit.
      await _androidServiceApi.startService();
      AppLogger.d(
        'PLAYER',
        'Service start requested, now waiting briefly before checking readiness',
      );
      await Future.delayed(const Duration(milliseconds: 500));

      final isReady = await _waitForServiceReadiness();

      if (isReady) {
        AppLogger.d('PLAYER', 'Service is ready, proceeding with playback');
      } else {
        AppLogger.w(
          'PLAYER',
          'Service failed to become ready, attempting playback anyway',
        );
        await Future.delayed(const Duration(seconds: 1));
      }
      setRepeatMode(repeatMode);
      setSpeed(1.0);
      await _playAudioWithRetry(url, trackData);
      if (request.hasBackgroundSound) {
        await ref
            .read(backgroundSoundsNotifierProvider.notifier)
            .prepareSessionBells(forTimer: request.isTimer);
      } else {
        await _api.setSessionBells(false, 'beginningMiddleEnd');
      }
    } else {
      AppLogger.d('PLAYER', 'On iOS - setting up audio');
      // NOTE: errors here intentionally propagate (see comment above for the
      // Android path). _playAudioWithRetry on Android already rethrows after
      // its retry budget — iOS has no such retry layer, so a single failure
      // here propagates immediately. That's intentional: callers need to know.
      setRepeatMode(repeatMode);
      setSpeed(1.0);
      await iosAudioHandler.setUrl(downloadPath, request, trackData);
      AppLogger.d('PLAYER', 'iOS setUrl succeeded');
      if (request.hasBackgroundSound) {
        await ref
            .read(backgroundSoundsNotifierProvider.notifier)
            .prepareSessionBells(forTimer: request.isTimer);
      } else {
        await iosAudioHandler.sessionBells.disable();
      }
      await iosAudioHandler.play();
      AppLogger.d('PLAYER', 'iOS play() called');
    }
  }

  Future<bool> _waitForServiceReadiness() async {
    const maxAttempts = 10;
    const initialDelayMs = 500;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        AppLogger.d(
          'PLAYER',
          'Checking if service is ready (attempt ${attempt + 1})',
        );
        final isReady = await _androidServiceApi.isServiceReady();
        AppLogger.d(
          'PLAYER',
          'Service readiness check returned: $isReady (attempt ${attempt + 1})',
        );

        if (isReady) {
          AppLogger.d('PLAYER', 'Service is ready');
          return true;
        } else {
          AppLogger.d('PLAYER', 'Service not ready yet, waiting...');
          final delayMs = initialDelayMs * (1 << attempt);
          await Future.delayed(Duration(milliseconds: delayMs));
        }
      } catch (e) {
        AppLogger.e(
          'PLAYER',
          'Error during service readiness check (attempt ${attempt + 1})',
          e,
        );
        final delayMs = initialDelayMs * (1 << attempt);
        await Future.delayed(Duration(milliseconds: delayMs));
      }
    }

    AppLogger.e('PLAYER', 'Service readiness check timed out');
    return false;
  }

  Future<void> _playAudioWithRetry(String url, pigeon.Track trackData) async {
    const maxAttempts = 3;
    const initialDelayMs = 300;

    final isPersonal = isPersonalAudioSessionId(trackData.id);
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        AppLogger.d(
          'PLAYER',
          isPersonal
              ? 'Calling playAudio for personal audio (attempt ${attempt + 1})'
              : 'Calling playAudio with url: $url (attempt ${attempt + 1})',
        );

        await _api.playAudio(pigeon.AudioData(url: url, track: trackData));

        AppLogger.d('PLAYER', 'playAudio call succeeded');
        return;
      } catch (e) {
        AppLogger.e(
          'PLAYER',
          isPersonal
              ? 'Error playing personal audio (attempt ${attempt + 1}): ${e.runtimeType}'
              : 'Error playing audio (attempt ${attempt + 1}): $e',
        );

        if (attempt < maxAttempts - 1) {
          final delayMs = initialDelayMs * (1 << attempt);
          AppLogger.d('PLAYER', 'Retrying playAudio in ${delayMs}ms...');
          await Future.delayed(Duration(milliseconds: delayMs));
        } else {
          rethrow;
        }
      }
    }
  }

  String _constructFileName(PlaybackRequest request) =>
      '${request.trackId}-${request.fileId}${getAudioFileExtension(request.remoteUrl)}';

  Future<void> seekToPosition(int position) async {
    if (Platform.isAndroid) {
      await _api.seekToPosition(position);
    } else {
      await iosAudioHandler.seek(Duration(milliseconds: position));
    }
  }

  /// Completes once the platform player has actually stopped (on iOS that
  /// includes releasing the audio session), so a caller can safely start
  /// other audio afterwards. Never throws.
  Future<void> stop() async {
    // Analytics: closing the player ends the session. No-op if it already
    // completed (the completion path also calls stop()).
    unawaited(AudioSessionTracker.instance.onStopped());
    try {
      if (Platform.isAndroid) {
        await _api.stopAudio();
      } else {
        await iosAudioHandler.stop();
      }
    } catch (e) {
      AppLogger.w('PLAYER', 'Stopping playback failed: $e');
    }
  }

  void setSpeed(double speed) {
    if (Platform.isAndroid) {
      _api.setSpeed(speed);
    } else {
      iosAudioHandler.setSpeed(speed);
    }
  }

  void setRepeatMode(app_repeat.RepeatMode mode) {
    final pigeonMode = switch (mode) {
      app_repeat.RepeatMode.none => pigeon.RepeatMode.none,
      app_repeat.RepeatMode.once => pigeon.RepeatMode.once,
      app_repeat.RepeatMode.infinite => pigeon.RepeatMode.infinite,
    };
    if (Platform.isAndroid) {
      _api.setRepeatMode(pigeonMode);
    } else {
      iosAudioHandler.setCustomRepeatMode(pigeonMode);
    }
  }

  void skip10SecondsForward() {
    if (Platform.isAndroid) {
      _api.skip10SecondsForward();
    } else {
      iosAudioHandler.seek(
        iosAudioHandler.position + const Duration(seconds: 15),
      );
    }
  }

  void skip10SecondsBackward() {
    if (Platform.isAndroid) {
      _api.skip10SecondsBackward();
    } else {
      iosAudioHandler.seek(
        iosAudioHandler.position - const Duration(seconds: 15),
      );
    }
  }

  void playPause() {
    if (Platform.isAndroid) {
      _api.playPauseAudio();
    } else {
      if (iosAudioHandler.playing) {
        iosAudioHandler.pause();
      } else {
        iosAudioHandler.play();
      }
    }
  }
}

const audioPercentageListened = 0.8;
const androidNotificationIcon = 'logo';
const notificationId = 1595122;
const androidNotificationChannelId = 'medito_reminder_channel';
