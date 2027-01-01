import 'dart:math';

import '../yt/models.dart';

final _brackets = RegExp(r'\([^)]*\)|\[[^\]]*\]|【[^】]*】');
final _featuring = RegExp(r'\b(ft|feat|featuring)\b.*$', caseSensitive: false);
final _notLetters = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The same song is often on YouTube several times ("(Official Video)", "[Lyrics]", "ft. ...").
/// Uploads that share this key are treated as one song.
String songKey(Track t) {
  final key = t.title.replaceAll(_brackets, ' ').replaceAll(_featuring, ' ').toLowerCase().replaceAll(_notLetters, '');
  return key.isEmpty ? t.id : key;
}

/// Songs from [mix] worth adding to the queue: none of the [known] ones, no second upload of the same song, and
/// no hour-long compilations (unless the music being listened to, [seed], is that long itself).
List<Track> pickSuggestions(List<Track> mix, {required Iterable<Track> known, required Track seed, int limit = 25}) {
  final ids = {seed.id, ...known.map((t) => t.id)};
  final keys = {songKey(seed), ...known.map(songKey)};
  final longest = max(15 * 60, (seed.duration ?? 0) * 2);
  final out = <Track>[];
  for (final t in mix) {
    if (out.length >= limit) break;
    if ((t.duration ?? 0) > longest) continue;
    if (ids.contains(t.id) || keys.contains(songKey(t))) continue;
    ids.add(t.id);
    keys.add(songKey(t));
    out.add(t);
  }
  return out;
}
