import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../constants/types/type_constants.dart';
import 'logger.dart';

/// Helper class to manage storage of completed track data in SharedPreferences
class CompletedTracksStorage {
  static const String completedTracksKey = 'completed_tracks_data';

  final SharedPreferences _prefs;

  CompletedTracksStorage(this._prefs);

  /// Creates a CompletedTracksStorage instance by obtaining SharedPreferences
  static Future<CompletedTracksStorage> create() async {
    final prefs = await SharedPreferences.getInstance();
    return CompletedTracksStorage(prefs);
  }

  /// Add a new completed track payload to storage
  Future<String> addCompletedTrack(Map<String, dynamic> payload) async {
    final encoded = jsonEncode(payload);
    final pending = getPendingTracks()..add(encoded);
    if (!await _prefs.setStringList(completedTracksKey, pending)) {
      throw StateError('Could not persist pending track completion');
    }
    final trackId = payload[TypeConstants.trackIdKey];
    AppLogger.d('STORAGE', 'Queued track completion: $trackId');
    return encoded;
  }

  /// Get all pending completed tracks
  List<String> getPendingTracks() {
    return _prefs.getStringList(completedTracksKey) ?? [];
  }

  /// Remove acknowledged tracks while retaining completions queued during a replay.
  Future<void> removePendingTracks(List<String> processed) async {
    if (processed.isEmpty) return;
    final pending = getPendingTracks();
    pending.removeWhere(processed.contains);
    await _prefs.setStringList(completedTracksKey, pending);
  }

  /// Returns whether there are any pending tracks
  bool hasPendingTracks() {
    final pendingTracks = _prefs.getStringList(completedTracksKey) ?? [];
    return pendingTracks.isNotEmpty;
  }

  /// Clear all pending tracks
  Future<void> clearPendingTracks() async {
    await _prefs.setStringList(completedTracksKey, []);
  }
}
