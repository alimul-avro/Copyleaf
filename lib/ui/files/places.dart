import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/features.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/engine.dart';
import '../../files/hub.dart';
import '../../platform/native.dart';
import '../../sync/lan_sync.dart';
import '../common.dart';
import '../settings.dart' show SyncPage;
import '../theme.dart';
import 'files_page.dart';

/// This device, the other ones, and the tools. The start of everything about files.
class PlacesList extends StatefulWidget {
  const PlacesList(this.hub, {super.key, required this.onSpot, this.onTool, this.spot, this.tool, this.header});
  final FilesHub hub;
  final void Function(Spot s) onSpot;

  /// Null leaves the tools out.
  final void Function(FileTool t)? onTool;
  final Spot? spot;
  final FileTool? tool;
  final Widget? header;
  @override
  State<PlacesList> createState() => _PlacesListState();
}

class _PlacesListState extends State<PlacesList> {
  List<Root> _roots = [];
  bool _allowed = true;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _load);
    unawaited(_load());
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final ok = await Native.filesAllowed();
      if (mounted) setState(() => _allowed = ok);
      final r = ok ? await widget.hub.roots(null) : <Root>[];
      if (mounted) setState(() => _roots = r);
    } on Exception catch (e) {
      debugPrint('places: $e');
    }
  }

  void _device(LanDevice d) {
    final why = !d.connected
        ? '${d.name} is not connected now. Open Copyleaf on it, on the same Wi-Fi or network.'
        : d.filesPort == null
            ? '${d.name} has not shared a folder yet. On that device, open Files, then Shared folders, and choose what this device may see. It also needs the newest Copyleaf.'
            : null;
    if (why == null) return widget.onSpot((device: d.peerId ?? d.id, path: ''));
    unawaited(showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
            title: Text(d.connected ? 'Nothing shared yet' : 'Not connected'),
            content: SizedBox(width: 340, child: Text(why)),
            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))])));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([widget.hub, widget.hub.jobs]),
      builder: (context, _) {
        final c = Leaf.of(context), hub = widget.hub, m = hub.m;
        Widget title(String s) =>
            Padding(padding: const EdgeInsets.fromLTRB(12, 14, 12, 4), child: Text(s, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.muted)));
        Widget row(IconData icon, String name, VoidCallback run, {bool on = false, String? note, double? full, bool dim = false, String? badge}) => Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Semantics(
                selected: on,
                button: true,
                child: Material(
                  color: on ? c.selected : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: run,
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12, vertical: Native.isPhone ? 11 : 7),
                      child: Row(spacing: 12, children: [
                        Icon(icon, size: 20, color: dim ? c.muted : c.accent),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: on ? FontWeight.w600 : null, color: dim ? c.muted : c.text)),
                            if (full != null)
                              Padding(
                                  padding: const EdgeInsets.only(top: 4, bottom: 2),
                                  child: LinearProgressIndicator(
                                      value: full, minHeight: 4, borderRadius: BorderRadius.circular(2), backgroundColor: c.line, color: full > .92 ? Theme.of(context).colorScheme.error : c.accent)),
                            if (note != null) Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted)),
                          ]),
                        ),
                        if (badge != null)
                          Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                              decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(10)),
                              child: Text(badge, style: TextStyle(fontSize: 12, color: c.onAccent))),
                      ]),
                    ),
                  ),
                ),
              ),
            );
        bool at(String? device, String path) => widget.tool == null && widget.spot?.device == device && widget.spot?.path == path;
        final busy = hub.jobs.value.where((j) => !j.over && j.state != JobState.paused).length;
        return ListView(padding: const EdgeInsets.fromLTRB(8, 4, 8, 16), children: [
          ?widget.header,
          title(hub.deviceName(null)),
          if (!_allowed)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: c.panel, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
                const Text('Allow Copyleaf to manage files', style: TextStyle(fontWeight: FontWeight.w700)),
                Text('Android asks once. Turn on "Allow access to manage all files". Your files stay on this phone, and other devices see only folders that you share.', style: TextStyle(color: c.muted)),
                FilledButton(onPressed: () => attempt(context, Native.askFiles), child: const Text('Allow')),
              ]),
            ),
          for (final r in _roots)
            row(
                r.usual
                    ? switch (r.name) {
                        'Downloads' => Icons.download_outlined,
                        'Desktop' => Icons.desktop_windows_outlined,
                        'Documents' => Icons.description_outlined,
                        'Pictures' => Icons.image_outlined,
                        'Camera' => Icons.photo_camera_outlined,
                        'Videos' => Icons.movie_outlined,
                        'Music' => Icons.music_note_outlined,
                        _ => Icons.folder_outlined,
                      }
                    : Icons.storage_outlined,
                r.name,
                () => widget.onSpot((device: null, path: r.path)),
                on: at(null, r.path),
                note: r.free == null ? null : '${sizeText(r.free!)} free of ${sizeText(r.total!)}',
                full: r.total == null || r.total == 0 ? null : 1 - r.free! / r.total!),
          title('My devices'),
          for (final d in hub.devices)
            row(d.isPhone ? Icons.smartphone : Icons.desktop_windows_outlined, d.name, () => _device(d),
                on: widget.tool == null && widget.spot != null && widget.spot!.device == (d.peerId ?? d.id),
                dim: d.filesPort == null,
                note: !d.connected ? 'Not connected' : d.filesPort == null ? 'Shares nothing yet' : 'Connected'),
          if (hub.devices.isEmpty)
            row(Icons.add_link, 'Connect a device', () => Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => const SyncPage())),
                note: m.on(Feature.connect) ? 'To use its files here' : 'Turned off in Settings'),
          if (widget.onTool case final open?) ...[
            title('Tools'),
            for (final t in FileTool.values)
              if (t.feature == null || m.on(t.feature!))
                row(t.icon, t.label, () => open(t), on: widget.tool == t, badge: t == FileTool.transfers && busy > 0 ? '$busy' : null),
          ],
        ]);
      });
}
