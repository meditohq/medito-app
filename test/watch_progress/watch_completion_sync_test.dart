import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:medito/constants/strings/shared_preference_constants.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/providers/shared_preference/shared_preference_provider.dart';
import 'package:medito/providers/stats_provider.dart';
import 'package:medito/services/watch_sync_service.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:mockito/mockito.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../stats_manager_test.mocks.dart';

class _LocalStats extends StatsNotifier {
  @override
  Future<LocalAllStats> build() => ref.read(statsManagerProvider).localAllStats;
}

class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();
  bool failWrites = true;
  bool failHealthWrites = false;
  @override
  Future<bool> setValue(String type, String key, Object value) {
    if (failWrites &&
        key.endsWith(SharedPreferenceConstants.localAllStatsKey)) {
      return Future.value(false);
    }
    if (failHealthWrites &&
        key.endsWith(WatchCompletionSync.healthPendingKey)) {
      return Future.value(false);
    }
    return super.setValue(type, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('medito.app/watch');
  late ProviderContainer container;
  late StatsManager manager;
  late MockStatsService service;
  late List<Map<String, Object>> pending;
  late SharedPreferences prefs;
  bool failAck = false;
  bool healthAvailable = true;
  final healthWrites = <Map<String, dynamic>>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      SharedPreferenceConstants.isLoggedIn: true,
      SharedPreferenceConstants.userId: 'account',
      'healthAuthRequested': true,
    });
    prefs = await SharedPreferences.getInstance();
    manager = StatsManager()..resetForTesting();
    service = MockStatsService();
    await manager.initializeForTesting(statsService: service);
    manager.setStatsForTesting(LocalAllStats.empty());
    failAck = false;
    healthAvailable = true;
    healthWrites.clear();
    pending = [
      {
        'trackId': 'watch-track',
        'timestamp': DateTime(2026, 9, 30, 12).millisecondsSinceEpoch,
        'duration': 600000,
        'accountId': 'account',
      },
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'takePendingSessions') return pending.toList();
          if (call.method == 'acknowledgeSessions') {
            final keys = (call.arguments as Map)['keys'] as List;
            bool matches(Map<String, Object> session) =>
                keys.contains('${session['trackId']}|${session['timestamp']}');
            // The acknowledgement must follow the durable local stats save.
            final hasLocalSession = pending.where(matches).any(
              (row) => row['accountId'] == 'account',
            );
            if (hasLocalSession) {
              expect(
                prefs.getString(SharedPreferenceConstants.localAllStatsKey),
                isNotNull,
              );
            }
            if (failAck) throw PlatformException(code: 'ack_failed');
            pending.removeWhere(matches);
            return true;
          }
          throw StateError('Unexpected method ${call.method}');
        });
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        statsManagerProvider.overrideWithValue(manager),
        statsProvider.overrideWith(_LocalStats.new),
        watchHealthWriterProvider.overrideWithValue((payload) async {
          healthWrites.add(Map.of(payload));
          return healthAvailable;
        }),
      ],
    );
  });

  tearDown(() async {
    // Let best-effort upload/widget callbacks settle before resetting singletons.
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    manager.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('records without HomeView and acknowledges after saving', () async {
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(pending, isEmpty);
    expect(manager.currentStats!.totalTracksCompleted, 1);
  });

  test('Health export retains Watch session details across retries', () async {
    pending.single.addAll({'title': 'Body Scan', 'fileId': 'watch-file'});
    healthAvailable = false;
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(pending, isEmpty);
    final saved = prefs.getStringList(WatchCompletionSync.healthPendingKey)!;
    expect(saved, hasLength(1));

    // Retry after reconstructing the sync service from the durable queue.
    healthWrites.clear();
    healthAvailable = true;
    container.invalidate(watchCompletionSyncProvider);
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(healthWrites.single, containsPair('trackId', 'watch-track'));
    expect(healthWrites.single, containsPair('fileId', 'watch-file'));
    expect(healthWrites.single, containsPair('title', 'Body Scan'));
    expect(prefs.getStringList(WatchCompletionSync.healthPendingKey), isEmpty);
  });

  test(
    'failed acknowledgement retains queue; retry does not double count',
    () async {
      final sync = container.read(watchCompletionSyncProvider);
      failAck = true;
      await sync.drainPendingSessions();
      expect(pending, hasLength(1));
      expect(manager.currentStats!.totalTracksCompleted, 1);
      failAck = false;
      await sync.drainPendingSessions();
      expect(pending, isEmpty);
      expect(manager.currentStats!.totalTracksCompleted, 1);
      expect(manager.currentStats!.totalTimeListened, 600000);
    },
  );

  test(
    'acknowledged Watch sessions retry a failed batch upload after restart',
    () async {
      pending.add({...pending.single, 'trackId': 'watch-track-2'});
      when(service.postStats(any, requireUpload: true))
          .thenThrow(Exception('offline'));
      await container.read(watchCompletionSyncProvider).drainPendingSessions();
      expect(pending, isEmpty);
      expect(manager.currentStats!.totalTracksCompleted, 2);
      verify(service.postStats(any, requireUpload: true)).called(1);

      await Future<void>.delayed(Duration.zero);
      await prefs.reload();
      manager.resetForTesting();
      await manager.initializeForTesting(statsService: service);
      await manager.setLastSyncedAtForTesting(DateTime.now());
      when(service.fetchAllStats(requireServer: true))
          .thenAnswer((_) async => LocalAllStats.empty());
      when(service.postStats(any, requireUpload: true))
          .thenAnswer((_) async {});

      await manager.sync();

      final uploaded =
          verify(service.postStats(captureAny, requireUpload: true))
                  .captured
                  .single
              as LocalAllStats;
      expect(
        uploaded.audioCompleted!.map((session) => session.id),
        unorderedEquals(['watch-track', 'watch-track-2']),
      );
      expect(uploaded.totalTimeListened, 1200000);
    },
  );

  test(
    'failed local save retains queue and rolls back; retry records once',
    () async {
      final store = _FailingStore();
      SharedPreferencesStorePlatform.instance = store;
      final sync = container.read(watchCompletionSyncProvider);
      await sync.drainPendingSessions();
      expect(pending, hasLength(1));
      expect(manager.currentStats!.totalTracksCompleted, 0);
      expect(manager.currentStats!.tracksChecked, isEmpty);
      store.failWrites = false;
      await sync.drainPendingSessions();
      expect(pending, isEmpty);
      expect(manager.currentStats!.totalTracksCompleted, 1);
      expect(manager.currentStats!.totalTimeListened, 600000);
    },
  );

  test(
    'failed Health write survives restart and retries without new sessions',
    () async {
      healthAvailable = false;
      await container.read(watchCompletionSyncProvider).drainPendingSessions();
      expect(pending, isEmpty);
      expect(
        prefs.getStringList(WatchCompletionSync.healthPendingKey),
        hasLength(1),
      );
      expect(healthWrites, hasLength(1));

      // Recreate the service after native delivery has already been acknowledged.
      final sync = WatchCompletionSync(
        container.read(Provider<Ref>((ref) => ref)),
        prefs,
      );
      healthAvailable = true;
      await sync.drainPendingSessions();
      expect(healthWrites, hasLength(2));
      expect(healthWrites.last['duration'], 600000);
      expect(
        prefs.getStringList(WatchCompletionSync.healthPendingKey),
        isEmpty,
      );
      expect(manager.currentStats!.totalTracksCompleted, 1);
      await sync.drainPendingSessions();
      expect(healthWrites, hasLength(2));
      sync.dispose();
    },
  );

  test('interruption before acknowledgement retains Health retry', () async {
    // A later stats refresh failure used to lose the Health write. Persisting
    // before acknowledgement also covers process death at that boundary.
    failAck = true;
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(
      prefs.getStringList(WatchCompletionSync.healthPendingKey),
      hasLength(1),
    );
    expect(healthWrites, isEmpty);
    failAck = false;
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(healthWrites, hasLength(1));
    expect(prefs.getStringList(WatchCompletionSync.healthPendingKey), isEmpty);
    expect(manager.currentStats!.totalTracksCompleted, 1);
  });

  test('failed Health queue persistence prevents acknowledgement', () async {
    final store = _FailingStore()..failWrites = false;
    // Seed the replacement platform store so reload reflects the signed-in app.
    for (final key in prefs.getKeys()) {
      final value = prefs.get(key)!;
      await store.setValue(
        value is bool ? 'Bool' : 'String',
        'flutter.$key',
        value,
      );
    }
    store.failHealthWrites = true;
    SharedPreferencesStorePlatform.instance = store;
    final sync = container.read(watchCompletionSyncProvider);
    await sync.drainPendingSessions();
    expect(pending, hasLength(1));
    expect(healthWrites, isEmpty);
    expect(prefs.getStringList(WatchCompletionSync.healthPendingKey), isNull);
    store.failHealthWrites = false;
    await sync.drainPendingSessions();
    expect(pending, isEmpty);
    expect(healthWrites, hasLength(1));
    expect(manager.currentStats!.totalTracksCompleted, 1);
  });

  test('pending Health writes wait for their account', () async {
    healthAvailable = false;
    final sync = container.read(watchCompletionSyncProvider);
    await sync.drainPendingSessions();
    await prefs.setString(SharedPreferenceConstants.userId, 'other-account');
    healthAvailable = true;
    await sync.drainPendingSessions();
    expect(healthWrites, hasLength(1));
    expect(
      prefs.getStringList(WatchCompletionSync.healthPendingKey),
      hasLength(1),
    );
    await prefs.setString(SharedPreferenceConstants.userId, 'account');
    await sync.drainPendingSessions();
    expect(healthWrites, hasLength(2));
    expect(prefs.getStringList(WatchCompletionSync.healthPendingKey), isEmpty);
  });

  test('signed-out app leaves sessions queued', () async {
    await prefs.setBool(SharedPreferenceConstants.isLoggedIn, false);
    await container.read(watchCompletionSyncProvider).drainPendingSessions();
    expect(pending, hasLength(1));
    expect(manager.currentStats!.totalTracksCompleted, 0);
  });

  test(
    'completion from another account does not alter this account stats',
    () async {
      pending.single['accountId'] = 'old-account';
      await container.read(watchCompletionSyncProvider).drainPendingSessions();
      expect(pending, isEmpty);
      expect(manager.currentStats!.totalTracksCompleted, 0);
    },
  );
}
