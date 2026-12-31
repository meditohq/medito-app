import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/providers/personal_audio/personal_audio_provider.dart';
import 'package:medito/providers/player/audio_state_provider.dart';
import 'package:medito/providers/player/player_provider.dart';
import 'package:medito/scaffold_messenger_key.dart';
import 'package:medito/services/personal_audio/personal_audio_platform.dart';
import 'package:medito/services/personal_audio/personal_audio_repository.dart';
import 'package:medito/utils/session_origin.dart';
import 'package:medito/views/player/widgets/bottom_actions/player_action_bar.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/audio_download_widget.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/audio_speed_widget.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/background_sound_button.dart';
import 'package:medito/views/previews/preview_support.dart';
import 'package:medito/views/settings/personal_audio_screen.dart';
import 'package:medito/views/settings/settings_screen.dart';

class _NoopPlatform implements PersonalAudioPlatform {
  @override
  Future<String> getStorageDirectory() async => '/tmp/unused';

  @override
  Future<StagedPersonalAudioPick?> pickAndStageAudio({
    required String targetBasePath,
    required Set<String> allowedExtensions,
    required int maxBytes,
  }) async => null;
}

class _NoopProber implements AudioDurationProber {
  @override
  Future<Duration?> probeDuration(String filePath) async =>
      const Duration(minutes: 5);
}

class _FakePersonalAudioRepository extends PersonalAudioRepository {
  _FakePersonalAudioRepository(
    this._entries, {
    this.onLoad,
    this.onImport,
  }) : super(platform: _NoopPlatform(), durationProber: _NoopProber());

  List<PersonalAudioEntry> _entries;
  Future<List<PersonalAudioEntry>> Function()? onLoad;
  Future<PersonalAudioEntry?> Function()? onImport;

  int loadCalls = 0;
  String? lastRenamedId;
  String? lastRenamedTitle;
  String? lastDeletedId;

  @override
  Future<List<PersonalAudioEntry>> loadEntries({
    String fallbackTitle = 'Personal meditation',
  }) async {
    loadCalls++;
    if (onLoad != null) {
      return onLoad!();
    }
    return _entries;
  }

  @override
  Future<PersonalAudioEntry?> importTrack({
    String fallbackTitle = 'Personal meditation',
  }) async {
    final handler = onImport;
    if (handler == null) return null;
    final imported = await handler();
    if (imported != null) {
      _entries = [imported, ..._entries];
    }
    return imported;
  }

  @override
  Future<void> renameTrack(
    String id,
    String newTitle, {
    String fallbackTitle = PersonalAudioRepository.defaultFallbackTitle,
  }) async {
    lastRenamedId = id;
    lastRenamedTitle = newTitle;
    _entries = [
      for (final entry in _entries)
        if (entry.track.id == id)
          PersonalAudioEntry(
            track: entry.track.copyWith(title: newTitle),
            filePath: entry.filePath,
            fileExists: entry.fileExists,
          )
        else
          entry,
    ];
  }

