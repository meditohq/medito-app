// ignore_for_file: use_build_context_synchronously

import 'dart:async';

import 'package:medito/widgets/adaptive/adaptive_player_layout.dart';
import 'package:medito/models/player/playback_request.dart';

import 'dart:ui';
import 'dart:io';

import 'package:medito/constants/constants.dart';
import 'package:medito/exceptions/app_error.dart';
import 'package:medito/models/events/donation/donation_page_model.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/models/timer/timer_session.dart';
import 'package:medito/utils/audio_session_tracker.dart';
import 'package:medito/utils/stats_updater.dart' show handleStats;
import 'package:medito/utils/logger.dart';
import 'package:medito/utils/pending_end_screen.dart';
import 'package:medito/utils/utils.dart';
import 'package:medito/models/stripe/paywall_config_model.dart';
import 'package:medito/providers/donation/donation_page_provider.dart';
import 'package:medito/providers/donation/end_screen_donation_experiment.dart';
import 'package:medito/providers/stripe/payment_service_provider.dart';
import 'package:medito/providers/providers.dart';
import 'package:medito/providers/stats_provider.dart';
import 'package:medito/services/analytics/firebase_analytics_service.dart';
import 'package:medito/views/end_screen/end_screen_view.dart';
import 'package:medito/views/player/session_completion_gate.dart';
import 'package:medito/views/player/widgets/artist_title_widget.dart';
import 'package:medito/views/player/widgets/bottom_actions/player_action_bar.dart';
import 'package:medito/views/player/widgets/duration_indicator_widget.dart';
import 'package:medito/views/player/widgets/stopwatch_elapsed_widget.dart';
import 'package:medito/views/player/widgets/player_buttons/player_buttons_widget.dart';
import 'package:medito/services/audio/session_bell_preview.dart';
import 'package:medito/constants/strings/analytics_event_constants.dart';
import 'package:medito/l10n/app_localizations.dart';
import 'package:medito/widgets/report_button_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/background_sounds/background_sounds_notifier.dart';
import '../../widgets/errors/medito_error_widget.dart';
import '../../utils/health_kit_manager.dart';

class PlayerView extends ConsumerStatefulWidget {
  const PlayerView({super.key});

  @override
  ConsumerState<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends ConsumerState<PlayerView> {
  bool _endScreenOpened = false;
  bool _isClosing = false;
  // Set when play() throws (e.g. offline, native audio failed to start). The
  // caller no longer awaits play() before navigating — we own starting
  // playback here — so this is how a start failure surfaces to the user.
  bool _startFailed = false;

  /// Whether playback has actually started on this screen. Until it has, the
  /// play button shows a spinner regardless of the shared audio state, which
  /// can still hold the previous session's values or briefly read "loaded but
  /// not playing" between load and play — both made the button flicker
  /// play → spinner → pause on open.
  bool _playbackStarted = false;
  Timer? _playbackStartFallback;

  /// Keeps a previous session's completed state from opening the end screen.
  final _completionGate = SessionCompletionGate();
  final _analytics = FirebaseAnalyticsService();
  // Snapshot of stats taken when the player opens, before the session can
  // affect them. EndScreenView uses this as the "before" value so its
  // AnimatedSwitcher actually animates from old streak -> new streak.
  LocalAllStats? _statsAtSessionStart;
  // Read once: dispose() clears the pending end screen and may not use ref.
  late final SharedPreferences _prefs;

  // Holds the end-screen donation ask alive while the player is open so the
  // fetch happens NOW, while the network is known to be up. When a session
  // ends with the screen off, the end screen is pushed on the next resume and
  // Android often hasn't restored connectivity yet — ~3.7% of those asks failed
  // to load (Sep 2026, GA4). A successful prefetch is kept alive by the
  // provider itself; a failed one is dropped when this subscription closes so
  // the end screen retries fresh.
  ProviderSubscription<AsyncValue<DonationPageModel>>? _donationAskWarmup;
  // Same idea for the localized end_screen ladder, only for installs already
  // in the inline-pay arm (peek, never assign here — the card assigns).
  ProviderSubscription<AsyncValue<PaywallConfigModel>>? _endScreenConfigWarmup;

  @override
  void initState() {
    super.initState();
    PendingEndScreen.playerMounted();
    _prefs = ref.read(sharedPreferencesProvider);
    _statsAtSessionStart = ref.read(statsProvider).value;
    // Bells are remembered per scope (on by default for a timer, off under
    // tracks); set before _initializePlayer restores them.
    ref
        .read(backgroundSoundsNotifierProvider.notifier)
        .setTimerScope(ref.read(playerProvider)?.isTimer ?? false);
    _logScreenView();
    // A listener rather than build(): build only sees the latest value, and a
    // not-completed reading between two completed ones must still arm the gate.
    ref.listenManual(
      audioStateProvider.select((s) => s.isCompleted),
      (_, isCompleted) => _completionGate.completionChanged(isCompleted),
    );
    _donationAskWarmup = ref.listenManual(fetchDonationPageProvider, (_, _) {});
    try {
      if (EndScreenDonationExperiment.isInlineVariant(
        ref.read(sharedPreferencesProvider),
      )) {
        _endScreenConfigWarmup = ref.listenManual(
          endScreenPaywallConfigProvider,
          (_, _) {},
        );
        // Also applies Stripe's publishable key, which the inline pay button
        // needs before it can open a sheet (keepAlive provider: no handle).
        unawaited(
          ref
              .read(paymentConfigProvider.future)
              .then(
                (_) {},
                onError: (Object e) =>
                    AppLogger.w('PLAYER', 'Payment config warm-up failed: $e'),
              ),
        );
      }
    } catch (e) {
      AppLogger.w('PLAYER', 'End-screen config warm-up skipped: $e');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startPlayback();
    });
  }

