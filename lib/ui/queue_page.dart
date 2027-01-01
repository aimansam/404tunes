import 'package:flutter/material.dart';

import '../app_state.dart';
import '../player/queue_model.dart';
import 'widgets.dart';

class QueuePage extends StatelessWidget {
  const QueuePage({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.player,
        builder: (context, _) {
          final q = app.player.queue;
          final items = q.items;
          if (items.isEmpty) {
            return const Center(child: Text('The queue is empty.\nPlay a song or add one with the "…" menu.', textAlign: TextAlign.center));
          }
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
              child: Row(children: [
                Expanded(
                  child: Text('${items.length} in queue',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium),
                ),
                Flexible(
                  flex: 2,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => addToPlaylistDialog(context, app, items.map((e) => e.track).toList()),
                      icon: const Icon(Icons.playlist_add),
                      label: const Text('Save as playlist', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
                PopupMenuButton<VoidCallback>(
                  tooltip: 'Clear',
                  onSelected: (clear) => clear(),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: app.player.clearUpcoming, child: const Text('Clear upcoming')),
                    PopupMenuItem(value: app.player.clearQueue, child: const Text('Clear all')),
                  ],
                ),
              ]),
            ),
            SwitchListTile(
              dense: true,
              title: const Text('Autoplay similar songs'),
              subtitle: Text(!app.player.endless
                  ? 'Off: the music stops after the last song'
                  : q.repeat != Repeat.off
                      ? 'Paused while repeat is on'
                      : app.player.findingSimilar
                          ? 'Finding similar songs…'
                          : 'The music keeps going when the queue runs out'),
              value: app.player.endless,
              onChanged: app.player.setEndless,
            ),
            Expanded(
              child: ReorderableListView.builder(
                itemCount: items.length,
                onReorderItem: (from, to) {
                  app.player.move(from, to);
                },
                itemBuilder: (_, i) {
                  final it = items[i];
                  final isCurrent = i == q.position;
                  return Dismissible(
                    key: ValueKey(it.uid),
                    direction: DismissDirection.endToStart,
                    background: Container(
                        color: Theme.of(context).colorScheme.errorContainer,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 24),
                        child: const Icon(Icons.delete)),
                    onDismissed: (_) => app.player.removeAt(i),
                    child: TrackTile(
                      app: app,
                      track: it.track,
                      selected: isCurrent,
                      showMenu: false,
                      note: it.suggested ? 'Suggested' : null,
                      onTap: () => app.player.jumpTo(i),
                      trailing: SizedBox(
                        width: 56,
                        child: isCurrent
                            ? Icon(app.player.playing ? Icons.volume_up : Icons.pause,
                                color: Theme.of(context).colorScheme.primary)
                            : null,
                      ),
                    ),
                  );
                },
              ),
            ),
          ]);
        },
      );
}
