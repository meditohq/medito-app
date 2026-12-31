import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medito/l10n/app_localizations.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/providers/locale_provider.dart';
import 'package:medito/services/personal_audio/personal_audio_platform.dart';
import 'package:medito/services/personal_audio/personal_audio_repository.dart';

final personalAudioPlatformProvider = Provider<PersonalAudioPlatform>(
  (ref) => MethodChannelPersonalAudioPlatform(),
);

final audioDurationProberProvider = Provider<AudioDurationProber>(
  (ref) => const JustAudioDurationProber(),
);

final personalAudioRepositoryProvider = Provider<PersonalAudioRepository>(
  (ref) => PersonalAudioRepository(
    platform: ref.watch(personalAudioPlatformProvider),
    durationProber: ref.watch(audioDurationProberProvider),
  ),
);

final personalAudioProvider =
    AsyncNotifierProvider<PersonalAudioNotifier, List<PersonalAudioEntry>>(
      PersonalAudioNotifier.new,
      retry: (_, _) => null,
    );

class PersonalAudioNotifier extends AsyncNotifier<List<PersonalAudioEntry>> {
  int _reloadGeneration = 0;

  String _localizedFallbackTitle() {
    for (final locale in ref.read(deviceLocalesProvider)) {
      if (AppLocalizations.delegate.isSupported(locale)) {
        return lookupAppLocalizations(locale).personalMeditation;
      }
    }
    return PersonalAudioRepository.defaultFallbackTitle;
  }

  @override
  Future<List<PersonalAudioEntry>> build() async {
    final generation = ++_reloadGeneration;
    final repo = ref.watch(personalAudioRepositoryProvider);
    final entries = await repo.loadEntries(
      fallbackTitle: _localizedFallbackTitle(),
    );
    if (!ref.mounted || generation != _reloadGeneration) {
      return state.value ?? entries;
    }
    return entries;
  }

  Future<void> _reload(PersonalAudioRepository repo) async {
    final generation = ++_reloadGeneration;
    final fallbackTitle = _localizedFallbackTitle();
    final next = await AsyncValue.guard(
      () => repo.loadEntries(fallbackTitle: fallbackTitle),
    );
    if (!ref.mounted || generation != _reloadGeneration) return;
    state = next;
  }

  Future<PersonalAudioEntry?> importTrack({
    required String fallbackTitle,
  }) async {
    final repo = ref.read(personalAudioRepositoryProvider);
    final imported = await repo.importTrack(fallbackTitle: fallbackTitle);
    if (imported != null) {
      await _reload(repo);
    }
    return imported;
  }

  Future<void> renameTrack(String id, String newTitle) async {
    final repo = ref.read(personalAudioRepositoryProvider);
    await repo.renameTrack(
      id,
      newTitle,
      fallbackTitle: _localizedFallbackTitle(),
    );
    await _reload(repo);
  }

  Future<void> deleteTrack(String id) async {
    final repo = ref.read(personalAudioRepositoryProvider);
    await repo.deleteTrack(
      id,
      fallbackTitle: _localizedFallbackTitle(),
    );
    await _reload(repo);
  }

  Future<void> refresh() async {
    final repo = ref.read(personalAudioRepositoryProvider);
    state = const AsyncLoading();
    await _reload(repo);
  }
}
