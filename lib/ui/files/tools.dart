import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app_model.dart';
import '../../core/features.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/engine.dart';
import '../../files/folder_sync.dart';
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../files/server.dart' show Share;
import '../../platform/native.dart';
import '../common.dart';
import '../theme.dart';
import 'file_actions.dart';
import 'files_page.dart';
import 'pick_folder.dart';
import 'storage.dart';

class ToolView extends StatelessWidget {
  const ToolView(this.tool, {super.key});
  final FileTool tool;

  @override
  Widget build(BuildContext context) {
    final hub = AppScope.read(context).files;
    return switch (tool) {
      FileTool.transfers => _Transfers(hub),
      FileTool.sharing => _Sharing(hub),
      FileTool.sync => _Syncs(hub),
      FileTool.storage => StorageView(hub),
      FileTool.duplicates => _Duplicates(hub),
      FileTool.bin => _Bin(hub),
    };
  }
}

const _edge = EdgeInsets.fromLTRB(20, 8, 20, 24);

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(color: Leaf.of(context).panel, borderRadius: BorderRadius.circular(12)),
      child: child);
}

Widget _hint(BuildContext context, String s) => Padding(padding: const EdgeInsets.only(bottom: 14), child: Text(s, style: TextStyle(color: Leaf.of(context).muted)));

// Transfers

class _Transfers extends StatelessWidget {
  const _Transfers(this.hub);
  final FilesHub hub;

  static String _left(Job j) {
    if (j.speed <= 0) return '';
    final s = (j.tally.allBytes - j.tally.bytes) ~/ j.speed;
    return s < 60 ? ', ${s < 5 ? 'a few' : s} seconds left' : s < 3600 ? ', ${(s / 60).ceil()} min left' : ', ${(s / 3600).toStringAsFixed(1)} h left';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([hub.jobs, hub]),
      builder: (context, _) {
        final c = Leaf.of(context), all = hub.jobs.value.reversed.toList(), error = Theme.of(context).colorScheme.error;
        if (all.isEmpty) return const Empty('No transfers', 'Copy files in one folder and paste them in another, on any device. Their progress appears here.');
        return ListView(padding: _edge, children: [
          if (all.any((j) => j.over))
            Align(alignment: Alignment.centerRight, child: TextButton(onPressed: hub.clearJobs, child: const Text('Clear finished'))),
          for (final j in all)
            _Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(j.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('${j.move ? 'Move' : 'Copy'} from ${hub.deviceName(j.from)} to ${hub.deviceName(j.to)}, ${j.folder}${j.direct ? ', directly' : ''}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: c.muted)),
                    ]),
                  ),
                  if (j.state == JobState.running || j.state == JobState.queued) IconButton(tooltip: 'Pause', onPressed: () => hub.steer(j, 'pause'), icon: const Icon(Icons.pause)),
                  if (j.state == JobState.paused || j.state == JobState.waiting || j.state == JobState.failed)
                    IconButton(tooltip: j.state == JobState.failed ? 'Try again' : 'Go on', onPressed: () => hub.steer(j, 'resume'), icon: Icon(j.state == JobState.failed ? Icons.refresh : Icons.play_arrow)),
                  if (!j.over) IconButton(tooltip: 'Cancel', onPressed: () => hub.steer(j, 'cancel'), icon: const Icon(Icons.close)),
                  if (j.state == JobState.done) Padding(padding: const EdgeInsets.all(8), child: Icon(Icons.check, color: c.accent)),
                ]),
                if (!j.over)
                  LinearProgressIndicator(
                      value: j.tally.allBytes == 0 ? (j.state == JobState.running ? null : 0) : (j.tally.bytes / j.tally.allBytes).clamp(0, 1), borderRadius: BorderRadius.circular(3), backgroundColor: c.line),
                Text(
                    switch (j.state) {
                      JobState.queued => 'Waits for its turn',
                      JobState.running => j.tally.allFiles == 0
                          ? 'Looking at the files'
                          : '${sizeText(j.tally.bytes)} of ${sizeText(j.tally.allBytes)}, ${j.tally.files} of ${count(j.tally.allFiles, 'file')}${j.speed > 0 ? ', ${sizeText(j.speed)}/s' : ''}${_left(j)}',
                      JobState.paused => 'Paused at ${sizeText(j.tally.bytes)}',
                      JobState.waiting => '${j.problem} Goes on by itself.',
                      JobState.done => '${count(j.tally.files, 'file')}, ${sizeText(j.tally.allBytes)}${j.tally.skipped > 0 ? ', ${j.tally.skipped} were there already' : ''}',
                      JobState.failed => j.problem,
                    },
                    style: TextStyle(fontSize: 13, color: j.state == JobState.failed ? error : c.muted)),
                if (j.state == JobState.failed && j.tally.problems.length > 1)
                  for (final x in j.tally.problems.take(5)) Text(x, style: TextStyle(fontSize: 12, color: c.muted)),
              ]),
            ),
        ]);
      });
}

