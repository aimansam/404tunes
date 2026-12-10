import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

class Profile {
  const Profile({required this.id, required this.name, required this.isAdmin});
  final int id;
  final String name;
  final bool isAdmin;
}

class ProfileException implements Exception {
  ProfileException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Local profiles. They separate people's playlists and queues on one device; there is no sign-in secret.
///
/// Older versions protected each profile with a PIN. The `salt`, `hash` and `iterations` columns are still in
/// the table (SQLite can't drop a NOT NULL column without rebuilding the table, which would cascade-delete
/// every playlist) but are no longer used: new profiles get a zero byte and old values are ignored.
class ProfilesRepo {
  ProfilesRepo(this.db);

  final Database db;

  Profile _from(Map<String, Object?> r) => Profile(
      id: r['id'] as int,
      name: r['name'] as String,
      isAdmin: (r['is_admin'] as int) == 1);

  Future<int> count() async => Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM profiles')) ??
      0;

  Future<bool> needsSetup() async => (await count()) == 0;

  Future<List<Profile>> list() async => (await db.query('profiles',
          orderBy: 'is_admin DESC, name COLLATE NOCASE'))
      .map(_from)
      .toList();

  Future<Profile?> byId(int id) async {
    final r = await db.query('profiles', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : _from(r.first);
  }

  void _checkName(String name) {
    if (name.trim().isEmpty) throw ProfileException('Enter a name');
  }

  Future<Profile> create(String name, {bool isAdmin = false}) async {
    name = name.trim();
    _checkName(name);
    try {
      final id = await db.insert('profiles', {
        'name': name,
        'salt': Uint8List(1), // unused, see the class comment
        'hash': Uint8List(1),
        'iterations': 0,
        'is_admin': isAdmin ? 1 : 0,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
      return Profile(id: id, name: name, isAdmin: isAdmin);
    } on DatabaseException catch (e) {
      if (e.isUniqueConstraintError()) {
        throw ProfileException('A profile named "$name" already exists');
      }
      rethrow;
    }
  }

  /// The very first profile on a fresh install is the admin. Refused once any profile exists.
  Future<Profile> createFirstAdmin(String name) async {
    if (!await needsSetup()) throw ProfileException('Setup is already done');
    return create(name, isAdmin: true);
  }

  Future<void> rename(int id, String name) async {
    name = name.trim();
    _checkName(name);
    try {
      await db.update('profiles', {'name': name}, where: 'id = ?', whereArgs: [id]);
    } on DatabaseException catch (e) {
      if (e.isUniqueConstraintError()) {
        throw ProfileException('A profile named "$name" already exists');
      }
      rethrow;
    }
  }

  /// Admin removes a profile and, through cascades, its playlists and saved queue.
  /// The acting admin cannot delete themselves and the last admin can never be removed.
  Future<void> delete(int id, {required int actingAdminId}) async {
    final actor = await byId(actingAdminId);
    if (actor == null || !actor.isAdmin) {
      throw ProfileException('Only an admin can delete profiles');
    }
    if (id == actingAdminId) {
      throw ProfileException("You can't delete your own profile");
    }
    final target = await byId(id);
    if (target == null) return;
    if (target.isAdmin) {
      final admins = Sqflite.firstIntValue(await db
              .rawQuery('SELECT COUNT(*) FROM profiles WHERE is_admin = 1')) ??
          0;
      if (admins <= 1) throw ProfileException('At least one admin must remain');
    }
    await db.delete('profiles', where: 'id = ?', whereArgs: [id]);
  }
}