  @override
  Future<void> deleteTrack(
    String id, {
    String fallbackTitle = PersonalAudioRepository.defaultFallbackTitle,
  }) async {
    lastDeletedId = id;
    _entries = _entries.where((entry) => entry.track.id != id).toList();
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Widget _wrapScreen(
  Widget child, {
  _FakePersonalAudioRepository? repo,
  List<PersonalAudioEntry> entries = const [],
}) {
  final repository = repo ?? _FakePersonalAudioRepository(entries);
  return PreviewShell(
    prefs: const {},
    overrides: [
      personalAudioRepositoryProvider.overrideWithValue(repository),
      audioStateProvider.overrideWith(AudioStateNotifier.new),
    ],
    child: ScaffoldMessenger(key: scaffoldMessengerKey, child: child),
  );
}

void main() {
  tearDown(() => SessionOrigin.instance.resetForTesting());

  testWidgets(
    'SettingsScreen opens PersonalAudioScreen from Customisation section',
    (tester) async {
      await tester.pumpWidget(_wrapScreen(const SettingsScreen()));
      await _settle(tester);

      final personalAudioTile = find.text('Personal audio');
      await tester.scrollUntilVisible(
        personalAudioTile,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester);

      expect(personalAudioTile, findsOneWidget);
      await tester.tap(personalAudioTile);
      await _settle(tester);

      expect(find.byType(PersonalAudioScreen), findsOneWidget);
      expect(find.text('Import audio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PersonalAudioScreen renders loading indicator while entries are loading',
    (tester) async {
      final pendingLoad = Completer<List<PersonalAudioEntry>>();
      final repo = _FakePersonalAudioRepository(
        const [],
        onLoad: () => pendingLoad.future,
      );

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), repo: repo),
      );
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.bySemanticsLabel('Loading...'), findsOneWidget);

      pendingLoad.complete(const []);
      await _settle(tester);
      expect(find.text('Import audio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PersonalAudioScreen renders empty state, imports audio, and switches to populated state',
    (tester) async {
      const imported = PersonalAudioEntry(
        track: PersonalAudioTrack(
          id: 'id-new',
          title: 'Evening Breathwork',
          fileName: 'id-new.wav',
          durationMs: 420000,
          addedAtMs: 3000,
        ),
        filePath: '/tmp/id-new.wav',
        fileExists: true,
      );
      final repo = _FakePersonalAudioRepository(
        const [],
        onImport: () async => imported,
      );

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), repo: repo),
      );
      await _settle(tester);

      expect(find.text('Personal audio'), findsOneWidget);
      expect(find.text('Import audio'), findsOneWidget);
      expect(
        find.textContaining('Medito saves a private copy on this device.'),
        findsOneWidget,
      );
      // Populated-only app-bar + button is absent when empty.
      expect(find.byTooltip('Import audio'), findsNothing);

      await tester.tap(find.text('Import audio'));
      await _settle(tester);

      expect(find.text('Evening Breathwork'), findsOneWidget);
      expect(find.byTooltip('Import audio'), findsOneWidget);
      final appBarImportSize = tester.getSize(find.byTooltip('Import audio'));
      expect(appBarImportSize.width, greaterThanOrEqualTo(48));
      expect(appBarImportSize.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PersonalAudioScreen shows snackbars for import error codes and generic errors',
    (tester) async {
      Object nextError = const PersonalAudioException(
        PersonalAudioErrorCode.unsupportedFormat,
      );
      final repo = _FakePersonalAudioRepository(
        const [],
        onImport: () async => throw nextError,
      );

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), repo: repo),
      );
      await _settle(tester);

      await tester.tap(find.text('Import audio'));
      await _settle(tester);
      expect(
        find.text(
          'Unsupported file format. Please choose an MP3, M4A, AAC, or WAV file.',
        ),
        findsOneWidget,
      );
      scaffoldMessengerKey.currentState?.clearSnackBars();
      await _settle(tester);

      nextError = const PersonalAudioException(
        PersonalAudioErrorCode.fileTooLarge,
      );
      await tester.tap(find.text('Import audio'));
      await _settle(tester);
      expect(
        find.text('This file is too large to import (max 250 MB).'),
        findsOneWidget,
      );
      scaffoldMessengerKey.currentState?.clearSnackBars();
      await _settle(tester);

      nextError = const PersonalAudioException(
        PersonalAudioErrorCode.corruptAudio,
      );
      await tester.tap(find.text('Import audio'));
      await _settle(tester);
      expect(
        find.text('Could not read this audio file. Please try another file.'),
        findsOneWidget,
      );
      scaffoldMessengerKey.currentState?.clearSnackBars();
      await _settle(tester);

      nextError = Exception('unexpected');
      await tester.tap(find.text('Import audio'));
      await _settle(tester);
      expect(
        find.text('Could not import this audio file. Please try again.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PersonalAudioScreen renders populated and missing-file rows and confirms removal',
    (tester) async {
      final entries = [
        const PersonalAudioEntry(
          track: PersonalAudioTrack(
            id: 'id-1',
            title: 'Body Scan Session',
            fileName: 'id-1.mp3',
            durationMs: 600000,
            addedAtMs: 2000,
          ),
          filePath: '/tmp/id-1.mp3',
          fileExists: true,
        ),
        const PersonalAudioEntry(
          track: PersonalAudioTrack(
            id: 'id-2',
            title: 'Deleted File Track',
            fileName: 'id-2.m4a',
            durationMs: 300000,
            addedAtMs: 1000,
          ),
          filePath: '/tmp/id-2.m4a',
          fileExists: false,
        ),
      ];
      final repo = _FakePersonalAudioRepository(entries);

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), repo: repo),
      );
      await _settle(tester);

      expect(find.text('Body Scan Session'), findsOneWidget);
      expect(find.text('Deleted File Track'), findsOneWidget);
      expect(find.text('File unavailable — tap to remove'), findsOneWidget);

      // Tapping a missing-file row opens removal confirmation.
      await tester.tap(find.text('Deleted File Track'));
      await _settle(tester);
      expect(find.text('Remove personal audio?'), findsOneWidget);
      await tester.tap(find.text('Remove from Medito'));
      await _settle(tester);

      expect(repo.lastDeletedId, 'id-2');
      expect(find.text('Deleted File Track'), findsNothing);
      expect(find.text('Body Scan Session'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Tapping an available personal audio row prepares playerProvider with sanitized metadata',
    (tester) async {
      const entry = PersonalAudioEntry(
        track: PersonalAudioTrack(
          id: 'id-play',
          title: 'Private Walking Meditation',
          fileName: 'id-play.mp3',
          durationMs: 600000,
          addedAtMs: 2000,
        ),
        filePath: '/tmp/id-play.mp3',
        fileExists: true,
      );
      late WidgetRef capturedRef;
      final repo = _FakePersonalAudioRepository([entry]);

      await tester.pumpWidget(
        _wrapScreen(
          Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              return const PersonalAudioScreen();
            },
          ),
          repo: repo,
        ),
      );
      await _settle(tester);

      await tester.tap(find.text('Private Walking Meditation'));
      await tester.pump();

      final request = capturedRef.read(playerProvider);
      expect(request, isNotNull);
      expect(request!.isPersonalAudio, isTrue);
      expect(request.localFilePath, '/tmp/id-play.mp3');
      expect(request.systemTitle, 'Personal meditation');
      expect(
        SessionOrigin.instance.originFor(request.trackId).source,
        SessionOrigin.personalAudio,
      );
    },
  );

  testWidgets(
    'Rename dialog disposes controller safely through close transition',
    (tester) async {
      final entries = [
        const PersonalAudioEntry(
          track: PersonalAudioTrack(
            id: 'id-1',
            title: 'Body Scan Session',
            fileName: 'id-1.mp3',
            durationMs: 600000,
            addedAtMs: 2000,
          ),
          filePath: '/tmp/id-1.mp3',
          fileExists: true,
        ),
      ];

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), entries: entries),
      );
      await _settle(tester);