  /// Starts playback for the request the caller prepared. Runs here (rather
  /// than at the call site, awaited before navigation) so the screen opens
  /// instantly and shows a loading state while the audio spins up. A failure
  /// flips [_startFailed] so build() can show a retryable error instead of a
  /// silent, stuck player.
  Future<void> _startPlayback() async {
    final request = ref.read(playerProvider);
    if (request == null) return;
    _completionGate.reset();
    // So the end screen can be rebuilt if the app is killed before this
    // session's completion gets to open it.
    unawaited(PendingEndScreen.start(_prefs, request, _statsAtSessionStart));
    try {
      await ref.read(playerProvider.notifier).play(request);
      if (!mounted) return;
      _completionGate.trackLoaded(
        isCompleted: ref.read(audioStateProvider).isCompleted,
      );
      // If audio never reports playing (e.g. an interruption right at start),
      // stop waiting and show the play button so the user can start it.
      _playbackStartFallback?.cancel();
      _playbackStartFallback = Timer(const Duration(seconds: 3), () {
        if (mounted && !_playbackStarted) {
          setState(() => _playbackStarted = true);
        }
      });
      // The native service must be ready before restoring background audio.
      if (mounted && !_isClosing) unawaited(_initializePlayer());
    } catch (e, st) {
      if (request.isPersonalAudio) {
        AppLogger.e(
          'PLAYER',
          'Failed to start personal audio playback: ${e.runtimeType}',
        );
      } else {
        AppLogger.e('PLAYER', 'Failed to start playback', e, st);
      }
      if (mounted) setState(() => _startFailed = true);
    }
  }

  void _retryPlayback() {
    setState(() {
      _startFailed = false;
      _playbackStarted = false;
    });
    _startPlayback();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _precacheCurrentTrackImage();
  }

  @override
  void dispose() {
    // Analytics: leaving the player (e.g. system back gesture) abandons a
    // paused session. No-op if it's still playing (continues in background) or
    // already completed/stopped.
    unawaited(AudioSessionTracker.instance.onPlayerClosed());
    // Gone with this screen either way: the end screen opened, or the
    // session was closed before it finished.
    PendingEndScreen.playerUnmounted();
    unawaited(PendingEndScreen.clear(_prefs));
    _playbackStartFallback?.cancel();
    _donationAskWarmup?.close();
    _endScreenConfigWarmup?.close();
    super.dispose();
  }

