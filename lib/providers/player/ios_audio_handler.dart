import 'dart:async';

import '../../services/audio/ios_session_bells.dart';

import 'package:medito/models/models.dart' show PlaybackRequest;
import 'package:medito/providers/background_sounds/background_sounds_notifier.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:rxdart/rxdart.dart';

import '../../constants/types/type_constants.dart';
import '../../src/audio_pigeon.g.dart';
import '../../utils/completed_tracks_storage.dart';
import '../../utils/stats_updater.dart';
import '../../utils/logger.dart';

class IosAudioHandler extends BaseAudioHandler {
  final _player = AudioPlayer();
  late final sessionBells = IosSessionBells(_player);
  // Distinguish a repeat boundary from terminal completion; never wait for bells.
  final _sessionCompleted = BehaviorSubject<bool>.seeded(false);
  bool _isInitialized = false;
  RepeatMode _currentRepeatMode = RepeatMode.none;
  bool _hasReplayedOnce = false;

  /// Full play-throughs of the current track, counting repeats. The first is
  /// recorded as the session; each later one only adds its listening time.
  int _completedPlaythroughs = 0;

  /// While the player is paused the audio session is kept active so a quick
  /// resume stays seamless and the lock-screen controls remain. If the pause
  /// lasts longer than this the user has likely walked away, so the session is
  /// released to stop iOS keeping the app alive in the background.
  static const _pauseGracePeriod = Duration(minutes: 3);
  Timer? _pauseDeactivationTimer;

  IosAudioHandler();

