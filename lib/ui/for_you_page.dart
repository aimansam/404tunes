import 'package:flutter/material.dart';

import '../app_state.dart';
import '../player/suggestions.dart';
import '../yt/models.dart';
import 'widgets.dart';

/// Mixes, new songs and recently played, based on what this profile listens to.
///
/// [active] says whether the tab is showing. Nothing is asked of YouTube before it was opened once.
class ForYouPage extends StatefulWidget {
  const ForYouPage({super.key, required this.app, required this.active});
  final AppState app;
  final bool active;
  @override
  State<ForYouPage> createState() => _ForYouPageState();
}

class _ForYouPageState extends State<ForYouPage> {
  static const _mixCount = 6, _seedsPerRound = 3, _songsPerSeed = 10, _suggestedShort = 5, _recentShort = 5;

  bool _loaded = false;
  List<Track> _seeds = const []; // favourites, best first; the first few are the mixes
  List<Track> _recent = const [];
  bool _allRecent = false;
  bool _allSuggested = false;

  final _suggested = <Track>[];
  final _shown = <Track>[]; // everything suggested so far, so a refresh brings other songs
  int _nextSeed = 0;
  int _round = 0; // bumps on refresh, so an older search can't add to the new list
  bool _searching = false;
  String? _error;

  AppState get app => widget.app;
  late final int _me = widget.app.me!.id;

  @override
  void initState() {
    super.initState();
    app.history.revision.addListener(_reloadRecent);
    if (widget.active) _open();
  }

  @override
  void didUpdateWidget(ForYouPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _open();
  }

  @override
  void dispose() {
    app.history.revision.removeListener(_reloadRecent);
    super.dispose();
  }

  Future<void> _reloadRecent() async {
    final r = await app.history.recent(_me, limit: 30);
    if (mounted) setState(() => _recent = r);
  }

  /// The tab was opened: bring the mixes up to date, and look for suggestions the first time.
  Future<void> _open() async {
    final top = await app.history.top(_me);
    // Not much history yet: playlists and the queue say something about taste too.
    final more = <Track>[];
    if (top.length < _mixCount) {
      for (final l in await app.playlists.list(_me)) {
        more.addAll((await app.playlists.items(_me, l.id)).map((i) => i.track));
      }
      more.addAll(app.player.queue.items.where((i) => !i.suggested).map((i) => i.track));
    }
    final recent = await app.history.recent(_me, limit: 30);
    if (!mounted) return;
    setState(() {
      _seeds = pickSeeds([...top, ...more], limit: 24);
      _recent = recent;
      _loaded = true;
    });
    if (_suggested.isEmpty && !_searching) await _refresh();
  }

  Future<void> _refresh() async {
    if (_seeds.isEmpty) return;
    final round = ++_round;
    setState(() {
      _suggested.clear();
      _error = null;
      _searching = true;
    });
    final heard = await app.history.recent(_me);
    Object? problem;
    final tries = _seeds.length < _seedsPerRound ? _seeds.length : _seedsPerRound;
    // One at a time: each search is a yt-dlp run, and that is heavy on a phone.
    for (var i = 0; i < tries; i++) {
      final seed = _seeds[_nextSeed++ % _seeds.length];
      try {
        final mix = await app.yt.mix(seed.id);
        if (!mounted || round != _round) return;
        var found = pickSuggestions(mix, known: [...heard, ..._shown], seed: seed, limit: _songsPerSeed);
        // Everything was shown before: start over with what this mix has.
        if (found.isEmpty) found = pickSuggestions(mix, known: [...heard, ..._suggested], seed: seed, limit: _songsPerSeed);
        _shown.addAll(found);
        setState(() => _suggested.addAll(found));
      } catch (e) {
        problem = e;
      }
    }
    if (!mounted || round != _round) return;
    setState(() {
      _searching = false;
      if (_suggested.isEmpty) {
        _error = problem == null ? 'No new songs found. Try again later.' : '$problem'.replaceFirst('YtException: ', '');
      }
    });
  }