  void _precacheCurrentTrackImage() {
    final currentlyPlayingTrack = ref.read(playerProvider);
    if (currentlyPlayingTrack != null) {
      _precacheImage(currentlyPlayingTrack.coverUrl);
    }
  }

  void _precacheImage(String imageUrl) {
    if (imageUrl.isNotEmpty && Uri.tryParse(imageUrl)?.hasScheme == true) {
      if (!HTTPConstants.isDeadDomain(imageUrl)) {
        try {
          final networkImage = NetworkImage(imageUrl);
          unawaited(
            precacheImage(networkImage, context).catchError((error) {
              AppLogger.d(
                'PlayerView',
                'Failed to precache image: \$imageUrl, error: \$error',
              );
            }),
          );
        } catch (e) {
          AppLogger.d(
            'PlayerView',
            'Failed to create or precache image: \$imageUrl, error: \$e',
          );
        }
      }
    }
  }

  Future<void> _logScreenView() async {
    final currentlyPlayingTrack = ref.read(playerProvider);
    final parameters = currentlyPlayingTrack != null
        ? {
            'trackid': currentlyPlayingTrack.isPersonalAudio
                ? kPersonalAudioAnalyticsFileId
                : currentlyPlayingTrack.trackId,
          }
        : null;

    await _analytics.logScreenView(
      screenName: 'PlayerView',
      parameters: parameters,
    );
  }

