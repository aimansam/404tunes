import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tunes404/app_state.dart';
import 'package:tunes404/data/db.dart';
import 'package:tunes404/data/kv_repo.dart';
import 'package:tunes404/data/playlists_repo.dart';
import 'package:tunes404/data/profiles_repo.dart';
import 'package:tunes404/player/cache_manager.dart';
import 'package:tunes404/player/player_controller.dart';
import 'package:tunes404/player/queue_model.dart';
import 'package:tunes404/player/suggestions.dart';
import 'package:tunes404/settings.dart';
import 'package:tunes404/ui/queue_page.dart';
import 'package:tunes404/yt/models.dart';
import 'package:tunes404/yt/yt_service.dart';

Track t(String n, {int duration = 200}) => Track(id: n.padRight(11, '_'), title: n, channel: 'ch', duration: duration);

class FakeYt implements YtService {
  final mixCalls = <String>[];
  Map<String, List<Track>>? only; // fixed answers; otherwise every song leads to 30 new ones
  bool offline = false;
  Completer<void>? hold;

  @override
  Future<List<Track>> mix(String id) async {
    mixCalls.add(id);
    final n = mixCalls.length;
    if (hold != null) await hold!.future;
    if (offline) throw YtException('offline');
    if (only != null) return only![id] ?? const [];
    return [for (var i = 0; i < 30; i++) t('m${n}x$i')];
  }

  @override
  Future<String> version() async => '2027.01.01';

  @override
  Future<ResolvedStream> resolve(String id, {bool fresh = false}) async => ResolvedStream(
      track: t(id), url: 'https://example.com/$id', headers: const {}, expiresAt: DateTime(2100), availableAt: null);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakePlayer implements AudioPlayer {
  final states = StreamController<ProcessingState>.broadcast();
  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration? duration;
  @override
  Stream<ProcessingState> get processingStateStream => states.stream;
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> stop() async => playing = false;
  @override
  Future<void> seek(Duration? p, {int? index}) async {}
  @override
  Future<void> setVolume(double v) async {}
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation i) =>
      i.memberName == #setAudioSource ? Future<Duration?>.value() : super.noSuchMethod(i);
}