// Sharing

String get _every => Native.isPhone ? 'All storage' : 'All drives';

/// Turns sharing on, after the person read what that opens and for whom.
Future<void> askToShare(BuildContext context, FilesHub hub) async {
  final me = Native.isPhone ? 'phone' : 'PC';
  final all = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Share this $me?'),
      content: SizedBox(
          width: 380,
          child: Text('${Native.isPhone ? 'All storage of this phone, with its memory card,' : 'All drives of this PC'} can then be opened by every device that you connect, now or later. '
              'They can look and copy. You decide which of them may also change or delete files.\n\nYou can also choose only some ${Native.isPhone ? '' : 'drives or '}folders.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        OutlinedButton(onPressed: () => Navigator.pop(c, false), child: const Text('Choose myself')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text('Share ${_every.toLowerCase()}')),
      ],
    ),
  );
  if (all == null || !context.mounted) return;
  await hub.shareThis(all: all);
  if (!all && context.mounted) openTool(context, FileTool.sharing);
  // Android asks for this once. Without it there is nothing to share.
  if (!await Native.filesAllowed()) await Native.askFiles();
}

class _Sharing extends StatefulWidget {
  const _Sharing(this.hub);
  final FilesHub hub;
  @override
  State<_Sharing> createState() => _SharingState();
}

class _SharingState extends State<_Sharing> {
  FilesHub get hub => widget.hub;
  List<({String path, String name})> _drives = [];

  @override
  void initState() {
    super.initState();
    unawaited(hub.drives().then((d) => mounted ? setState(() => _drives = d) : null, onError: (Object e) => debugPrint('drives: $e')));
  }

  Future<void> _add() async {
    final s = await pickFolder(context, hub, title: 'Share a folder', ok: 'Share', anyDevice: false);
    if (s != null && mounted) hub.addShare(s.path, hub.nameOf(s));
  }

