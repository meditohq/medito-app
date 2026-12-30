import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/models/personal_audio/personal_audio_track.dart';
import 'package:medito/services/personal_audio/personal_audio_platform.dart';
import 'package:medito/services/personal_audio/personal_audio_repository.dart';

class _FakePlatform implements PersonalAudioPlatform {
  _FakePlatform(this.storageDir);

  final Directory storageDir;
  StagedPersonalAudioPick? Function(String targetBasePath)? onPick;

  @override
  Future<String> getStorageDirectory() async => storageDir.path;

  @override
  Future<StagedPersonalAudioPick?> pickAndStageAudio({
    required String targetBasePath,
    required Set<String> allowedExtensions,
    required int maxBytes,
  }) async {
    return onPick?.call(targetBasePath);
  }
}

class _FakeProber implements AudioDurationProber {
  Duration? result = const Duration(minutes: 10);
  Duration? Function(String filePath)? onProbe;

  @override
  Future<Duration?> probeDuration(String filePath) async =>
      onProbe != null ? onProbe!(filePath) : result;
}

void main() {
  late Directory tempDir;
  late _FakePlatform platform;
  late _FakeProber prober;
  var nextId = 0;
  var nowMs = 1700000000000;

  PersonalAudioRepository buildRepo() => PersonalAudioRepository(
    platform: platform,
    durationProber: prober,
    idGenerator: () => 'track_${++nextId}',
    clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('personal_audio_repo_');
    platform = _FakePlatform(tempDir);
    prober = _FakeProber();
    nextId = 0;
    nowMs = 1700000000000;
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('imports valid audio atomically, orders newest first, persists on reload', () async {
    platform.onPick = (targetBasePath) {
      final staged = File('$targetBasePath.part.mp3')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      return StagedPersonalAudioPick(
        stagedPath: staged.path,
        displayName: '01_Guided_Body-Scan.mp3',
        extension: 'mp3',
      );
    };

    final repo = buildRepo();
    prober.result = const Duration(minutes: 12);
    final first = await repo.importTrack();
    expect(first, isNotNull);
    expect(first!.track.title, '01 Guided Body Scan');
    expect(first.track.durationMs, 12 * 60 * 1000);
    expect(first.fileExists, isTrue);
    expect(File(first.filePath).existsSync(), isTrue);
    expect(File('${tempDir.path}/track_1.part.mp3').existsSync(), isFalse);

    nowMs += 60000;
    platform.onPick = (targetBasePath) {
      final staged = File('$targetBasePath.part.m4a')
        ..writeAsBytesSync(const [5, 6, 7, 8]);
      return StagedPersonalAudioPick(
        stagedPath: staged.path,
        displayName: 'Evening_Breathing.m4a',
        extension: 'm4a',
      );
    };
    prober.result = const Duration(minutes: 8);
    final second = await repo.importTrack();
    expect(second, isNotNull);

    // Reload from a brand new repository instance.
    final reloaded = await buildRepo().loadEntries();
    expect(reloaded.length, 2);
    expect(reloaded[0].track.title, 'Evening Breathing');
    expect(reloaded[1].track.title, '01 Guided Body Scan');
  });

  test('returns null on picker cancel without writing index or files', () async {
    platform.onPick = (_) => null;
    final repo = buildRepo();
    final imported = await repo.importTrack();
    expect(imported, isNull);
    expect(await repo.loadEntries(), isEmpty);
    expect(tempDir.listSync(), isEmpty);
  });

  test('rejects corrupt audio and removes staged .part file', () async {
    late String stagedPath;
    platform.onPick = (targetBasePath) {
      stagedPath = '$targetBasePath.part.mp3';
      File(stagedPath).writeAsBytesSync(const [9, 9, 9]);
      return StagedPersonalAudioPick(
        stagedPath: stagedPath,
        displayName: 'broken.mp3',
        extension: 'mp3',
      );
    };
    prober.result = null;

    final repo = buildRepo();
    await expectLater(
      repo.importTrack(),
      throwsA(
        isA<PersonalAudioException>().having(
          (e) => e.code,
          'code',
          PersonalAudioErrorCode.corruptAudio,
        ),
      ),
    );
    expect(File(stagedPath).existsSync(), isFalse);
    expect(await repo.loadEntries(), isEmpty);
  });

  test('rejects unsupported extension and cleans up staged file', () async {
    late String stagedPath;
    platform.onPick = (targetBasePath) {
      stagedPath = '$targetBasePath.part.ogg';
      File(stagedPath).writeAsBytesSync(const [1, 2, 3]);
      return StagedPersonalAudioPick(
        stagedPath: stagedPath,
        displayName: 'clip.ogg',
        extension: 'ogg',
      );
    };

    final repo = buildRepo();
    await expectLater(
      repo.importTrack(),
      throwsA(
        isA<PersonalAudioException>().having(
          (e) => e.code,
          'code',
          PersonalAudioErrorCode.unsupportedFormat,
        ),
      ),
    );
    expect(File(stagedPath).existsSync(), isFalse);
  });

  test('renames and deletes tracks cleanly', () async {
    platform.onPick = (targetBasePath) {
      final staged = File('$targetBasePath.part.wav')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      return StagedPersonalAudioPick(
        stagedPath: staged.path,
        displayName: 'raw_recording.wav',
        extension: 'wav',
      );
    };

    final repo = buildRepo();
    final imported = (await repo.importTrack())!;
    await repo.renameTrack(imported.track.id, 'Morning Grounding');

    final afterRename = await buildRepo().loadEntries();
    expect(afterRename.single.track.title, 'Morning Grounding');

    await expectLater(
      repo.renameTrack(imported.track.id, '   '),
      throwsA(
        isA<PersonalAudioException>().having(
          (e) => e.code,
          'code',
          PersonalAudioErrorCode.invalidTitle,
        ),
      ),
    );

    await repo.deleteTrack(imported.track.id);
    expect(File(imported.filePath).existsSync(), isFalse);
    expect(await buildRepo().loadEntries(), isEmpty);
  });

  test('detects missing audio files on disk and drops path-traversal entries', () async {
    final indexFile = File('${tempDir.path}/index.json');
    indexFile.writeAsStringSync(
      jsonEncode({
        'schemaVersion': 1,
        'tracks': [
          {
            'id': 'safe1',
            'title': 'Missing track',
            'fileName': 'safe1.mp3',
            'durationMs': 300000,
            'addedAtMs': 1700000000000,
          },
          {
            'id': 'evil1',
            'title': 'Traversal attempt',
            'fileName': '../../etc/passwd.mp3',
            'durationMs': 300000,
            'addedAtMs': 1700000000001,
          },
        ],
      }),
    );

    final entries = await buildRepo().loadEntries();
    expect(entries.length, 1);
    expect(entries.single.track.id, 'safe1');
    expect(entries.single.fileExists, isFalse);
  });

  test(
    'recovers corrupt index.json by setting it aside and rebuilding from saved audio files',
    () async {
      final savedFirst = File('${tempDir.path}/saved_1.mp3')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      final savedSecond = File('${tempDir.path}/saved_2.m4a')
        ..writeAsBytesSync(const [5, 6, 7, 8]);
      final unplayable = File('${tempDir.path}/corrupt_clip.wav')
        ..writeAsBytesSync(const [9, 9, 9]);
      final stalePart = File('${tempDir.path}/aborted.part.mp3')
        ..writeAsBytesSync(const [0, 1]);
      final indexFile = File('${tempDir.path}/index.json')
        ..writeAsStringSync('{not valid json');

      prober.onProbe = (path) {
        if (path.endsWith('saved_1.mp3')) return const Duration(minutes: 7);
        if (path.endsWith('saved_2.m4a')) return const Duration(minutes: 12);
        return null;
      };

      final repo = buildRepo();
      final recovered = await repo.loadEntries();
      expect(recovered.length, 2);
      expect(
        recovered.map((e) => e.track.fileName),
        unorderedEquals(['saved_1.mp3', 'saved_2.m4a']),
      );
      expect(
        recovered.map((e) => e.track.durationMs),
        unorderedEquals([7 * 60 * 1000, 12 * 60 * 1000]),
      );
      expect(
        recovered.every((e) => e.track.title == 'Personal meditation' && e.fileExists),
        isTrue,
      );

      // Corrupt index was quarantined and replaced with a valid rebuilt index.
      final quarantine = File('${tempDir.path}/index.json.corrupt');
      expect(quarantine.existsSync(), isTrue);
      expect(quarantine.readAsStringSync(), '{not valid json');
      expect(indexFile.existsSync(), isTrue);
      final rebuiltJson = jsonDecode(indexFile.readAsStringSync()) as Map;
      expect((rebuiltJson['tracks'] as List).length, 2);

      // Saved audio files are intact; unplayable & .part files did not break recovery.
      expect(savedFirst.existsSync(), isTrue);
      expect(savedSecond.existsSync(), isTrue);
      expect(unplayable.existsSync(), isTrue);
      expect(stalePart.existsSync(), isTrue);

      // Subsequent imports succeed cleanly on top of the recovered index.
      prober.onProbe = null;
      prober.result = const Duration(minutes: 5);
      platform.onPick = (targetBasePath) {
        final staged = File('$targetBasePath.part.mp3')
          ..writeAsBytesSync(const [1, 2, 3]);
        return StagedPersonalAudioPick(
          stagedPath: staged.path,
          displayName: 'fresh_session.mp3',
          extension: 'mp3',
        );
      };
      final imported = await repo.importTrack();
      expect(imported, isNotNull);
      expect(imported!.track.title, 'fresh session');
      expect((await buildRepo().loadEntries()).length, 3);
    },
  );

  test(
    'recovers invalid-UTF-8 or non-schema index.json during direct importTrack without losing saved audio',
    () async {
      File('${tempDir.path}/existing_1.mp3').writeAsBytesSync(const [1, 2, 3]);
      File('${tempDir.path}/index.json').writeAsBytesSync(const [0xff, 0xfe, 0xfd]);

      platform.onPick = (targetBasePath) {
        final staged = File('$targetBasePath.part.mp3')
          ..writeAsBytesSync(const [4, 5, 6]);
        return StagedPersonalAudioPick(
          stagedPath: staged.path,
          displayName: 'new_import.mp3',
          extension: 'mp3',
        );
      };

      final repo = buildRepo();
      final imported = await repo.importTrack();
      expect(imported, isNotNull);
      expect(imported!.track.title, 'new import');

      final entries = await buildRepo().loadEntries();
      expect(entries.length, 2);
      expect(
        entries.map((e) => e.track.fileName),
        unorderedEquals(['existing_1.mp3', imported.track.fileName]),
      );
      expect(File('${tempDir.path}/index.json.corrupt').existsSync(), isTrue);
    },
  );

  test(
    'recovers index.json with wrong root shape (e.g. non-list tracks) safely',
    () async {
      File('${tempDir.path}/existing_2.wav').writeAsBytesSync(const [7, 8, 9]);
      File('${tempDir.path}/index.json').writeAsStringSync('{"tracks": "oops"}');

      final entries = await buildRepo().loadEntries();
      expect(entries.length, 1);
      expect(entries.single.track.fileName, 'existing_2.wav');
      expect(File('${tempDir.path}/index.json.corrupt').existsSync(), isTrue);
    },
  );

  test('rejects staged path outside private directory without touching it', () async {
    final outside = File('${tempDir.parent.path}/outside_probe_test.mp3')
      ..writeAsBytesSync(const [1, 2, 3]);
    addTearDown(() {
      if (outside.existsSync()) outside.deleteSync();
    });

    platform.onPick = (_) => StagedPersonalAudioPick(
      stagedPath: outside.path,
      displayName: 'escape.mp3',
      extension: 'mp3',
    );

    final repo = buildRepo();
    await expectLater(
      repo.importTrack(),
      throwsA(
        isA<PersonalAudioException>().having(
          (e) => e.code,
          'code',
          PersonalAudioErrorCode.copyFailed,
        ),
      ),
    );
    expect(outside.existsSync(), isTrue);
  });
}
