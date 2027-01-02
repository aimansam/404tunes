import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/kv_repo.dart';
import '../settings.dart';
import '../yt/models.dart';
import '../yt/yt_service.dart';
import 'cache_manager.dart';
import 'queue_model.dart';
import 'suggestions.dart';

/// Plays the queue: resolves each song with yt-dlp (or finds it in the cache), feeds it to just_audio,
/// gets the next song ready ahead of time, and saves the queue per profile.
class PlayerController extends ChangeNotifier {
  PlayerController({
    required this.yt,
    required this.cache,
    required this.settings,
    required this.kv,
    AudioPlayer? player,
  }) : player = player ?? AudioPlayer() {
    _subs.add(this.player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed) _onCompleted();
    }));
    _subs.add(this.player.playbackEventStream.listen((_) {}, onError: _onPlayerError));
    _subs.add(this.player.positionStream.listen(_onPosition));
    _subs.add(this.player.playingStream.listen((_) => notifyListeners()));
  }

  final YtService yt;
  final CacheManager cache;
  final AppSettings settings;
  final KvRepo kv;
  final AudioPlayer player;
  final QueueModel queue = QueueModel();

  final _subs = <StreamSubscription<Object?>>[];
  int? _profileId;
  int _gen = 0; // bumps on every (re)load so late results from older loads are ignored
  bool _prepared = false; // is the current song loaded into the player?
  bool _recovered = false; // already retried this song after a playback error
  int _failures = 0;
  Timer? _saveTimer;

  static const _lowWater = 2; // look for similar songs when this few are left
  static const _heardLimit = 500;
  final _heard = <Track>[]; // played since this profile was opened, so suggestions don't bring them back
  int _epoch = 0; // bumps when the queue is replaced, so suggestions for the old one are thrown away
  Future<void>? _fill; // the running search for similar songs
  int _fillEpoch = -1;
  bool _disposed = false;

  /// Called once per play when a song was really listened to, not just skipped past.
  Future<void> Function(int profileId, Track track)? onListened;
  bool _listened = false;

  bool loading = false;
  String? error;
  /// The player's gain, 0 to 1.
  double volume = 1.0;

  /// Where the volume slider sits, 0 to 1. Hearing is roughly logarithmic, so the gain is the square of this:
  /// that leaves real room for adjustment at the quiet end, and half-way sounds about half as loud.
  double get volumeLevel => sqrt(volume);
  Future<void> setVolumeLevel(double level) => setVolume(gainForLevel(level));
  static double gainForLevel(double level) {
    final l = level.clamp(0.0, 1.0);
    return l * l;
  }

  Track? get current => queue.current?.track;
  bool get playing => player.playing;

  void _changed() {
    notifyListeners();
    _scheduleSave();
  }

  // ---------------------------------------------------------------- profile / saving

  Future<void> attachProfile(int? profileId) async {
    await _flushSave();
    _gen++;
    _epoch++;
    _heard.clear();
    await player.stop();
    _prepared = false;
    queue.clear();
    error = null;
    loading = false;
    _profileId = profileId;
    if (profileId != null) {
      final raw = await kv.get(profileId, 'queue');
      if (raw != null) {
        try {
          queue.restore((jsonDecode(raw) as Map).cast<String, dynamic>());
        } catch (_) {
          queue.clear();
        }
      }
      final v = await kv.get(profileId, 'volume');
      volume = double.tryParse(v ?? '') ?? 1.0;
      await player.setVolume(volume);
    }
    notifyListeners();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), _flushSave);
  }

  /// Writes the queue out now (the app is about to close).
  Future<void> saveNow() => _flushSave();

  Future<void> _flushSave() async {
    _saveTimer?.cancel();
    final id = _profileId;
    if (id == null) return;
    await kv.set(id, 'queue', jsonEncode(queue.toJson()));
    await kv.set(id, 'volume', volume.toString());
  }

  // ---------------------------------------------------------------- starting songs

  Future<void> playTracks(List<Track> tracks, {int start = 0}) async {
    if (tracks.isEmpty) return;
    _epoch++;
    queue.setQueue(tracks, start: start);
    _changed();
    await _loadCurrent();
  }

  Future<void> addToQueue(Track t) async {
    final wasEmpty = queue.isEmpty;
    queue.add(t);
    _changed();
    if (wasEmpty) await _loadCurrent(autoplay: false);
  }

  Future<void> addAllToQueue(List<Track> tracks) async {
    final wasEmpty = queue.isEmpty;
    queue.addAll(tracks);
    _changed();
    if (wasEmpty) await _loadCurrent(autoplay: false);
  }

  void playNext(Track t) {
    queue.playNext(t);
    _changed();
  }

  Future<void> jumpTo(int index) async {
    queue.jumpTo(index);
    _changed();
    await _loadCurrent();
  }

  Future<void> removeAt(int index) async {
    final wasCurrent = queue.removeAt(index);
    _changed();
    if (wasCurrent) {
      if (queue.isEmpty) {
        _gen++;
        _prepared = false;
        await player.stop();
      } else {
        await _loadCurrent(autoplay: player.playing);
      }
    }
  }

  void move(int from, int to) {
    queue.move(from, to);
    _changed();
  }

  Future<void> clearQueue() async {
    _gen++;
    _epoch++;
    queue.clear();
    _prepared = false;
    await player.stop();
    _changed();
  }

  void clearUpcoming() {
    queue.clearUpcoming();
    _changed();
  }

  // ---------------------------------------------------------------- endless music

  /// Does this queue keep going with similar songs?
  bool get endless => settings.autoplay || queue.radio;

  bool get findingSimilar => _fill != null && _fillEpoch == _epoch;

  Future<void> setEndless(bool on) async {
    await settings.setAutoplay(on);
    if (!on) queue.radio = false;
    _changed();
    if (on && _prepared) await _topUp();
  }

  /// An endless station of songs like [t]. Returns false when YouTube has nothing similar (or can't be reached).
  Future<bool> startRadio(Track t) async {
    _epoch++;
    final keepPlaying = _prepared && current?.id == t.id;
    if (keepPlaying) {
      queue.clearUpcoming();
    } else {
      queue.setQueue([t]);
    }
    queue.radio = true;
    queue.repeat = Repeat.off; // repeating would keep the station from moving on
    _changed();
    final epoch = _epoch;
    final search = _topUp();
    if (!keepPlaying) {
      unawaited(_loadCurrent());
    } else if (!player.playing) {
      unawaited(player.play());
    }
    await search;
    return epoch != _epoch || queue.remaining > 0;
  }

  /// Adds similar songs when the queue is about to run out. Repeat wins: a repeating queue never runs out.
  Future<void> _topUp() {
    if (!endless || queue.repeat != Repeat.off || queue.isEmpty || queue.remaining > _lowWater) return Future.value();
    if (findingSimilar) return _fill!;
    _fillEpoch = _epoch;
    late final Future<void> run;
    run = _addSimilar(_epoch).whenComplete(() {
      if (identical(_fill, run)) _fill = null;
      if (!_disposed) notifyListeners();
    });
    _fill = run;
    notifyListeners();
    return run;
  }

  Future<void> _addSimilar(int epoch) async {
    // The newest song first, so the music moves on. The others are for when that one leads nowhere new.
    final items = queue.items.map((e) => e.track).toList();
    final seeds = <String, Track>{};
    for (final t in [items.last, queue.current!.track, ...(items.toList()..shuffle())]) {
      if (seeds.length < 3) seeds.putIfAbsent(t.id, () => t);
    }
    final repeats = <Track>[];
    for (final seed in seeds.values) {
      final List<Track> mix;
      try {
        mix = await yt.mix(seed.id);
      } catch (_) {
        continue; // no mix for this song, or offline
      }
      if (_disposed || epoch != _epoch || !endless || queue.repeat != Repeat.off) return;
      final inQueue = queue.items.map((e) => e.track);
      final fresh = pickSuggestions(mix, known: [..._heard, ...inQueue], seed: seed);
      if (fresh.isNotEmpty) return _addSuggested(fresh);
      if (repeats.isEmpty) {
        // Everything was heard already. If no seed has news, songs from a while ago are better than silence.
        final all = inQueue.toList();
        repeats.addAll(pickSuggestions(mix, known: all.skip(max(0, all.length - 20)), seed: seed));
      }
    }
    if (repeats.isNotEmpty) _addSuggested(repeats);
  }

  void _addSuggested(List<Track> tracks) {
    queue.addSuggested(tracks);
    _changed();
    _warmNext();
  }

  // ---------------------------------------------------------------- transport

  Future<void> togglePlay() async {
    if (player.playing) {
      await player.pause();
      return;
    }
    await resume();
  }

  Future<void> resume() async {
    if (queue.current == null) return;
    if (!_prepared) {
      await _loadCurrent();
    } else {
      unawaited(player.play());
    }
  }

  Future<void> pause() => player.pause();

  Future<void> next() async {
    final problem = error;
    if (queue.upNext == null && endless) {
      // The queue ran out before similar songs were found: wait for them.
      final gen = ++_gen;
      loading = true;
      error = null;
      notifyListeners();
      await _topUp().timeout(const Duration(seconds: 30), onTimeout: () {});
      if (gen != _gen) return; // something else was started meanwhile
      loading = false;
    }
    if (!queue.next()) {
      error = problem;
      notifyListeners();
      await player.pause();
      await player.seek(Duration.zero);
      return;
    }
    _changed();
    await _loadCurrent();
  }

  Future<void> previous() async {
    if (player.position > const Duration(seconds: 3) || !queue.previous()) {
      await player.seek(Duration.zero);
      return;
    }
    _changed();
    await _loadCurrent();
  }

  Future<void> seek(Duration to) => player.seek(to);

  Future<void> setVolume(double v) async {
    volume = v.clamp(0.0, 1.0);
    await player.setVolume(volume);
    _changed();
  }

  void setShuffle(bool on) {
    queue.setShuffle(on);
    _changed();
  }

  void cycleRepeat() {
    queue.repeat = Repeat
        .values[(queue.repeat.index + 1) % Repeat.values.length];
    _changed();
    if (_prepared) unawaited(_topUp());
  }

  // ---------------------------------------------------------------- loading

  Future<AudioSource> _sourceFor(Track track, {bool fresh = false}) async {
    final file = await cache.lookup(track.id);
    if (file != null) return AudioSource.file(file.path);
    final s = await yt.resolve(track.id, fresh: fresh);
    final wait = s.availableAt?.difference(DateTime.now());
    if (wait != null && wait > Duration.zero) {
      await Future<void>.delayed(wait > const Duration(seconds: 15)
          ? const Duration(seconds: 15)
          : wait);
    }
    return AudioSource.uri(Uri.parse(s.url), headers: s.headers);
  }

  Future<void> _loadCurrent({bool autoplay = true, bool fresh = false, Duration? resumeAt}) async {
    final item = queue.current;
    final gen = ++_gen;
    if (item == null) {
      _prepared = false;
      await player.stop();
      notifyListeners();
      return;
    }
    loading = true;
    error = null;
    _prepared = false;
    if (!fresh) _listened = false; // "fresh" is a second try at the same song
    _recovered = fresh;
    notifyListeners();
    try {
      final source = await _sourceFor(item.track, fresh: fresh);
      if (gen != _gen) return;
      await player.setAudioSource(source, initialPosition: resumeAt);
      if (gen != _gen) return;
      _prepared = true;
      _failures = 0;
      loading = false;
      if (autoplay) unawaited(player.play());
      notifyListeners();
      _afterStart(item.track);
    } catch (e) {
      if (gen != _gen) return;
      if (!fresh && !(e is YtException && e.isBotCheck)) {
        // The link may have gone stale: look the song up again once. (After a bot check every option was
        // already tried, and asking again right away only makes YouTube more suspicious.)
        return _loadCurrent(autoplay: autoplay, fresh: true, resumeAt: resumeAt);
      }
      loading = false;
      error = _describe(e);
      notifyListeners();
      // Skip a broken song, but not forever when everything fails (e.g. offline).
      if (autoplay && ++_failures < 3 && (queue.upNext != null || findingSimilar)) {
        Timer(const Duration(seconds: 1), () {
          if (gen == _gen) next();
        });
      }
    }
  }

  void _afterStart(Track track) {
    _heard.add(track);
    if (_heard.length > _heardLimit) _heard.removeAt(0);
    unawaited(_topUp());
    _warmNext();
    if (settings.cacheEnabled) {
      unawaited(cache.store(track.id, maxBytes: settings.cacheMaxBytes));
    }
  }

  /// Get the next song ready so it starts instantly.
  void _warmNext() {
    final up = queue.upNext;
    if (up != null) {
      cache.lookup(up.track.id).then((f) {
        if (f == null) yt.resolve(up.track.id).then((_) {}, onError: (_) {});
      });
    }
  }

  Future<void> _onPlayerError(Object e, StackTrace st) async {
    // Typically HTTP 403 after YouTube's link expired: reload once at the same spot.
    if (_recovered || queue.current == null) return;
    _recovered = true;
    await _loadCurrent(fresh: true, resumeAt: player.position, autoplay: true);
  }

  void _onPosition(Duration position) {
    final t = current;
    final id = _profileId;
    if (_listened || !_prepared || t == null || id == null || onListened == null) return;
    final half = Duration(milliseconds: (t.duration ?? 60) * 500);
    if (position < (half < const Duration(seconds: 30) ? half : const Duration(seconds: 30))) return;
    _listened = true;
    unawaited(onListened!(id, t).catchError((_) {})); // history must never disturb playback
  }

  Future<void> _onCompleted() async {
    if (queue.repeat == Repeat.one) {
      _listened = false;
      await player.seek(Duration.zero);
      unawaited(player.play());
      return;
    }
    await next();
  }

  static String _describe(Object e) {
    final s = e is UnplayableException
        ? e.message
        : e is YtException
            ? e.message
            : '$e';
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _saveTimer?.cancel();
    player.dispose();
    super.dispose();
  }
}
