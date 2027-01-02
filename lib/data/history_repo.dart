import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../yt/models.dart';

/// What each profile listened to, one row per song. It never leaves the device.
class HistoryRepo {
  HistoryRepo(this.db);
  final Database db;

  static const keep = 500; // songs per profile

  /// Goes up after every change, so screens showing history know to reload.
  final ValueNotifier<int> revision = ValueNotifier(0);

  Future<void> record(int profileId, Track t, {DateTime? at}) async {
    final when = (at ?? DateTime.now()).millisecondsSinceEpoch;
    await db.transaction((txn) async {
      final plays = Sqflite.firstIntValue(await txn.rawQuery(
              'SELECT plays FROM play_history WHERE profile_id = ? AND video_id = ?', [profileId, t.id])) ??
          0;
      await txn.insert(
          'play_history',
          {
            'profile_id': profileId,
            'video_id': t.id,
            'title': t.title,
            'channel': t.channel,
            'duration': t.duration,
            'plays': plays + 1,
            'last_played': when,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.rawDelete('''
        DELETE FROM play_history WHERE profile_id = ? AND video_id NOT IN (
          SELECT video_id FROM play_history WHERE profile_id = ? ORDER BY last_played DESC LIMIT $keep)''', [profileId, profileId]);
    });
    revision.value++;
  }

  /// Newest first.
  Future<List<Track>> recent(int profileId, {int limit = keep}) async => (await db.query('play_history',
          where: 'profile_id = ?', whereArgs: [profileId], orderBy: 'last_played DESC', limit: limit))
      .map(_track)
      .toList();

  /// Favourites first: songs played often, where a play counts half as much after a month.
  Future<List<Track>> top(int profileId, {DateTime? now}) async {
    final today = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final rows = (await db.query('play_history', where: 'profile_id = ?', whereArgs: [profileId], orderBy: 'last_played DESC')).toList();
    double score(Map<String, Object?> r) {
      final days = max(0, today - (r['last_played'] as int)) / Duration.millisecondsPerDay;
      return (r['plays'] as int) * pow(0.5, days / 30).toDouble();
    }

    rows.sort((a, b) => score(b).compareTo(score(a)));
    return rows.map(_track).toList();
  }

  Future<void> clear(int profileId) async {
    await db.delete('play_history', where: 'profile_id = ?', whereArgs: [profileId]);
    revision.value++;
  }

  static Track _track(Map<String, Object?> r) => Track(
      id: r['video_id'] as String,
      title: r['title'] as String,
      channel: (r['channel'] as String?) ?? '',
      duration: r['duration'] as int?);
}