  Future<void> _initializePlayer() async {
    final currentlyPlayingTrack = ref.watch(playerProvider);
    if (currentlyPlayingTrack?.hasBackgroundSound ?? false) {
      ref
          .read(backgroundSoundsNotifierProvider.notifier)
          .playBackgroundSoundFromPref();
    } else {
      // Stop background sound if track doesn't allow it
      ref.read(backgroundSoundsNotifierProvider.notifier).stopBackgroundSound();
    }

    var healthKitManager = HealthKitManager();
    if (await healthKitManager.isHealthSyncPermitted() != true) {
      // Only auto-prompt once; after that the user can opt in via Settings.
      // Avoids re-asking every session when they've declined.
      await healthKitManager.maybeRequestAuthorization();
    }

    // Only enable DND if permission is already granted and toggle is on
    if (Platform.isAndroid) {
      final dndNotifier = ref.read(dndProvider.notifier);
      final hasAccess = await dndNotifier.hasAccess();
      if (hasAccess) {
        await dndNotifier.setDndMode(true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild on completion; the gate decides whether it is this session's.
    ref.watch(audioStateProvider.select((s) => s.isCompleted));
    if (_completionGate.isSessionComplete(ref.read(audioStateProvider))) {
      _openEndScreen();
    }

    final currentlyPlayingTrack = ref.watch(playerProvider);

    ref.listen(playerProvider.select((p) => p?.coverUrl), (_, next) {
      if (next != null) {
        _precacheImage(next);
      }
    });

    // Listen for track changes and handle background sounds
    ref.listen(playerProvider.select((p) => p?.hasBackgroundSound), (
      previous,
      next,
    ) {
      if (next == false) {
        // Stop background sound if track doesn't allow it
        ref
            .read(backgroundSoundsNotifierProvider.notifier)
            .stopBackgroundSound();
      } else if (next == true) {
        // Start background sound if track allows it
        ref
            .read(backgroundSoundsNotifierProvider.notifier)
            .playBackgroundSoundFromPref();
      }
    });

    if (currentlyPlayingTrack == null) {
      return MeditoErrorWidget(
        error: const UnknownError(),
        onTap: () => Navigator.pop(context),
      );
    }

    if (_startFailed) {
      return MeditoErrorWidget(
        error: const UnknownError(),
        onTap: _retryPlayback,
      );
    }

    final isPlaying = ref.watch(audioStateProvider.select((s) => s.isPlaying));
    ref.listen(audioStateProvider.select((s) => s.isPlaying), (_, playing) {
      if (playing && !_playbackStarted) {
        _playbackStartFallback?.cancel();
        setState(() => _playbackStarted = true);
      }
    });

    // The transport (play/pause + progress) is genuinely loading until the
    // native player reports it's playing or knows the duration. Everything
    // else on screen is already final, so only the play button shows a spinner.
    // Buffering (initial spin-up OR a mid-session re-buffer on a slow network)
    // counts as loading too — the spinner in place of the play button is the
    // right signal there, so we don't gate it to the start.
    final audioState = ref.watch(audioStateProvider);
    final isAudioLoading =
        !audioState.isCompleted &&
        (!_playbackStarted || audioState.isBuffering);

    return PopScope<void>(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          _resetState();
          unawaited(_stopAudio());
        }
      },
      child: PlayerScreenLayout(
        currentlyPlayingTrack: currentlyPlayingTrack,
        isPlaying: isPlaying,
        isAudioLoading: isAudioLoading,
        isBackgroundSoundSelected: _isBackgroundSoundSelected(),
        onPlayPausePressed: onPlayPausePressed,
        onSpeedChanged: (speed) =>
            ref.read(playerProvider.notifier).setSpeed(speed),
        onClosePressed: () => _handleClose(),
        onEndSession: _endTimerSession,
      ),
    );
  }

  /// End session on a timer: records the time sat so far as a session (a
  /// stopwatch only ever ends this way) and opens the end screen, like a
  /// track finishing. Under a minute it is discarded, like closing a track.
  void _endTimerSession() {
    final request = ref.read(playerProvider);
    if (request == null || !request.isTimer) return;
    if (_endScreenOpened || _isClosing) return;

    final elapsed = Duration(
      seconds: ref.read(audioStateProvider).position ~/ 1000,
    );
    final recorded = elapsed >= kMinRecordedTimerSession;
    unawaited(
      _analytics.logEvent(
        name: AnalyticsEventConstants.timerEnded,
        parameters: {
          AnalyticsEventConstants.paramTimerMode: request.timerMode.name,
          AnalyticsEventConstants.paramElapsedSeconds: elapsed.inSeconds,
          AnalyticsEventConstants.paramRecorded: recorded ? 1 : 0,
        },
      ),
    );

    if (!recorded) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.timerTooShort)),
      );
      _handleClose();
      return;
    }

    // Marks the analytics session complete before _stopAudio's stop() would
    // log it as abandoned; handleStats confirms it again once recorded.
    unawaited(AudioSessionTracker.instance.onCompleted(fileId: request.fileId));
    // Same path as a native completion, so stats, history, streak, Health,
    // reminders and the home widget all update, offline included.
    unawaited(
      handleStats({
        TypeConstants.trackIdKey: timerSessionId(elapsed),
        TypeConstants.durationIdKey: elapsed.inMilliseconds,
        TypeConstants.fileIdKey: request.fileId,
        TypeConstants.guideIdKey: '',
        TypeConstants.timestampIdKey: DateTime.now().millisecondsSinceEpoch,
        // Use the same title that a natively finished countdown reports (e.g. "Timer").
        TypeConstants.titleKey: request.title,
      }),
    );

    // A countdown that runs out rings its closing bell before the end; ending
    // early (or finishing a stopwatch) rings it as the end screen opens.
    final bgSounds = ref.read(backgroundSoundsNotifierProvider.notifier);
    final bellsOn = ref
        .read(backgroundSoundsNotifierProvider)
        .selectedBellPattern
        .hasEnd;
    final volume = bgSounds.scaledVolume(
      ref.read(backgroundSoundsNotifierProvider).volume,
    );
    final bell = ref.read(sessionBellPreviewProvider);
    _openEndScreen(
      // Rung once the player has really stopped: on iOS stop() releases the
      // audio session asynchronously, and a release landing after the bell
      // started silenced it. (A fixed 400ms wait used to stand in for this and
      // lost the race on a slow stop.) The bell's own player reactivates the
      // session.
      afterStop: bellsOn
          ? () => unawaited(
              bell
                  .play(volume)
                  .catchError(
                    (Object e) =>
                        AppLogger.w('BELLS', 'Closing bell failed: $e'),
                  ),
            )
          : null,
    );
  }

  void onPlayPausePressed() {
    final isPlaying = ref.read(audioStateProvider).isPlaying;

    // Control primary track
    ref.read(playerProvider.notifier).playPause();

    // For iOS, we need to explicitly toggle background sound too
    // Android will handle it in the native implementation
    if (Platform.isIOS) {
      ref
          .read(backgroundSoundsNotifierProvider.notifier)
          .togglePlayPause(isPlaying);
    }
  }

  bool _isBackgroundSoundSelected() {
    final bgSoundNotifier = ref.watch(backgroundSoundsNotifierProvider);
    final isPlaying = ref.watch(audioStateProvider.select((s) => s.isPlaying));

    return isPlaying && bgSoundNotifier.hasAnySound;
  }

  void _handleClose({bool shouldPop = true}) {
    if (_isClosing) {
      return;
    }
    _isClosing = true;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _resetState();
      unawaited(_stopAudio());

      await ref.read(dndProvider.notifier).setDndMode(false);
      _endScreenOpened = false;

      if (shouldPop && Navigator.canPop(context)) {
        Navigator.pop(context);
      }

      _isClosing = false;
    });
  }

  /// Completes when the primary player has finished stopping.
  Future<void> _stopAudio() {
    final stopped = ref.read(playerProvider.notifier).stop();
    ref.read(backgroundSoundsNotifierProvider.notifier).stopBackgroundSound();
    return stopped;
  }

  void _resetState() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(audioStateProvider.notifier).resetState();
    });
  }

  void _openEndScreen({VoidCallback? afterStop}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_endScreenOpened && mounted) {
        _resetState();
        final stopped = _stopAudio();
        if (afterStop != null) unawaited(stopped.then((_) => afterStop()));
        final currentlyPlayingTrack = ref.read(playerProvider);
        if (currentlyPlayingTrack == null) return;

        // handleStats (run from the platform on completion) has already
        // written the new completion to local stats and pushed it through
        // statsProvider via refreshFromLocal — so no refresh() is needed
        // here. We pass the pre-session snapshot so EndScreenView can
        // animate from the old streak to the current one.
        unawaited(ref.read(dndProvider.notifier).setDndMode(false));

        // pushReplacement swaps whatever route is on top. If a sheet (repeat,
        // speed, background sound) is open when the session ends, that would
        // replace the sheet and leave the player underneath, so back from the
        // end screen returned to the player. Close anything above the player
        // first so the end screen always replaces the player itself.
        final navigator = Navigator.of(context);
        final playerRoute = ModalRoute.of(context);
        if (playerRoute != null && playerRoute.isActive) {
          navigator.popUntil((route) => route == playerRoute);
        }

        navigator.pushReplacement(
          MaterialPageRoute(
            builder: (context) => EndScreenView(
              request: currentlyPlayingTrack,
              priorStats: _statsAtSessionStart,
            ),
          ),
        );

        _endScreenOpened = true;
      }
    });
  }
}

