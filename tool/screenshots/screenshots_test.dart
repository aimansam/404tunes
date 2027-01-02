// Renders the app's real screens with made-up songs, for the website.
//
//   flutter test tool/screenshots/screenshots_test.dart     -> website/src/assets/shots/*.png
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunes404/app_state.dart';
import 'package:tunes404/data/db.dart';
import 'package:tunes404/data/kv_repo.dart';
import 'package:tunes404/data/playlists_repo.dart';
import 'package:tunes404/data/profiles_repo.dart';
import 'package:tunes404/player/cache_manager.dart';
import 'package:tunes404/player/player_controller.dart';
import 'package:tunes404/settings.dart';
import 'package:tunes404/ui/now_playing.dart';
import 'package:tunes404/ui/playlists_page.dart';
import 'package:tunes404/ui/shell.dart';
import 'package:tunes404/yt/models.dart';
import 'package:tunes404/yt/yt_service.dart';

const _songs = [
  ('Paper Lanterns', 'Mori Vale', 214),
  ('Red Target', 'The Low Hours', 187),
  ('Tidewater', 'Juno Park', 241),
  ('Amber Grid', 'Static Garden', 203),
  ('Night Signal', 'Mori Vale', 228),
  ('Magenta Kite', 'Ola Finch', 195),
  ('Green Room', 'The Low Hours', 256),
  ('Silver Rings', 'Halden', 219),
  ('Dune Season', 'Juno Park', 232),
  ('Blue Marbles', 'Ola Finch', 176),
  ('Violet Hour', 'Static Garden', 264),
  ('Copper Diamond', 'Halden', 208),
];
final tracks = [
  for (var i = 0; i < _songs.length; i++)
    Track(id: 'cover${'$i'.padLeft(6, '0')}', title: _songs[i].$1, channel: _songs[i].$2, duration: _songs[i].$3),
];

class _Yt implements YtService {
  @override
  Future<List<Track>> search(String q) async => tracks;
  @override
  Future<List<Track>> mix(String id) async => tracks;
  @override
  Future<String> version() async => '2027.01.01';
  @override
  Future<ResolvedStream> resolve(String id, {bool fresh = false}) async => ResolvedStream(
      track: tracks.first, url: 'https://example.com/a', headers: const {}, expiresAt: DateTime(2100), availableAt: null);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Player implements AudioPlayer {
  @override
  bool playing = false;
  @override
  Duration position = const Duration(seconds: 83);
  @override
  Duration? duration;
  @override
  Stream<Duration> get positionStream => Stream.value(position);
  @override
  Stream<ProcessingState> get processingStateStream => const Stream.empty();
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

Future<void> _font(String family, List<String> files) async {
  final root = Platform.environment['FLUTTER_ROOT']!;
  final l = FontLoader(family);
  for (final f in files) {
    l.addFont(File('$root/bin/cache/artifacts/material_fonts/$f').readAsBytes().then((b) => ByteData.sublistView(b)));
  }
  await l.load();
}

void main() {
  const phone = Size(390, 844), desktop = Size(1100, 700);
  final shot = GlobalKey();

  Future<void> run(WidgetTester tester, String name, Size size, Future<void> Function(AppState app, Widget shell) body) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    if (size == phone) tester.view.padding = tester.view.viewPadding = const FakeViewPadding(top: 88, bottom: 40);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await _font('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
      await _font('MaterialIcons', ['MaterialIcons-Regular.otf']);
      for (var i = 0; i < tracks.length; i++) {
        final bytes = await File('tool/screenshots/covers/${'$i'.padLeft(2, '0')}.png').readAsBytes();
        final frame = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
        imageCache.putIfAbsent(CachedNetworkImageProvider(tracks[i].thumbUrl),
            () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: frame.image))));
      }
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      final settings = await AppSettings.load();
      final db = await openMemoryDb();
      final yt = _Yt();
      final cache = CacheManager(Directory('/nonexistent/tunes'), yt);
      final player = PlayerController(yt: yt, cache: cache, settings: settings, kv: KvRepo(db), player: _Player());
      final app = AppState(profiles: ProfilesRepo(db), playlists: PlaylistsRepo(db), player: player, settings: settings, yt: yt);
      await app.createAdmin('Sam');
      await player.playTracks(tracks.sublist(0, 4));
      player.queue.addSuggested(tracks.sublist(4));
      await player.setVolumeLevel(.6);
      await body(app, Shell(app: app, cache: cache));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final out = File(p.join('website/src/assets/shots', '$name.png'))..createSync(recursive: true);
      out.writeAsBytesSync(png!.buffer.asUint8List());
      await tester.pumpWidget(const SizedBox());
      await player.saveNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      player.dispose();
      await db.close();
    });
  }

  Widget frame(Widget home) => RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
              useMaterial3: true, colorSchemeSeed: const Color(0xFF7C4DFF), brightness: Brightness.dark, fontFamily: 'Roboto'),
          home: home,
        ),
      );

  for (final (kind, size) in [('phone', phone), ('desktop', desktop)]) {
    testWidgets('$kind search', (t) => run(t, '$kind-search', size, (app, shell) async {
          await t.pumpWidget(frame(shell));
          await t.enterText(find.byType(TextField).first, 'late night drive');
          await t.testTextInput.receiveAction(TextInputAction.search);
        }));
    testWidgets('$kind now playing', (t) => run(t, '$kind-now-playing', size, (app, shell) async {
          await t.pumpWidget(frame(NowPlayingPage(app: app)));
        }));
    testWidgets('$kind queue', (t) => run(t, '$kind-queue', size, (app, shell) async {
          await t.pumpWidget(frame(shell));
          await t.pump();
          await t.tap(find.text('Queue'));
        }));
    testWidgets('$kind for you', (t) => run(t, '$kind-for-you', size, (app, shell) async {
          for (final (i, s) in tracks.take(7).indexed) {
            await app.history.record(app.me!.id, s, at: DateTime.now().subtract(Duration(minutes: i)));
          }
          await t.pumpWidget(frame(shell));
          await t.pump();
          await t.tap(find.text('For you'));
        }));
    testWidgets('$kind playlist', (t) => run(t, '$kind-playlist', size, (app, shell) async {
          final id = await app.playlists.create(app.me!.id, 'Late night drive');
          await app.playlists.addTracks(app.me!.id, id, tracks.reversed.toList());
          final info = (await app.playlists.list(app.me!.id)).single;
          await t.pumpWidget(frame(PlaylistDetailPage(app: app, info: info)));
        }));
  }
}