  Future<void> ensureInitialized() async {
    if (_isInitialized) return;

    try {
      final session = await AudioSession.instance;

      // Configure interruption handling
      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              _player.setVolume(_player.volume * 0.5);
              break;
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              _player.pause();
              break;
          }
        } else {
          switch (event.type) {
            case AudioInterruptionType.duck:
              _player.setVolume(_player.volume * 2.0);
              break;
            case AudioInterruptionType.pause:
              if (_player.playing) {
                _player.play();
              }
              break;
            case AudioInterruptionType.unknown:
              break;
          }
        }
      });

      session.becomingNoisyEventStream.listen((_) {
        _player.pause();
      });

      await session.configure(
        const AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.none,
          avAudioSessionMode: AVAudioSessionMode.defaultMode,
          avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
        ),
      );

      _setupPlaybackState();
      _setupEventListeners();

      _isInitialized = true;
    } catch (e) {
      AppLogger.e('IOS', 'Failed to initialize audio session: $e');
      rethrow;
    }
  }

  void _setupPlaybackState() {
    playbackState.add(
      playbackState.value.copyWith(
        controls: [
          MediaControl.rewind,
          MediaControl.play,
          MediaControl.fastForward,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setSpeed,
          MediaAction.pause,
          MediaAction.play,
        },
        playing: false,
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        speed: 1.0,
      ),
    );
  }

  void _setupEventListeners() {
    iosStateStream.listen((event) {
      mediaItem.add(
        MediaItem(
          id: event.track.toString(),
          title: event.track.title,
          artist: event.track.artist,
          duration: event.duration,
          // A timer session has no cover; an empty URI is not "no art".
          artUri: event.track.imageUrl.isEmpty
              ? null
              : Uri.parse(event.track.imageUrl),
          playable: true,
          displayTitle: event.track.title,
          displaySubtitle: event.track.artist,
        ),
      );

      playbackState.add(
        playbackState.value.copyWith(
          updatePosition: event.position,
          bufferedPosition: event.bufferedPosition,
          speed: event.speed,
          playing: event.playerState.playing,
        ),
      );
    });

    _player.processingStateStream.listen((state) async {
      if (state != ProcessingState.completed) _sessionCompleted.add(false);
      if (state == ProcessingState.completed) {
        // Handle repeat once mode
        if (_currentRepeatMode == RepeatMode.once && !_hasReplayedOnce) {
          _hasReplayedOnce = true;
          unawaited(_recordPlaythrough());
          await _player.seek(Duration.zero);
          await _player.play();
          return;
        }

        await _recordPlaythrough(terminal: true);
      }
    });

    // Repeat forever (LoopMode.one) never reaches `completed`; each loop back
    // to the start surfaces as an auto-advance discontinuity instead.
    // just_audio also reports autoAdvance when a new source is loaded, so only
    // count it when the same, already-playing item wrapped around.
    _player.positionDiscontinuityStream.listen((discontinuity) {
      final prev = discontinuity.previousEvent;
      final curr = discontinuity.event;
      const active = {ProcessingState.ready, ProcessingState.buffering};
      final isLoop =
          discontinuity.reason == PositionDiscontinuityReason.autoAdvance &&
          _currentRepeatMode == RepeatMode.infinite &&
          active.contains(prev.processingState) &&
          active.contains(curr.processingState) &&
          prev.duration != null &&
          prev.duration == curr.duration;
      if (isLoop) unawaited(_recordPlaythrough());
    });

    _player.playbackEventStream.listen((event) {
      final playing = _player.playing;

      playbackState.add(
        playbackState.value.copyWith(
          controls: [
            MediaControl.rewind,
            if (playing) MediaControl.pause else MediaControl.play,
            MediaControl.fastForward,
          ],
          systemActions: const {
            MediaAction.seek,
            MediaAction.seekForward,
            MediaAction.seekBackward,
            MediaAction.setSpeed,
            MediaAction.pause,
            MediaAction.play,
          },
          playing: playing,
          processingState: const {
            ProcessingState.idle: AudioProcessingState.idle,
            ProcessingState.loading: AudioProcessingState.loading,
            ProcessingState.buffering: AudioProcessingState.buffering,
            ProcessingState.ready: AudioProcessingState.ready,
            ProcessingState.completed: AudioProcessingState.completed,
          }[_player.processingState]!,
          updatePosition: _player.position,
          bufferedPosition: _player.bufferedPosition,
          speed: _player.speed,
        ),
      );
    });
  }

  Duration get position => _player.position;

  bool get playing => _player.playerState.playing;

  bool get isComplete =>
      _player.playerState.processingState == ProcessingState.completed;

  final _trackStateSubject = BehaviorSubject<Track>();

  Track get trackState => _trackStateSubject.value;

  Stream<Track> get _trackStateStream => _trackStateSubject.stream;

  Stream<Duration> get positionStream => _player.positionStream;

  Duration? get duration => _player.duration;

  Stream<IosStateData> get iosStateStream =>
      Rx.combineLatest7<
        double,
        PlayerState,
        Track,
        Duration,
        Duration,
        Duration?,
        bool,
        IosStateData
      >(
        _player.speedStream,
        _player.playerStateStream,
        _trackStateStream,
        _player.positionStream,
        _player.bufferedPositionStream,
        _player.durationStream,
        _sessionCompleted.stream,
        (speed, state, track, position, bufferedPosition, duration, completed) {
          return IosStateData(
            speed,
            state.processingState == ProcessingState.completed && !completed
                ? PlayerState(false, ProcessingState.ready)
                : state,
            track,
            position,
            bufferedPosition,
            duration ?? Duration.zero,
          );
        },
      );

  Future<void> _recordPlaythrough({bool terminal = false}) async {
    final firstPlaythrough = ++_completedPlaythroughs == 1;
    final durationMs = (duration ?? position).inMilliseconds;
    final payload = {
      TypeConstants.trackIdKey: trackState.id,
      TypeConstants.titleKey: trackState.title,
      TypeConstants.durationIdKey: durationMs,
      TypeConstants.fileIdKey: trackState.fileId,
      TypeConstants.guideIdKey: trackState.artist ?? '',
      TypeConstants.timestampIdKey: DateTime.now().millisecondsSinceEpoch,
    };
    CompletedTracksStorage? storage;
    String? queuedCompletion;
    // iOS can suspend the app once the audio session is released. Save the
    // receipt first so the next launch or resume can finish recording it.
    if (firstPlaythrough && durationMs > 0) {
      try {
        storage = await CompletedTracksStorage.create();
        queuedCompletion = await storage.addCompletedTrack(payload);
      } catch (e) {
        AppLogger.e('IOS', 'Could not queue completed track: $e');
      }
    }

    if (terminal) {
      _sessionCompleted.add(true);
      _cancelPauseDeactivationTimer();
      try {
        // The ambient player must stop rendering before iOS lets us release
        // the audio session.
        await iosBackgroundPlayer.pause();
        await sessionBells.disable();
      } catch (e) {
        AppLogger.e('IOS', 'Could not stop background audio: $e');
      }
      await _deactivateSession();
    }

    if (durationMs <= 0) return;
    try {
      if (firstPlaythrough) {
        if (await handleStats(payload) && queuedCompletion != null) {
          await storage?.removePendingTracks([queuedCompletion]);
        }
      } else {
        await handleRepeatPlaythrough(payload);
      }
    } catch (e) {
      AppLogger.e('IOS', 'Error recording completed play-through: $e');
    }
  }

  @override
  Future<void> seek(Duration position) {
    return _player.seek(position);
  }

  @override
  Future<void> setSpeed(double speed) {
    return _player.setSpeed(speed);
  }

  Future<void> setCustomRepeatMode(RepeatMode mode) async {
    _currentRepeatMode = mode;
    _hasReplayedOnce = false;

    switch (mode) {
      case RepeatMode.none:
        await _player.setLoopMode(LoopMode.off);
        break;
      case RepeatMode.once:
        await _player.setLoopMode(LoopMode.off);
        break;
      case RepeatMode.infinite:
        await _player.setLoopMode(LoopMode.one);
        break;
    }
  }

  @override
  Future<void> play() async {
    _cancelPauseDeactivationTimer();

    final session = await AudioSession.instance;
    await session.setActive(true);

    unawaited(_player.play());
    // Bells follow _player on their own; resume the ambient sound if any.
    if (iosAmbientActive) unawaited(iosBackgroundPlayer.play());
  }

  @override
  Future<void> pause() async {
    unawaited(_player.pause());
    unawaited(iosBackgroundPlayer.pause());

    // Keep the session active for a quick resume, but release it if the pause
    // is prolonged so iOS stops keeping the app alive in the background.
    _schedulePauseDeactivation();
  }

  @override
  Future<void> stop() async {
    _cancelPauseDeactivationTimer();
    await sessionBells.disable();
    // Await the players so their audio I/O has actually stopped before we
    // deactivate; iOS rejects deactivation while the shared session is busy.
    await _player.stop();
    await iosBackgroundPlayer.pause();
    unawaited(super.stop());
    await _deactivateSession();
  }

  /// Schedules release of the audio session after [_pauseGracePeriod] if the
  /// player is still paused, so an abandoned pause does not keep the app in
  /// background-audio state indefinitely.
  void _schedulePauseDeactivation() {
    _pauseDeactivationTimer?.cancel();
    _pauseDeactivationTimer = Timer(_pauseGracePeriod, () {
      if (!_player.playing) {
        unawaited(_deactivateSession());
      }
    });
  }

  void _cancelPauseDeactivationTimer() {
    _pauseDeactivationTimer?.cancel();
    _pauseDeactivationTimer = null;
  }

  /// Deactivates the iOS audio session so the OS stops treating the app as an
  /// active background-audio app. Without this, the session activated in
  /// [play] stays active after playback stops/completes and keeps the app
  /// running in the background, draining the battery. The
  /// `notifyOthersOnDeactivation` option lets other apps (e.g. music) resume
  /// once we release the session.
  Future<void> _deactivateSession() async {
    try {
      final session = await AudioSession.instance;
      await session.setActive(
        false,
        avAudioSessionSetActiveOptions:
            AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
      );
    } catch (e) {
      AppLogger.e('IOS', 'Failed to deactivate audio session: $e');
    }
  }

  Future<void> setUrl(
    String? downloadPath,
    PlaybackRequest request,
    Track trackData,
  ) async {
    await ensureInitialized();

    _hasReplayedOnce = false;
    _completedPlaythroughs = 0;
    _sessionCompleted.add(false);
    sessionBells.reset();

    if (downloadPath == null) {
      await _player.setAudioSource(
        AudioSource.uri(Uri.parse(request.remoteUrl)),
      );
    } else {
      await _player.setFilePath(downloadPath);
    }

    await setCustomRepeatMode(_currentRepeatMode);

    _trackStateSubject.add(trackData);
  }
}

class IosStateData {
  final double speed;
  final PlayerState playerState;
  final Track track;
  final Duration position;
  final Duration bufferedPosition;
  final Duration duration;

  IosStateData(
    this.speed,
    this.playerState,
    this.track,
    this.position,
    this.bufferedPosition,
    this.duration,
  );
}