Future<void> settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  group('choosing suggestions', () {
    test('other uploads of the same song count as one', () {
      Track n(String id, String title) => Track(id: id, title: title, duration: 200);
      final a = n('a', 'ROSÉ - toxic till the end (OFFICIAL MUSIC VIDEO)');
      expect(songKey(a), songKey(n('b', 'ROSÉ – Toxic Till The End [Lyrics]')));
      expect(songKey(n('c', 'X - Y ft. Z')), songKey(n('d', 'X - Y')));
      expect(songKey(n('e', '아이유')), isNot(songKey(n('f', '블랙핑크'))));
      expect(songKey(n('g', '(???)')), 'g');
      final out = pickSuggestions([a, n('b', 'ROSÉ - toxic till the end (Lyrics)'), n('h', 'New'), n('i', 'New (Live)')],
          known: const [], seed: a);
      expect(out.map((e) => e.id), ['h']);
    });

    test('skips hour-long uploads unless the seed is long too, and keeps to the limit', () {
      final mix = [t('long', duration: 3600), for (var i = 0; i < 9; i++) t('s$i')];
      expect(pickSuggestions(mix, known: const [], seed: t('x'), limit: 4).map((e) => e.title), ['s0', 's1', 's2', 's3']);
      expect(pickSuggestions(mix, known: const [], seed: t('x', duration: 3600)).first.title, 'long');
    });
  });

  group('queue', () {
    List<String> titles(QueueModel q) => q.items.map((e) => e.track.title).toList();

    test('songs I add come before suggestions still to come', () {
      final q = QueueModel()..setQueue([t('a')]);
      q.addSuggested([t('s1'), t('s2')]);
      q.addAll([t('b'), t('c')]);
      expect(titles(q), ['a', 'b', 'c', 's1', 's2']);
      q.jumpTo(3); // s1 is playing
      q.add(t('d'));
      expect(titles(q), ['a', 'b', 'c', 's1', 'd', 's2']);
    });

    test('same with shuffle on, and switching it off loses nothing', () {
      final q = QueueModel(random: Random(3))..setQueue([t('a'), t('x'), t('y')], shuffled: true);
      q.addSuggested([t('s1'), t('s2')]);
      q.add(t('b'));
      expect(titles(q).sublist(3), ['b', 's1', 's2']);
      q.setShuffle(false);
      expect(titles(q), ['a', 'x', 'y', 'b', 's1', 's2']);
    });

    test('an endless queue forgets old suggestions but never my songs', () {
      final q = QueueModel()..setQueue([t('mine')]);
      q.addSuggested([for (var i = 0; i < 50; i++) t('s$i')]);
      q.jumpTo(40);
      final playing = q.current!.uid;
      q.addSuggested([t('new')], keepPlayed: 10);
      expect(q.current!.uid, playing);
      expect(titles(q).take(2), ['mine', 's29']);
      expect(titles(q).last, 'new');
    });

    test('marks and the radio survive saving', () {
      final q = QueueModel()..setQueue([t('a')]);
      q.addSuggested([t('s')]);
      q.radio = true;
      final r = QueueModel()..restore(q.toJson());
      expect(r.items.map((e) => e.suggested), [false, true]);
      expect(r.radio, isTrue);
      r.setQueue([t('z')]);
      expect(r.radio, isFalse);
    });
  });

  group('player', () {
    late Database db;
    late FakeYt yt;
    late FakePlayer audio;
    late AppSettings settings;
    late PlayerController c;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      settings = await AppSettings.load();
      db = await openMemoryDb();
      yt = FakeYt();
      audio = FakePlayer();
      c = PlayerController(
          yt: yt, cache: CacheManager(Directory('/nonexistent/tunes'), yt), settings: settings, kv: KvRepo(db), player: audio);
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    test('tops up when two songs are left, seeded by the last one', () async {
      await c.playTracks([t('a'), t('b'), t('c'), t('d')]);
      await settle();
      expect(yt.mixCalls, isEmpty);
      await c.next();
      await settle();
      expect(yt.mixCalls, [t('d').id]);
      expect(c.queue.items, hasLength(29));
      expect(c.queue.items.skip(4).every((e) => e.suggested), isTrue);
    });

    test('never ends: 300 songs in a row without a repeat', () async {
      await c.playTracks([t('a')]);
      final seen = <String>{c.current!.id};
      for (var i = 0; i < 300; i++) {
        await c.next();
        expect(seen.add(c.current!.id), isTrue);
      }
      expect(audio.playing, isTrue);
      expect(c.queue.items.length, lessThan(260));
    });

    test('off, or repeat on: the queue is left alone and ends as before', () async {
      await settings.setAutoplay(false);
      await c.playTracks([t('a')]);
      await c.next();
      expect(yt.mixCalls, isEmpty);
      expect(audio.playing, isFalse);
      await settings.setAutoplay(true);
      c.queue.repeat = Repeat.all;
      await c.playTracks([t('a'), t('b')]);
      await c.next();
      await c.next();
      await settle();
      expect(c.current!.title, 'a');
      expect(yt.mixCalls, isEmpty);
    });

    test('the last song ending before suggestions arrive waits for them', () async {
      yt.hold = Completer();
      await c.playTracks([t('a')]);
      audio.states.add(ProcessingState.completed);
      await settle();
      expect(c.loading, isTrue);
      yt.hold!.complete();
      await settle();
      expect(c.loading, isFalse);
      expect(c.current!.title, 'm1x0');
      expect(yt.mixCalls, hasLength(1));
    });

    test('offline: stops at the end without hanging', () async {
      yt.offline = true;
      await c.playTracks([t('a')]);
      await settle();
      await c.next();
      expect(c.loading, isFalse);
      expect(audio.playing, isFalse);
      expect(c.queue.items, hasLength(1));
    });

    test('suggestions for a replaced queue are thrown away', () async {
      yt.hold = Completer();
      await c.playTracks([t('a')]);
      await settle();
      await settings.setAutoplay(false);
      await c.playTracks([t('z')]);
      yt.hold!.complete();
      await settle();
      expect(c.queue.items.map((e) => e.track.title), ['z']);
    });

    test('when everything was heard, older songs come back rather than silence', () async {
      final pool = [for (var i = 0; i < 40; i++) t('p$i')];
      yt.only = {for (final p in pool) p.id: pool};
      await c.playTracks([pool.first]);
      for (var i = 0; i < 100; i++) {
        final before = c.current!.id;
        await c.next();
        await settle();
        expect(c.current!.id, isNot(before));
      }
      expect(audio.playing, isTrue);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('radio works with autoplay off, and keeps the playing song going', () async {
      await settings.setAutoplay(false);
      await c.playTracks([t('a'), t('b')]);
      c.queue.repeat = Repeat.all;
      final uid = c.queue.current!.uid;
      expect(await c.startRadio(t('a')), isTrue);
      expect(c.queue.current!.uid, uid);
      expect(c.queue.repeat, Repeat.off);
      expect(c.queue.items, hasLength(26));
      expect(c.endless, isTrue);
      expect(await c.startRadio(t('q')), isTrue);
      await settle();
      expect(c.current!.title, 'q');
      await c.setEndless(false);
      expect(c.endless, isFalse);
    });

    test('radio says so when there is nothing similar', () async {
      yt.only = {};
      expect(await c.startRadio(t('a')), isFalse);
      await settle();
      expect(c.current!.title, 'a');
      expect(audio.playing, isTrue);
    });

    testWidgets('on a wide window the save button and menu sit at the right edge', (tester) async {
      tester.view.physicalSize = const Size(1812, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      c.queue.setQueue([t('a')]);
      final app = AppState(profiles: ProfilesRepo(db), playlists: PlaylistsRepo(db), player: c, settings: settings, yt: yt);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: QueuePage(app: app))));
      final menu = tester.getRect(find.byTooltip('Clear'));
      expect(menu.right, greaterThan(1800));
      expect(menu.left - tester.getRect(find.text('Save as playlist')).right, lessThan(40));
    });

    testWidgets('queue page on a small phone', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      c.queue.setQueue([t('mine')]);
      c.queue.addSuggested([t('sug')]);
      final app = AppState(profiles: ProfilesRepo(db), playlists: PlaylistsRepo(db), player: c, settings: settings, yt: yt);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: QueuePage(app: app))));
      expect(tester.takeException(), isNull);
      expect(find.text('Save as playlist'), findsOneWidget);
      expect(find.textContaining('Suggested · ch'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(c.endless, isFalse);
      expect(find.textContaining('Off:'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