  void _remove(Share s) {
    hub.shares.remove(s);
    hub.saveShares();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([hub, hub.m]),
      builder: (context, _) {
        final c = Leaf.of(context), m = hub.m, on = m.on(Feature.sharing), all = hub.shareAll;
        Share? drive(String path) => hub.shares.where((s) => p.equals(s.path, path)).firstOrNull;
        return ListView(padding: _edge, children: [
          _Card(
            child: Row(spacing: 12, children: [
              Icon(Icons.folder_shared_outlined, color: c.accent),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(Feature.sharing.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                      !m.on(Feature.connect)
                          ? 'Needs "${Feature.connect.label}" in Settings.'
                          : on
                              ? 'Only your connected devices can open it, encrypted and on your own network.'
                              : 'Off. No other device can open a file here.',
                      style: TextStyle(fontSize: 13, color: c.muted)),
                ]),
              ),
              Switch(
                  value: on,
                  onChanged: !m.on(Feature.connect) ? null : (v) => v ? unawaited(askToShare(context, hub)) : unawaited(m.turn(Feature.sharing, false))),
            ]),
          ),
          if (on) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [ButtonSegment(value: true, label: Text(_every)), const ButtonSegment(value: false, label: Text('Only what I choose'))],
                    selected: {all},
                    onSelectionChanged: (v) => unawaited(hub.shareThis(all: v.single))),
              ),
            ),
            if (all)
              _Card(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(hub.openDrives.isEmpty ? 'No storage can be opened now.' : hub.openDrives.map((d) => d.name).join(', '), style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('New drives are added by themselves. The files of Windows or Android, and the clips and keys of Copyleaf, stay protected.', style: TextStyle(fontSize: 12, color: c.muted)),
                  _who(c, hub.access, hub.setAccess),
                ]),
              )
            else ...[
              if (_drives.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final d in _drives)
                      FilterChip(
                          label: Text(d.name),
                          selected: drive(d.path) != null,
                          onSelected: (v) => v ? hub.addShare(d.path, d.name) : _remove(drive(d.path)!)),
                  ]),
                ),
              for (final s in hub.shares)
                _Card(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(spacing: 12, children: [
                      Icon(s.whole ? Icons.storage_outlined : Icons.folder_outlined, color: c.accent),
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(s.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(s.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted)),
                      ])),
                      IconButton(tooltip: 'Stop sharing', onPressed: () => _remove(s), icon: const Icon(Icons.close)),
                    ]),
                    _who(c, (id) => s.access[id], (id, v) => hub.allow(s, id, v)),
                  ]),
                ),
              Align(alignment: Alignment.centerLeft, child: FilledButton.icon(onPressed: _add, icon: const Icon(Icons.add, size: 18), label: const Text('Add a folder'))),
            ],
          ],
        ]);
      });

  /// What each device may do.
  Widget _who(Leaf c, bool? Function(String id) now, void Function(String id, bool? change) set) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (hub.devices.isEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Connect a device first. Open Settings, then Sync.', style: TextStyle(color: c.muted))),
        for (final d in hub.devices)
          Row(children: [
            Icon(d.isPhone ? Icons.smartphone : Icons.desktop_windows_outlined, size: 18, color: c.muted),
            const SizedBox(width: 10),
            Expanded(child: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
            DropdownButton<int>(
              value: switch (now(d.peerId ?? d.id)) { null => 0, false => 1, true => 2 },
              underline: const SizedBox(),
              borderRadius: BorderRadius.circular(10),
              style: DefaultTextStyle.of(context).style,
              items: const [
                DropdownMenuItem(value: 0, child: Text('No access')),
                DropdownMenuItem(value: 1, child: Text('Can look and copy')),
                DropdownMenuItem(value: 2, child: Text('Can change')),
              ],
              onChanged: (v) => set(d.peerId ?? d.id, switch (v) { 1 => false, 2 => true, _ => null }),
            ),
          ]),
      ]);
}
// Folder sync

class _Syncs extends StatelessWidget {
  const _Syncs(this.hub);
  final FilesHub hub;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([hub, hub.syncs]),
      builder: (context, _) {
        final c = Leaf.of(context), minutes = hub.budget.syncMinutes;
        return ListView(padding: _edge, children: [
          _hint(
              context,
              'Keeps a folder here and a folder on another device in step. ${minutes == 0 ? 'It runs only when you choose Sync now.' : 'It looks every $minutes minutes, and when the device connects.'} What is deleted or replaced goes to the bin.'),
          for (final s in hub.syncs.value)
            _Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${p.basename(s.local)} and ${s.remoteName}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('${s.way.label}, with ${hub.deviceName(s.device)}', style: TextStyle(fontSize: 13, color: c.muted)),
                    ]),
                  ),
                  Switch(value: s.on, onChanged: (v) => hub.steerSync(s, v ? 'on' : 'off')),
                ]),
                if (s.running) const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: LinearProgressIndicator()),
                Row(children: [
                  Expanded(child: Text('${s.note}${s.last > 0 && !s.running ? '. Last time ${ago(s.last)}' : ''}', style: TextStyle(fontSize: 13, color: s.asks > 0 ? Theme.of(context).colorScheme.error : c.muted))),
                  if (s.asks > 0)
                    TextButton(
                        onPressed: () async {
                          if (await confirm(context, 'Delete ${count(s.asks, 'file')} on the other side too?', 'They go to the bin there, so you can still put them back.', 'Go on')) hub.steerSync(s, 'sure');
                        },
                        child: const Text('Check')),
                  TextButton(onPressed: s.running ? null : () => hub.steerSync(s, 'now'), child: const Text('Sync now')),
                  IconButton(
                      tooltip: 'Remove',
                      onPressed: () async {
                        if (await confirm(context, 'Stop keeping them in step?', 'Both folders keep the files that they have now.', 'Remove')) hub.steerSync(s, 'remove');
                      },
                      icon: const Icon(Icons.delete_outline, size: 20)),
                ]),
              ]),
            ),
          Align(alignment: Alignment.centerLeft, child: FilledButton.icon(onPressed: () => showDialog<void>(context: context, builder: (_) => _NewSync(hub)), icon: const Icon(Icons.add, size: 18), label: const Text('Add two folders'))),
        ]);
      });
}

