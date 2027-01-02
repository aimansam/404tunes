import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tunes404/app_state.dart';
import 'package:tunes404/data/db.dart';
import 'package:tunes404/data/history_repo.dart';
import 'package:tunes404/data/kv_repo.dart';
import 'package:tunes404/data/playlists_repo.dart';
import 'package:tunes404/data/profiles_repo.dart';
import 'package:tunes404/player/cache_manager.dart';
import 'package:tunes404/player/player_controller.dart';
import 'package:tunes404/player/queue_model.dart';
import 'package:tunes404/player/suggestions.dart';
import 'package:tunes404/settings.dart';
import 'package:tunes404/ui/shell.dart';
import 'package:tunes404/yt/models.dart';

import 'autoplay_test.dart' show FakePlayer, FakeYt, settle, t;

void main() {
  late Database db;
  setUp(() async => db = await openMemoryDb());
  tearDown(() => db.close());

  test('a database from an older version gains the history and keeps everything else', () async {
    final dir = Directory.systemTemp.createTempSync('tunes_db');
    final path = p.join(dir.path, 'old.db');
    final old = await openAppDb(path: path);
    final id = (await ProfilesRepo(old).createFirstAdmin('Ann')).id;
    final pl = await PlaylistsRepo(old).create(id, 'Kept');
    await PlaylistsRepo(old).addTracks(id, pl, [t('a')]);
    await old.execute('DROP TABLE play_history'); // as version 1 was
    await old.setVersion(1);
    await old.close();
    final now = await openAppDb(path: path);
    expect((await PlaylistsRepo(now).list(id)).single.count, 1);
    await HistoryRepo(now).record(id, t('a'));
    expect(await HistoryRepo(now).recent(id), hasLength(1));
    await now.close();
    dir.deleteSync(recursive: true);
  });

  test('history: per profile, favourites fade with time, limited, and clearable', () async {
    final profiles = ProfilesRepo(db);
    final ann = (await profiles.createFirstAdmin('Ann')).id, bob = (await profiles.create('Bob')).id;
    final h = HistoryRepo(db);
    final now = DateTime(2027, 6, 1);
    DateTime ago(int days) => now.subtract(Duration(days: days));
    for (var i = 0; i < 6; i++) {
      await h.record(ann, t('old'), at: ago(120)); // 6 plays, but long ago
    }
    await h.record(ann, t('fav'), at: ago(3));
    await h.record(ann, t('fav'), at: ago(2));
    await h.record(ann, t('new'), at: ago(1));
    await h.record(bob, t('bobs'), at: now);
    expect((await h.top(ann, now: now)).map((e) => e.title), ['fav', 'new', 'old']);
    expect((await h.recent(ann)).map((e) => e.title), ['new', 'fav', 'old']);
    await h.clear(ann);
    expect(await h.recent(ann), isEmpty);
    expect(await h.recent(bob), hasLength(1));
    await db.transaction((txn) async {
      for (var i = 0; i < HistoryRepo.keep; i++) {
        await txn.insert('play_history',
            {'profile_id': ann, 'video_id': 'v$i', 'title': 'v$i', 'channel': '', 'plays': 1, 'last_played': i});
      }
    });
    await h.record(ann, t('latest'));
    final kept = await h.recent(ann, limit: 9999);
    expect(kept, hasLength(HistoryRepo.keep));
    expect(kept.first.title, 'latest');
    expect(kept.any((e) => e.title == 'v0'), isFalse);
    await profiles.delete(bob, actingAdminId: ann);
    expect(await h.recent(bob), isEmpty);
  });

  test('mixes: no song twice, different artists first', () {
    Track s(String title, String artist) => Track(id: title, title: title, channel: artist);
    final seeds = pickSeeds([s('One', 'A'), s('One (Live)', 'B'), s('Two', 'A'), s('Three', 'C'), s('Four', 'a')], limit: 3);
    expect(seeds.map((e) => e.title), ['One', 'Three', 'Two']);
    expect(shortTitle(s('ROSÉ - toxic till the end (OFFICIAL MUSIC VIDEO)', '')), 'ROSÉ - toxic till the end');
    expect(shortTitle(s('(G)', '')), '(G)');
  });

  group('app', () {
    late FakeYt yt;
    late FakePlayer audio;
    late PlayerController c;
    late AppState app;
    late CacheManager cache;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final settings = await AppSettings.load();
      yt = FakeYt();
      audio = FakePlayer();
      cache = CacheManager(Directory('/nonexistent/tunes'), yt);
      c = PlayerController(yt: yt, cache: cache, settings: settings, kv: KvRepo(db), player: audio);
      app = AppState(profiles: ProfilesRepo(db), playlists: PlaylistsRepo(db), player: c, settings: settings, yt: yt);
      await app.createAdmin('Ann');
    });
    tearDown(() => c.dispose());

    test('a song counts after 30 seconds, once per play; skipped songs do not', () async {
      Future<List<String>> heard() async => (await app.history.recent(app.me!.id)).map((e) => e.title).toList();
      Future<void> at(int s) async {
        audio.positions.add(Duration(seconds: s));
        await settle();
      }

      await c.playTracks([t('a'), t('b'), t('short', duration: 20)]);
      await at(29);
      expect(await heard(), isEmpty);
      await c.next();
      await at(30);
      await at(31);
      expect(await heard(), ['b']);
      expect((await db.query('play_history')).single['plays'], 1);
      c.queue.repeat = Repeat.one;
      audio.states.add(ProcessingState.completed);
      await settle();
      await at(40);
      expect((await db.query('play_history')).single['plays'], 2);
      c.queue.repeat = Repeat.off;
      await c.next();
      await at(10); // half of a 20 second song
      expect(await heard(), ['short', 'b']);
    });

    Future<void> show(WidgetTester tester, {Size size = const Size(320, 1600)}) async {
      // Cover art that is already loaded, so that no test touches the network.
      final art = (await tester.runAsync(() => createTestImage(width: 2, height: 2)))!;
      final songs = [
        for (final n in ['one', 'two', 'three', 'four', 'five', 'six', 'liked', 'secret']) t(n),
        for (var n = 1; n < 12; n++) for (var i = 0; i < 30; i++) t('m${n}x$i'),
      ];
      imageCache.maximumSize = 2000;
      for (final s in songs) {
        imageCache.putIfAbsent(CachedNetworkImageProvider(s.thumbUrl),
            () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: art.clone()))));
      }
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Shell(app: app, cache: cache)));
    }

    // The database answers in real time, so let it.
    Future<void> wait(WidgetTester tester) async {
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      await wait(tester);
    }

    testWidgets('new user: a hint, and YouTube is not asked anything', (tester) async {
      await show(tester);
      await wait(tester);
      await tester.tap(find.text('For you'));
      await wait(tester);
      expect(find.textContaining('Nothing here yet'), findsOneWidget);
      expect(yt.mixCalls, isEmpty);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('only opening the tab searches; then mixes, history and suggestions; refresh brings others', (tester) async {
      await tester.runAsync(() async {
        for (final n in ['one', 'two', 'three', 'four', 'five', 'six']) {
          await app.history.record(app.me!.id, Track(id: n.padRight(11, '_'), title: n, channel: n, duration: 200));
        }
      });
      await show(tester, size: const Size(320, 4000));
      await wait(tester);
      expect(yt.mixCalls, isEmpty);
      await tester.tap(find.text('For you'));
      await wait(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('one mix'), findsOneWidget);
      expect(find.text('Show all'), findsNWidgets(2));
      expect(tester.getTopLeft(find.text('Suggested songs')).dy, lessThan(tester.getTopLeft(find.text('Recently played')).dy));
      expect(yt.mixCalls, hasLength(3));
      expect(find.text('m1x0'), findsOneWidget);
      expect(find.text('m3x9'), findsNothing);
      await tester.tap(find.text('Show all').first);
      await wait(tester);
      expect(find.text('m3x9'), findsOneWidget);
      await tester.tap(find.byTooltip('Other songs'));
      await wait(tester);
      expect(find.text('m1x0'), findsNothing);
      expect(find.text('m4x0'), findsOneWidget);
      // leaving and coming back keeps the list
      await tester.tap(find.text('Search'));
      await wait(tester);
      await tester.tap(find.text('For you'));
      await wait(tester);
      expect(yt.mixCalls, hasLength(6));
      // a mix is a radio
      await tester.tap(find.text('one mix'));
      await wait(tester);
      expect(c.queue.radio, isTrue);
      expect(c.current!.title, 'one');
      await close(tester);
    });

    testWidgets('playlists are used while there is no history; offline shows a retry', (tester) async {
      yt.offline = true;
      await tester.runAsync(() async {
        final id = await app.playlists.create(app.me!.id, 'Mine');
        await app.playlists.addTracks(app.me!.id, id, [t('liked')]);
      });
      await show(tester);
      await tester.tap(find.text('For you'));
      await wait(tester);
      expect(find.text('liked mix'), findsOneWidget);
      expect(find.text('Recently played'), findsNothing);
      expect(find.text('offline'), findsOneWidget);
      yt.offline = false;
      await tester.tap(find.text('Try again'));
      await wait(tester);
      expect(find.text('m2x0'), findsOneWidget);
      await close(tester);
    });

    testWidgets('clearing the history asks first', (tester) async {
      await tester.runAsync(() => app.history.record(app.me!.id, t('secret')));
      await show(tester);
      await tester.tap(find.text('For you'));
      await wait(tester);
      await tester.tap(find.byTooltip('History options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear play history'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      await wait(tester);
      expect(find.textContaining('Nothing here yet'), findsOneWidget);
      await close(tester);
    });
  });
}
