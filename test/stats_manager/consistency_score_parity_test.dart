// Runs the shared fixture in test/fixtures/consistency_score_fixtures.json
// against the Dart implementation (the source of truth). The same fixture is
// consumed by the Kotlin unit test
// (android/app/src/test/kotlin/.../ConsistencyScoreCalculatorParityTest.kt)
// that exercises the on-device widget port — keeping both in this one file
// makes drift between the two implementations show up as a CI failure
// instead of relying on the sync-reminder comments alone.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medito/models/local_all_stats.dart';
import 'package:medito/models/local_audio_completed.dart';
import 'package:medito/utils/stats_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late StatsManager statsManager;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    statsManager = StatsManager();
    await statsManager.initializeForTesting();
  });

  tearDown(() {
    statsManager.resetForTesting();
  });

  final fixtureFile = File('test/fixtures/consistency_score_fixtures.json');
  final fixture =
      jsonDecode(fixtureFile.readAsStringSync()) as Map<String, dynamic>;
  final referenceDate = DateTime.parse(fixture['referenceDate'] as String);
  final cases = fixture['cases'] as List<dynamic>;

  int percentFor(Map<String, dynamic> testCase, DateTime today) {
    statsManager.setCurrentDateForTesting(today);

    int timestampFor(int offset) => DateTime(
      today.year,
      today.month,
      today.day + offset,
      today.hour,
    ).millisecondsSinceEpoch;

    final audioOffsets = (testCase['audioOffsetDays'] as List<dynamic>)
        .cast<int>();
    final freezeOffsets = (testCase['freezeOffsetDays'] as List<dynamic>)
        .cast<int>();

    final stats = LocalAllStats.empty().copyWith(
      audioCompleted: audioOffsets
          .map(
            (offset) => LocalAudioCompleted(
              id: 'audio-$offset',
              timestamp: timestampFor(offset),
            ),
          )
          .toList(),
      freezeUsageDates: freezeOffsets.map(timestampFor).toList(),
    );

    final score = statsManager.calculateConsistencyScore(stats);
    return (score * 100).round().clamp(0, 100);
  }

  group('Consistency score parity fixture', () {
    for (final rawCase in cases) {
      final testCase = rawCase as Map<String, dynamic>;
      final name = testCase['name'] as String;
      final expectedPercent = testCase['expectedPercent'] as int;

      test(name, () {
        expect(
          percentFor(testCase, referenceDate),
          expectedPercent,
          reason: 'fixture case "$name" expected $expectedPercent%',
        );
      });
    }
  });

  // The score depends on which calendar days had a session, not on the time of
  // year, so the fixture has to hold on any date. On a host timezone with DST
  // some of these histories contain a 23h or a 25h day.
  group('Consistency score parity fixture through the year', () {
    for (var month = 1; month <= 12; month++) {
      final today = DateTime(2026, month, 15, 12);

      test('today is ${today.toIso8601String().substring(0, 10)}', () {
        for (final rawCase in cases) {
          final testCase = rawCase as Map<String, dynamic>;

          expect(
            percentFor(testCase, today),
            testCase['expectedPercent'],
            reason: 'fixture case "${testCase['name']}"',
          );
        }
      });
    }
  });
}