class _NewSync extends StatefulWidget {
  const _NewSync(this.hub);
  final FilesHub hub;
  @override
  State<_NewSync> createState() => _NewSyncState();
}

class _NewSyncState extends State<_NewSync> {
  Spot? _here, _there;
  SyncWay _way = SyncWay.both;

  @override
  Widget build(BuildContext context) {
    final hub = widget.hub, c = Leaf.of(context);
    Widget pick(String title, Spot? s, Future<void> Function() run) => OutlinedButton(
        onPressed: run,
        child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(s == null ? title : hub.wayTo(s), maxLines: 2, overflow: TextOverflow.ellipsis))));
    final open = hub.devices.where((d) => d.filesPort != null).toList();
    return AlertDialog(
      title: const Text('Keep two folders in step'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
          pick('Choose a folder here', _here, () async {
            final s = await pickFolder(context, hub, title: 'The folder here', anyDevice: false);
            if (s != null && mounted) setState(() => _here = s);
          }),
          if (open.isEmpty) Text('No connected device shares a folder now.', style: TextStyle(color: c.muted)),
          for (final d in open)
            if (_there == null || _there!.device == (d.peerId ?? d.id))
              pick('Choose a folder on ${d.name}', _there, () async {
                final s = await pickFolder(context, hub, title: 'The folder on ${d.name}', device: d.peerId ?? d.id, anyDevice: false, change: false);
                if (s != null && mounted) setState(() => _there = s);
              }),
          DropdownButton<SyncWay>(
            value: _way,
            isExpanded: true,
            underline: const SizedBox(),
            borderRadius: BorderRadius.circular(10),
            style: DefaultTextStyle.of(context).style,
            items: [for (final w in SyncWay.values) DropdownMenuItem(value: w, child: Text(w.label))],
            onChanged: (v) => setState(() => _way = v!),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
            onPressed: _here == null || _there == null
                ? null
                : () => attempt(context, () async {
                      final there = _there!, nav = Navigator.of(context);
                      if (_way != SyncWay.here && !hub.canChange(there)) throw FileProblem('The other device lets you only look at this folder. Choose the backup to this device, or allow changes there.');
                      await hub.call(null, 'addSync', {'local': _here!.path, 'device': there.device, 'remote': there.path, 'remoteName': hub.nameOf(there), 'way': _way.name});
                      nav.pop();
                    }),
            child: const Text('Start')),
      ],
    );
  }
}

/// A folder that a tool works on, and the button that starts it.
class _Choose extends StatelessWidget {
  const _Choose(this.hub, this.spot, {required this.onSpot, required this.start, required this.busy, required this.onStart, required this.onStop, this.now});
  final FilesHub hub;
  final Spot? spot;
  final void Function(Spot s) onSpot;
  final String start;
  final bool busy;
  final VoidCallback onStart, onStop;
  final String? now;

  @override
  Widget build(BuildContext context) => _Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
          Row(spacing: 10, children: [
            Expanded(child: Text(spot == null ? 'No folder chosen' : hub.wayTo(spot!), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
            OutlinedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final s = await pickFolder(context, hub, title: 'Choose a drive or folder', change: false);
                        if (s != null) onSpot(s);
                      },
                child: const Text('Choose')),
            FilledButton(onPressed: busy ? onStop : spot == null ? null : onStart, child: Text(busy ? 'Stop' : start)),
          ]),
          if (busy) const LinearProgressIndicator(),
          if (now != null) Text(now!, style: TextStyle(fontSize: 13, color: Leaf.of(context).muted)),
        ]),
      );
}

// Duplicates

class _Duplicates extends StatefulWidget {
  const _Duplicates(this.hub);
  final FilesHub hub;
  @override
  State<_Duplicates> createState() => _DuplicatesState();
}

class _DuplicatesState extends State<_Duplicates> {
  Spot? _spot;
  Stop? _stop;
  String? _now;
  List<({int size, List<FileEntry> files})>? _groups;
  final _marked = <String>{};

  @override
  void dispose() {
    _stop?.call();
    super.dispose();
  }