      await tester.tap(find.byTooltip('More options'));
      await _settle(tester);
      await tester.tap(find.text('Rename'));
      await _settle(tester);

      await tester.enterText(find.byType(TextField), 'Morning Body Scan');
      await tester.tap(find.text('Save'));
      await _settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Morning Body Scan'), findsOneWidget);
    },
  );

  testWidgets(
    'PersonalAudioScreen real Retry handles repeated failure safely then recovers',
    (tester) async {
      var remainingFailures = 2;
      Completer<List<PersonalAudioEntry>>? pendingRetry;
      final repo = _FakePersonalAudioRepository(
        const [],
        onLoad: () {
          if (pendingRetry != null) {
            final completer = pendingRetry!;
            pendingRetry = null;
            return completer.future;
          }
          if (remainingFailures > 0) {
            remainingFailures--;
            return Future<List<PersonalAudioEntry>>.error(
              const PersonalAudioException(
                PersonalAudioErrorCode.storageUnavailable,
              ),
            );
          }
          return Future.value(const <PersonalAudioEntry>[]);
        },
      );

      await tester.pumpWidget(
        _wrapScreen(const PersonalAudioScreen(), repo: repo),
      );
      await _settle(tester);

      // Initial load failed -> Retry button is shown.
      expect(find.text('Retry'), findsOneWidget);
      expect(repo.loadCalls, 1);

      // First Retry fails too -> no unhandled exception, stays on error screen.
      await tester.tap(find.text('Retry'));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Retry'), findsOneWidget);
      expect(repo.loadCalls, 2);

      // Second Retry shows loading spinner while in flight, then recovers.
      final retryCompleter = Completer<List<PersonalAudioEntry>>();
      pendingRetry = retryCompleter;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      retryCompleter.complete(const []);
      await _settle(tester);
      expect(find.text('Import audio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PersonalAudioScreen adapts cleanly across compact, wide, and 2x text scale',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      const populated = [
        PersonalAudioEntry(
          track: PersonalAudioTrack(
            id: 'id-1',
            title: 'A Very Long Guided Personal Meditation Title For Testing',
            fileName: 'id-1.mp3',
            durationMs: 900000,
            addedAtMs: 2000,
          ),
          filePath: '/tmp/id-1.mp3',
          fileExists: true,
        ),
      ];

      for (final size in [const Size(320, 640), const Size(1200, 800)]) {
        tester.view.physicalSize = size;
        for (final entries in [const <PersonalAudioEntry>[], populated]) {
          await tester.pumpWidget(
            _wrapScreen(const PersonalAudioScreen(), entries: entries),
          );
          await _settle(tester);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'PlayerActionBar hides Download and keeps Background Sound & Speed for personal audio',
    (tester) async {
      const entry = PersonalAudioEntry(
        track: PersonalAudioTrack(
          id: 'id-1',
          title: 'Body Scan Session',
          fileName: 'id-1.mp3',
          durationMs: 600000,
          addedAtMs: 2000,
        ),
        filePath: '/tmp/id-1.mp3',
        fileExists: true,
      );
      final request = personalAudioPlaybackRequest(
        entry,
        systemTitle: 'Personal meditation',
      );

      await tester.pumpWidget(
        PreviewShell(
          prefs: const {},
          overrides: [audioStateProvider.overrideWith(AudioStateNotifier.new)],
          child: Scaffold(
            bottomNavigationBar: PlayerActionBar(
              request: request,
              isBackgroundSoundSelected: false,
              onSpeedChanged: (_) {},
              onClosePressed: () {},
            ),
          ),
        ),
      );
      await _settle(tester);

      expect(find.byType(AudioDownloadWidget), findsNothing);
      expect(find.byType(BackgroundSoundButton), findsOneWidget);
      expect(find.byType(AudioSpeedWidget), findsOneWidget);
    },
  );
}