/// The production player surface, separated from playback lifecycle for previews.
/// Existing controls and their callbacks are shared at every window size.
class PlayerScreenLayout extends StatelessWidget {
  const PlayerScreenLayout({
    super.key,
    required this.currentlyPlayingTrack,
    required this.isPlaying,
    required this.isAudioLoading,
    required this.isBackgroundSoundSelected,
    required this.onPlayPausePressed,
    required this.onSpeedChanged,
    required this.onClosePressed,
    this.onEndSession,
  });

  final PlaybackRequest currentlyPlayingTrack;
  final bool isPlaying;
  final bool isAudioLoading;
  final bool isBackgroundSoundSelected;
  final VoidCallback onPlayPausePressed;
  final ValueChanged<double> onSpeedChanged;
  final VoidCallback onClosePressed;

  /// Ends a timer session early and records it. Unused for tracks.
  final VoidCallback? onEndSession;

  @override
  Widget build(BuildContext context) {
    final title = currentlyPlayingTrack.title;
    final artistName = currentlyPlayingTrack.guideName;
    final artistUrl = currentlyPlayingTrack.artist?.path;
    final imageUrl = currentlyPlayingTrack.coverUrl;
    final isTimer = currentlyPlayingTrack.isTimer;
    final isStopwatch =
        isTimer && currentlyPlayingTrack.timerMode == TimerMode.stopwatch;
    // A timer ends with the stop button; tracks keep their repeat control.
    final onStop = isTimer ? onEndSession : null;
    return Scaffold(
      extendBody: true,
      extendBodyBehindAppBar: true,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final expanded =
              constraints.maxWidth >= 700 && constraints.maxHeight >= 440;
          return Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // No cover (a timer): a dark backdrop so the white
                    // controls read the same as over a blurred cover.
                    if (imageUrl.isEmpty)
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              ColorConstants.onyx,
                              ColorConstants.greyIsTheNewBlack,
                            ],
                          ),
                        ),
                      ),
                    if (imageUrl.isNotEmpty &&
                        !HTTPConstants.isDeadDomain(imageUrl))
                      // ImageFiltered (not BackdropFilter) — blurs only the
                      // cover image itself, never the screen behind. Using
                      // BackdropFilter here leaks the underlying route
                      // during pop animations, blurring the previous screen
                      // for a frame.
                      ImageFiltered(
                        imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                        child: _FadingNetworkImage(imageUrl: imageUrl),
                      ),
                    // Dark enough for the white title and controls to reach
                    // 3:1 over a white cover (0.3 managed about 2:1).
                    Container(
                      color: ColorConstants.black.withOpacityValue(0.45),
                    ),
                  ],
                ),
              ),
              RepaintBoundary(
                child: SafeArea(
                  child: Stack(
                    children: [
                      Center(
                        child: SingleChildScrollView(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 32.0,
                            ),
                            child: constraints.maxHeight >= 440
                                ? _PortraitPlayerLayout(
                                    expanded: expanded,
                                    title: title,
                                    artistName: artistName,
                                    artistUrl: artistUrl,
                                    totalDurationMs:
                                        currentlyPlayingTrack.duration,
                                    isPlaying: isPlaying,
                                    isLoading: isAudioLoading,
                                    onPlayPause: onPlayPausePressed,
                                    isStopwatch: isStopwatch,
                                    onStop: onStop,
                                  )
                                : ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 1040,
                                    ),
                                    child: _LandscapePlayerLayout(
                                      title: title,
                                      artistName: artistName,
                                      artistUrl: artistUrl,
                                      totalDurationMs:
                                          currentlyPlayingTrack.duration,
                                      isPlaying: isPlaying,
                                      isLoading: isAudioLoading,
                                      onPlayPause: onPlayPausePressed,
                                      isStopwatch: isStopwatch,
                                      onStop: onStop,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                      if (!isTimer && !currentlyPlayingTrack.isPersonalAudio)
                        Positioned(
                          top: 16,
                          right: 16,
                          child: ReportButtonWidget(
                            request: currentlyPlayingTrack,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.endDocked,
      bottomNavigationBar: PlayerActionBar(
        request: currentlyPlayingTrack,
        isBackgroundSoundSelected: isBackgroundSoundSelected,
        onSpeedChanged: onSpeedChanged,
        onClosePressed: onClosePressed,
      ),
    );
  }
}

class _PortraitPlayerLayout extends ConsumerWidget {
  const _PortraitPlayerLayout({
    this.expanded = false,
    required this.title,
    required this.artistName,
    required this.artistUrl,
    required this.totalDurationMs,
    required this.isPlaying,
    required this.isLoading,
    required this.onPlayPause,
    this.isStopwatch = false,
    this.onStop,
  });

  final bool expanded;
  final String title;
  final String? artistName;
  final String? artistUrl;
  final int totalDurationMs;
  final bool isPlaying;
  final bool isLoading;
  final VoidCallback onPlayPause;
  final bool isStopwatch;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AdaptivePlayerLayout(
      expanded: expanded,
      heading: ArtistTitleWidget(
        trackTitle: title,
        artistName: artistName ?? '',
        artistUrlPath: artistUrl,
        isPlayerScreen: true,
      ),
      controls: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isStopwatch)
            const StopwatchElapsedWidget()
          else
            DurationIndicatorWidget(
              fallbackDurationMs: totalDurationMs,
              onSeekEnd: (value) {
                ref.read(playerProvider.notifier).seekToPosition(value);
              },
            ),
          const SizedBox(height: 24),
          PlayerButtonsWidget(
            isPlaying: isPlaying,
            isLoading: isLoading,
            onPlayPause: onPlayPause,
            onSkip10SecondsBackward: () =>
                ref.read(playerProvider.notifier).skip10SecondsBackward(),
            onSkip10SecondsForward: () =>
                ref.read(playerProvider.notifier).skip10SecondsForward(),
            isPortrait: true,
            showSkipButtons: !isStopwatch,
            onStop: onStop,
          ),
        ],
      ),
    );
  }
}