  Future<void> _start() async {
    final stop = _stop = Stop(), s = _spot!;
    setState(() {
      _groups = null;
      _marked.clear();
      _now = 'Looking at the files';
    });
    try {
      final r = await widget.hub.call(s.device, 'dupes', {'path': s.path}, stop: stop, progress: (v) {
        final part = (v['part']! as num).toDouble();
        if (mounted && _stop == stop) setState(() => _now = part > 0 ? 'Comparing what is in them, ${(part * 100).round()}%' : 'Looked at ${v['seen']} files');
      }) as Map;
      if (!mounted || _stop != stop) return;
      setState(() {
        _groups = [
          for (final g in (r['groups']! as List).cast<Map<Object?, Object?>>()) (size: g['size']! as int, files: [for (final j in g['files']! as List) FileEntry.fromJson(j as Map)])
        ];
        _now = null;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _now = stop.stopped ? 'Stopped' : '${FileProblem.from(e)}');
    }
    if (mounted) setState(() => _stop = null);
  }

  /// Marks every copy but one.
  void _mark({required bool newest}) => setState(() {
        _marked.clear();
        for (final g in _groups!) {
          final by = [...g.files]..sort((a, b) => newest ? b.modified - a.modified : a.modified - b.modified);
          _marked.addAll(by.skip(1).map((e) => e.name));
        }
      });

  Future<void> _delete() async {
    final names = _marked.toList(), s = _spot!;
    if (!await confirm(context, 'Delete ${count(names.length, 'copy').replaceAll('copys', 'copies')}?', 'They go to the bin. One of each stays.', 'Delete') || !mounted) return;
    var failed = 0;
    await waitFor(context, 'Deleting', (stop) async {
      for (final n in names) {
        stop.check();
        try {
          await widget.hub.call(s.device, 'delete', {'path': widget.hub.below(s, n).path});
          _marked.remove(n);
          for (final g in _groups!) {
            g.files.removeWhere((e) => e.name == n);
          }
        } on Object {
          failed++;
        }
      }
    });
    if (!mounted) return;
    setState(() => _groups!.removeWhere((g) => g.files.length < 2));
    widget.hub.m.say(failed == 0 ? 'Moved to the bin' : "${count(failed, 'file')} couldn't be deleted");
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), groups = _groups, hub = widget.hub;
    final extra = groups?.fold(0, (n, g) => n + g.size * (g.files.length - 1)) ?? 0;
    final free = groups?.fold(0, (n, g) => n + g.size * g.files.where((e) => _marked.contains(e.name)).length) ?? 0;
    final change = _spot != null && hub.canChange(_spot!);
    return Column(children: [
      Expanded(
        child: ListView.builder(
          padding: _edge,
          itemCount: (groups?.length ?? 0) + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _hint(context, 'Finds files with exactly the same contents, also under different names.'),
                _Choose(hub, _spot, onSpot: (s) => setState(() {
                          _spot = s;
                          _groups = null;
                          _marked.clear();
                        }), start: 'Find', busy: _stop != null, onStart: _start, onStop: () => _stop?.call(), now: _now),
                if (groups != null && groups.isEmpty) const SizedBox(height: 260, child: Empty('No duplicates', 'Every file in this folder is different.')),
                if (groups != null && groups.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Text('${count(groups.length, 'group')}, ${sizeText(extra)} could be free', style: const TextStyle(fontWeight: FontWeight.w700)),
                      TextButton(onPressed: () => _mark(newest: true), child: const Text('Keep the newest')),
                      TextButton(onPressed: () => _mark(newest: false), child: const Text('Keep the oldest')),
                      TextButton(onPressed: () => setState(_marked.clear), child: const Text('Mark nothing')),
                    ]),
                  ),
              ]);
            }
            final g = groups![i - 1];
            return _Card(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${g.files.length} times ${sizeText(g.size)}', style: TextStyle(fontSize: 13, color: c.muted)),
                for (final e in g.files)
                  CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _marked.contains(e.name),
                      // One of each always stays.
                      onChanged: !_marked.contains(e.name) && g.files.where((x) => !_marked.contains(x.name)).length < 2
                          ? null
                          : (v) => setState(() => v! ? _marked.add(e.name) : _marked.remove(e.name)),
                      title: Text(e.name.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${e.name.contains('/') ? '${e.name.substring(0, e.name.lastIndexOf('/'))}, ' : ''}${when(e.modified)}', maxLines: 1, overflow: TextOverflow.ellipsis)),
              ]),
            );
          },
        ),
      ),
      if (_marked.isNotEmpty)
        Container(
          color: c.panel,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Row(children: [
            Expanded(child: Text('${_marked.length} marked, ${sizeText(free)}')),
            FilledButton(onPressed: change ? _delete : null, child: Text(change ? 'Delete' : 'You can only look here')),
          ]),
        ),
    ]);
  }
}

