import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/profiles_repo.dart';

class _Centered extends StatelessWidget {
  const _Centered({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: child),
            ),
          ),
        ),
      );
}

/// First launch: create the admin account. There are no default credentials.
class SetupAdminPage extends StatefulWidget {
  const SetupAdminPage({super.key, required this.app});
  final AppState app;
  @override
  State<SetupAdminPage> createState() => _SetupAdminPageState();
}

class _SetupAdminPageState extends State<SetupAdminPage> {
  final _name = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app.createAdmin(_name.text);
    } on ProfileException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Centered(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Image.asset('assets/branding/logo.png', height: 96),
          const SizedBox(height: 12),
          Text('Welcome to 404 Tunes', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'Create the admin account. The admin can add other profiles on this device, each with its own playlists.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          TextField(
              controller: _name,
              autofocus: true,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(labelText: 'Admin name', border: OutlineInputBorder())),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Create admin'),
          ),
        ]),
      );
}

/// Who is listening? Tap a profile.
class ProfilePickerPage extends StatelessWidget {
  const ProfilePickerPage({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => _Centered(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text("Who's listening?", style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 24),
          Wrap(spacing: 16, runSpacing: 16, alignment: WrapAlignment.center, children: [
            for (final p in app.allProfiles)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => app.signIn(p),
                child: SizedBox(
                  width: 110,
                  child: Column(children: [
                    CircleAvatar(
                      radius: 36,
                      child: Text(p.name.characters.first.toUpperCase(), style: const TextStyle(fontSize: 28)),
                    ),
                    const SizedBox(height: 8),
                    Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    if (p.isAdmin) const Text('admin', style: TextStyle(fontSize: 11)),
                  ]),
                ),
              ),
          ]),
        ]),
      );
}