class _LandscapePlayerLayout extends ConsumerWidget {
  const _LandscapePlayerLayout({
    required this.title,
    required this.artistName,
    required this.artistUrl,
    required this.totalDurationMs,
    required this.isPlaying,
    required this.isLoading,
    required this.onPlayPause,
    this.isStopwatch = false,
    this.onStop,
  });

  final String title;
  final String? artistName;
  final String? artistUrl;
  final int totalDurationMs;
  final bool isPlaying;
  final bool isLoading;
  final VoidCallback onPlayPause;
  final bool isStopwatch;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ArtistTitleWidget(
          trackTitle: title,
          artistName: artistName ?? '',
          artistUrlPath: artistUrl,
          isPlayerScreen: true,
        ),
        if (isStopwatch)
          const StopwatchElapsedWidget()
        else
          DurationIndicatorWidget(
            fallbackDurationMs: totalDurationMs,
            onSeekEnd: (value) {
              ref.read(playerProvider.notifier).seekToPosition(value);
            },
          ),
        PlayerButtonsWidget(
          isPlaying: isPlaying,
          isLoading: isLoading,
          onPlayPause: onPlayPause,
          onSkip10SecondsBackward: () =>
              ref.read(playerProvider.notifier).skip10SecondsBackward(),
          onSkip10SecondsForward: () =>
              ref.read(playerProvider.notifier).skip10SecondsForward(),
          isPortrait: false,
          showSkipButtons: !isStopwatch,
          onStop: onStop,
        ),
      ],
    );
  }
}

class _FadingNetworkImage extends StatefulWidget {
  final String imageUrl;

  const _FadingNetworkImage({required this.imageUrl});

  @override
  State<_FadingNetworkImage> createState() => _FadingNetworkImageState();
}

class _FadingNetworkImageState extends State<_FadingNetworkImage> {
  bool _imageLoaded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor = isDark
        ? ColorConstants.greyIsTheNewGrey
        : ColorConstants.lightBackground;

    return Stack(
      fit: StackFit.expand,
      children: [
        // Grey background while loading
        Container(color: backgroundColor),

        // Network image with fade-in effect
        AnimatedOpacity(
          opacity: _imageLoaded ? 1.0 : 0.0,
          duration: const Duration(seconds: 2),
          child: Image.network(
            widget.imageUrl,
            fit: BoxFit.cover,
            // Blurred backdrop: decorative.
            excludeFromSemantics: true,
            cacheWidth: MediaQuery.of(context).size.width.toInt(),
            errorBuilder: (context, error, stackTrace) {
              return Container(color: backgroundColor);
            },
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (frame != null && !_imageLoaded) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    setState(() {
                      _imageLoaded = true;
                    });
                  }
                });
              }
              return child;
            },
          ),
        ),
      ],
    );
  }
}