// The bin

class _Bin extends StatefulWidget {
  const _Bin(this.hub);
  final FilesHub hub;
  @override
  State<_Bin> createState() => _BinState();
}

class _BinState extends State<_Bin> {
  String? _device;
  List<({String id, String path, int at, FileEntry entry})>? _all;
  String? _problem;
  final _marked = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final device = _device;
    try {
      final r = await widget.hub.call(device, 'bin', {}) as List;
      if (!mounted || device != _device) return;
      setState(() {
        _problem = null;
        _all = [for (final b in r.cast<Map<Object?, Object?>>()) (id: b['id']! as String, path: b['path']! as String, at: b['at']! as int, entry: FileEntry.fromJson(b['entry']! as Map))];
        _marked.retainAll({for (final b in _all!) b.id});
      });
    } on Object catch (e) {
      if (mounted) setState(() => _problem = '${FileProblem.from(e)}');
    }
  }

  Future<void> _do(String op, List<String> ids) async {
    if (op == 'erase' && !await confirm(context, 'Delete ${count(ids.length, 'item')} for good?', "This can't be undone.", 'Delete')) return;
    if (!mounted) return;
    await attempt(context, () => waitFor(context, op == 'erase' ? 'Deleting' : 'Putting back', (stop) => widget.hub.call(_device, op, {'ids': ids}, stop: stop)));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), all = _all, hub = widget.hub, open = hub.devices.where((d) => d.filesPort != null).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Row(spacing: 8, children: [
          if (open.isNotEmpty)
            DropdownButton<String?>(
              value: _device,
              underline: const SizedBox(),
              borderRadius: BorderRadius.circular(10),
              style: DefaultTextStyle.of(context).style,
              items: [DropdownMenuItem(value: null, child: Text(hub.deviceName(null))), for (final d in open) DropdownMenuItem(value: d.peerId ?? d.id, child: Text(d.name))],
              onChanged: (v) {
                setState(() {
                  _device = v;
                  _all = null;
                  _marked.clear();
                });
                _load();
              },
            ),
          Expanded(child: Text('Kept for ${hub.binDays} days', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.muted))),
          TextButton(onPressed: all == null || all.isEmpty ? null : () => _do('erase', [for (final b in all) b.id]), child: const Text('Empty the bin')),
        ]),
      ),
      Expanded(
        child: _problem != null
            ? Empty("The bin can't be opened", _problem!)
            : all == null
                ? const Center(child: CircularProgressIndicator())
                : all.isEmpty
                    ? const Empty('The bin is empty', 'What you delete in Files waits here, so that a mistake is easy to undo.')
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: all.length,
                        itemBuilder: (_, i) {
                          final b = all[i];
                          return CheckboxListTile(
                              controlAffinity: ListTileControlAffinity.leading,
                              value: _marked.contains(b.id),
                              onChanged: (v) => setState(() => v! ? _marked.add(b.id) : _marked.remove(b.id)),
                              secondary: Icon(fileIcon(b.entry.kind), color: c.muted),
                              title: Text(b.entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text('${b.entry.dir ? '' : '${sizeText(b.entry.size)}, '}deleted ${ago(b.at)}, from ${hub.nameOf(hub.parentOf((device: _device, path: b.path)) ?? (device: _device, path: ''))}',
                                  maxLines: 1, overflow: TextOverflow.ellipsis));
                        }),
      ),
      if (_marked.isNotEmpty)
        Container(
          color: c.panel,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Row(spacing: 10, children: [
            Expanded(child: Text('${_marked.length} marked')),
            OutlinedButton(onPressed: () => _do('erase', _marked.toList()), child: const Text('Delete for good')),
            FilledButton(onPressed: () => _do('restore', _marked.toList()), child: const Text('Put back')),
          ]),
        ),
    ]);
  }
}
