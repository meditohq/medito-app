import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/providers/personal_audio/personal_audio_provider.dart';
import 'package:medito/views/downloads/widgets/personal_audio_section.dart';
import 'package:medito/views/player/widgets/bottom_actions/player_action_bar.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/audio_download_widget.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/audio_speed_widget.dart';
import 'package:medito/views/player/widgets/bottom_actions/widgets/background_sound_button.dart';
import 'package:medito/views/previews/preview_support.dart';

class _StubPersonalAudioNotifier extends PersonalAudioNotifier {
  _StubPersonalAudioNotifier(this.entries);

  final List<PersonalAudioEntry> entries;

  @override
  Future<List<PersonalAudioEntry>> build() async => entries;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Widget _wrap(Widget child, {List<PersonalAudioEntry> entries = const []}) {
  return PreviewShell(
    prefs: const {},
    overrides: [
      personalAudioProvider.overrideWith(
        () => _StubPersonalAudioNotifier(entries),
      ),
    ],
    child: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  testWidgets(
    'PersonalAudioSection renders empty state with device-only notice',
    (tester) async {
      await tester.pumpWidget(_wrap(const PersonalAudioSection()));
      await _settle(tester);

      expect(find.text('Personal audio'), findsOneWidget);
      expect(find.text('Import audio'), findsOneWidget);
      expect(
        find.textContaining('Medito saves a private copy on this device.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('PersonalAudioSection renders populated and missing-file rows', (
    tester,
  ) async {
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

    await tester.pumpWidget(
      _wrap(const PersonalAudioSection(), entries: entries),
    );
    await _settle(tester);

    expect(find.text('Body Scan Session'), findsOneWidget);
    expect(find.text('Deleted File Track'), findsOneWidget);
    expect(find.text('File unavailable — tap to remove'), findsOneWidget);
  });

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
