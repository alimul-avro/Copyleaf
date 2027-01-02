import 'package:material_ui/material_ui.dart';

import '../../files/hub.dart';
import '../../files/pane.dart';
import '../common.dart';
import '../theme.dart';
import 'files_page.dart' show HubUser;
import 'places.dart';

/// Lets the person choose a folder on one of their devices. With [device], only there.
Future<Spot?> pickFolder(BuildContext context, FilesHub hub, {required String title, String ok = 'Choose', String? device, bool anyDevice = true, bool change = true}) =>
    showDialog<Spot>(context: context, builder: (_) => _PickFolder(hub, title, ok, device, anyDevice, change));

class _PickFolder extends StatefulWidget {
  const _PickFolder(this.hub, this.title, this.ok, this.device, this.anyDevice, this.change);
  final FilesHub hub;
  final String title, ok;
  final String? device;
  final bool anyDevice, change;
  @override
  State<_PickFolder> createState() => _PickFolderState();
}

class _PickFolderState extends State<_PickFolder> {
  Pane? _pane;

  @override
  void initState() {
    super.initState();
    if (!widget.anyDevice) _open((device: widget.device, path: ''));
  }

  void _open(Spot s) {
    _pane?.dispose();
    _pane = Pane(widget.hub, spot: s);
  }

  @override
  void dispose() {
    _pane?.dispose();
    super.dispose();
  }

  Future<void> _new() async {
    final name = await askText(context, 'New folder', hint: 'Name', ok: 'Create');
    if (name == null || !mounted) return;
    await attempt(context, () async {
      await _pane!.makeFolder(name);
      await _pane!.go(widget.hub.below(_pane!.spot, name));
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), pane = _pane, hub = widget.hub;
    return HubUser(hub: hub, child: AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      content: SizedBox(
        width: 460,
        height: 420,
        child: pane == null
            ? PlacesList(hub, onSpot: (s) => setState(() => _open(s)))
            : ListenableBuilder(
                listenable: pane,
                builder: (_, _) {
                  final s = pane.spot, up = hub.parentOf(s);
                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      IconButton(
                          tooltip: 'Up',
                          onPressed: up != null
                              ? pane.up
                              : widget.anyDevice
                                  ? () => setState(() {
                                        pane.dispose();
                                        _pane = null;
                                      })
                                  : null,
                          icon: const Icon(Icons.arrow_upward)),
                      Expanded(child: Text(hub.wayTo(s), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                      if (hub.canChange(s)) IconButton(tooltip: 'New folder', onPressed: _new, icon: const Icon(Icons.create_new_folder_outlined)),
                    ]),
                    Divider(height: 1, color: c.line),
                    Expanded(
                      child: pane.loading
                          ? const Center(child: CircularProgressIndicator())
                          : pane.problem != null
                              ? Empty("This folder can't be opened", '${pane.problem}')
                              : ListView(children: [
                                  for (final r in s.path.isEmpty ? pane.roots : const <Root>[])
                                    _row(c, r.usual ? Icons.folder_special_outlined : Icons.storage_outlined, r.name, () => pane.go((device: s.device, path: r.path))),
                                  for (final e in pane.entries.where((e) => e.dir)) _row(c, Icons.folder, e.name, () => pane.go(hub.below(s, e.name))),
                                  if (s.path.isNotEmpty && !pane.entries.any((e) => e.dir))
                                    Padding(padding: const EdgeInsets.all(16), child: Text('No folders in here.', style: TextStyle(color: c.muted))),
                                ]),
                    ),
                  ]);
                }),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (pane != null)
          ListenableBuilder(
              listenable: pane,
              builder: (_, _) {
                final s = pane.spot, fits = s.path.isNotEmpty && pane.problem == null && (!widget.change || hub.canChange(s));
                return FilledButton(onPressed: fits ? () => Navigator.pop(context, s) : null, child: Text(widget.ok));
              }),
      ],
    ));
  }

  Widget _row(Leaf c, IconData icon, String name, VoidCallback run) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: run,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(spacing: 12, children: [Icon(icon, size: 20, color: c.accent), Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis))]),
        ),
      );
}
