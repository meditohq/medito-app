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

  @override
  Future<Duration?> probeDuration(String filePath) async => result;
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

  test('aborts mutations without overwriting an unreadable or corrupt index', () async {
    final indexFile = File('${tempDir.path}/index.json')
      ..writeAsStringSync('{not valid json');

    platform.onPick = (targetBasePath) {
      final staged = File('$targetBasePath.part.mp3')
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      return StagedPersonalAudioPick(
        stagedPath: staged.path,
        displayName: 'session.mp3',
        extension: 'mp3',
      );
    };

    final repo = buildRepo();
    await expectLater(
      repo.importTrack(),
      throwsA(
        isA<PersonalAudioException>().having(
          (e) => e.code,
          'code',
          PersonalAudioErrorCode.storageUnavailable,
        ),
      ),
    );
    expect(indexFile.readAsStringSync(), '{not valid json');
    expect(File('${tempDir.path}/track_1.mp3').existsSync(), isFalse);
  });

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
