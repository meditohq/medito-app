import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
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
    );

class PersonalAudioNotifier extends AsyncNotifier<List<PersonalAudioEntry>> {
  int _reloadGeneration = 0;

  @override
  Future<List<PersonalAudioEntry>> build() =>
      ref.watch(personalAudioRepositoryProvider).loadEntries();

  Future<void> _reload(PersonalAudioRepository repo) async {
    final generation = ++_reloadGeneration;
    final entries = await repo.loadEntries();
    if (generation == _reloadGeneration) {
      state = AsyncData(entries);
    }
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
    await repo.renameTrack(id, newTitle);
    await _reload(repo);
  }

  Future<void> deleteTrack(String id) async {
    final repo = ref.read(personalAudioRepositoryProvider);
    await repo.deleteTrack(id);
    await _reload(repo);
  }

  Future<void> refresh() async {
    final repo = ref.read(personalAudioRepositoryProvider);
    await _reload(repo);
  }
}