  Future<void> _clearHistory() async {
    if (!await confirm(context, 'Clear play history?', 'Your mixes and suggestions start over. Playlists are not affected.', ok: 'Clear')) {
      return;
    }
    await app.history.clear(_me);
    if (!mounted) return;
    _round++;
    _suggested.clear();
    _shown.clear();
    _searching = false;
    _error = null;
    await _open();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    if (_seeds.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Nothing here yet.\nPlay a few songs, and this page fills with music like them.', textAlign: TextAlign.center),
        ),
      );
    }
    return ListenableBuilder(
      listenable: app.player,
      builder: (context, _) {
        final recent = _allRecent ? _recent : _recent.take(_recentShort).toList();
        return CustomScrollView(slivers: [
          const SliverToBoxAdapter(child: _Heading('Your mixes')),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 320, mainAxisExtent: 64, mainAxisSpacing: 8, crossAxisSpacing: 8),
              itemCount: _seeds.length < _mixCount ? _seeds.length : _mixCount,
              itemBuilder: (_, i) => _MixTile(app: app, seed: _seeds[i]),
            ),
          ),
          SliverToBoxAdapter(
            child: _Heading('Suggested songs', actions: [
              if (_suggested.isNotEmpty) ...[
                IconButton(tooltip: 'Play all', icon: const Icon(Icons.play_arrow), onPressed: () => app.player.playTracks(List.of(_suggested))),
                IconButton(
                    tooltip: 'Save as playlist',
                    icon: const Icon(Icons.playlist_add),
                    onPressed: () => addToPlaylistDialog(context, app, List.of(_suggested))),
              ],
              IconButton(tooltip: 'Other songs', icon: const Icon(Icons.refresh), onPressed: _searching ? null : _refresh),
            ]),
          ),
          _songs(_suggested, show: _allSuggested ? null : _suggestedShort),
          if (_suggested.length > _suggestedShort) _more(_allSuggested, () => setState(() => _allSuggested = !_allSuggested)),
          if (_searching && (_allSuggested || _suggested.length < _suggestedShort))
            const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))),
          if (_error != null) SliverToBoxAdapter(child: ErrorNote(_error!, onRetry: _refresh)),
          if (_recent.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: _Heading('Recently played', actions: [
                PopupMenuButton<VoidCallback>(
                  tooltip: 'History options',
                  onSelected: (f) => f(),
                  itemBuilder: (_) => [PopupMenuItem(value: _clearHistory, child: const Text('Clear play history'))],
                ),
              ]),
            ),
            _songs(recent),
            if (_recent.length > _recentShort) _more(_allRecent, () => setState(() => _allRecent = !_allRecent)),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ]);
      },
    );
  }

  Widget _more(bool all, VoidCallback toggle) => SliverToBoxAdapter(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 4),
            child: TextButton(onPressed: toggle, child: Text(all ? 'Show less' : 'Show all')),
          ),
        ),
      );

  /// A list of songs, at most [show] of them; tapping one plays on through all of [tracks].
  Widget _songs(List<Track> tracks, {int? show}) => SliverList.builder(
        itemCount: show != null && show < tracks.length ? show : tracks.length,
        itemBuilder: (_, i) => TrackTile(
          app: app,
          track: tracks[i],
          selected: app.player.current?.id == tracks[i].id,
          onTap: () => app.player.playTracks(List.of(tracks), start: i),
        ),
      );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.actions = const []});
  final String text;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(children: [
            Expanded(child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
            ...actions,
          ]),
        ),
      );
}

/// Starts an endless radio from [seed].
class _MixTile extends StatelessWidget {
  const _MixTile({required this.app, required this.seed});
  final AppState app;
  final Track seed;

  @override
  Widget build(BuildContext context) {
    final name = shortTitle(seed);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => startRadio(context, app, seed),
        child: Semantics(
          button: true,
          label: 'Play the $name mix',
          excludeSemantics: true,
          child: Row(children: [
            Artwork(seed.id, size: 64, radius: 0),
            const SizedBox(width: 10),
            Expanded(
              child: Text('$name mix', maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall),
            ),
            const SizedBox(width: 8),
          ]),
        ),
      ),
    );
  }
}
