import 'package:flutter/foundation.dart';

import 'data/history_repo.dart';
import 'data/playlists_repo.dart';
import 'data/profiles_repo.dart';
import 'player/player_controller.dart';
import 'presence/presence_service.dart';
import 'settings.dart';
import 'update/update_controller.dart';
import 'yt/yt_service.dart';

enum Stage { loading, setupAdmin, pickProfile, ready }

/// Everything the UI needs, wired together once in main(). Tracks who is signed in.
class AppState extends ChangeNotifier {
  AppState({
    required this.profiles,
    required this.playlists,
    required this.player,
    required this.settings,
    required this.yt,
    this.presence,
    this.updates,
  }) : history = HistoryRepo(profiles.db) {
    player.onListened = history.record;
  }

  final ProfilesRepo profiles;
  final PlaylistsRepo playlists;
  final HistoryRepo history;
  final PlayerController player;
  final AppSettings settings;
  final YtService yt;

  /// Discord Rich Presence; only on desktop.
  final PresenceService? presence;

  /// App updates; null in tests.
  final UpdateController? updates;

  Stage stage = Stage.loading;
  Profile? me;
  List<Profile> allProfiles = const [];

  Future<void> start() async {
    yt.cookiesPath = settings.cookiesPath;
    await _refresh();
  }

  Future<void> _refresh() async {
    allProfiles = await profiles.list();
    if (allProfiles.isEmpty) {
      stage = Stage.setupAdmin;
    } else if (me == null) {
      stage = Stage.pickProfile;
    } else {
      stage = Stage.ready;
    }
    notifyListeners();
  }

  Future<void> createAdmin(String name) async {
    final p = await profiles.createFirstAdmin(name);
    await signIn(p);
  }

  Future<void> signIn(Profile p) async {
    me = p;
    await settings.setLastProfileId(p.id);
    await player.attachProfile(p.id);
    await _refresh();
  }

  Future<void> logout() async {
    me = null;
    await player.attachProfile(null);
    await _refresh();
  }

  // ---- admin ----
  Future<void> addProfile(String name) async {
    await profiles.create(name);
    await _refresh();
  }

  Future<void> deleteProfile(Profile p) async {
    await profiles.delete(p.id, actingAdminId: me!.id);
    await _refresh();
  }

  Future<void> renameProfile(Profile p, String name) async {
    await profiles.rename(p.id, name);
    if (me?.id == p.id) me = await profiles.byId(p.id);
    await _refresh();
  }
}
