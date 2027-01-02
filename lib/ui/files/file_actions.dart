import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p show extension;

import '../../app_model.dart';
import '../../core/features.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/disk.dart' show IfExists;
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../files/pane.dart';
import '../../platform/native.dart';
import '../common.dart';
import '../theme.dart';
import '../workspace.dart';
import 'drag.dart';
import 'files_page.dart';
import 'pick_folder.dart';
import 'preview.dart';

IconData fileIcon(FileKind k) => switch (k) {
      FileKind.folder => Icons.folder,
      FileKind.picture => Icons.image_outlined,
      FileKind.video => Icons.movie_outlined,
      FileKind.audio => Icons.music_note_outlined,
      FileKind.document => Icons.description_outlined,
      FileKind.archive => Icons.folder_zip_outlined,
      FileKind.app => Icons.widgets_outlined,
      FileKind.other => Icons.insert_drive_file_outlined,
    };

String when(int ms) {
  if (ms <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${dayName(t)} ${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';
}

String count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// Shows that something takes a while, and lets the person stop it. Null when they did.
Future<T?> waitFor<T>(BuildContext context, String title, Future<T> Function(Stop stop) work) async {
  final stop = Stop(), nav = Navigator.of(context, rootNavigator: true);
  var open = true;
  final late = Timer(const Duration(milliseconds: 250), () {
    if (!open || !context.mounted) return;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(title),
          content: const SizedBox(width: 320, child: LinearProgressIndicator()),
          actions: [TextButton(onPressed: stop.call, child: const Text('Cancel'))],
        ),
      ),
    ));
  });
  try {
    return await work(stop);
  } on Object catch (e) {
    final f = FileProblem.from(e);
    if (stop.stopped || f.kind == 'stopped') return null;
    throw f;
  } finally {
    open = false;
    late.isActive ? late.cancel() : nav.pop();
  }
}

/// What can be done with files, the same on a PC and a phone.
class FileActions {
  FileActions(this.context, this.pane, {this.other});
  final BuildContext context;
  final Pane pane;

  /// The list on the other side.
  final Pane? other;
  FilesHub get hub => pane.hub;
  AppModel get m => hub.m;
  bool get canChange => hub.canChange(pane.spot);

  /// The files that Windows had for pasting when the person last copied here.
  static String _seen = '';

  Future<void> open(FileEntry e) async {
    final s = hub.below(pane.spot, e.name);
    if (e.dir) return pane.onChange == null ? pane.go(s) : m.tabs ? openInTab(s) : unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FilesTab(s))));
    if (e.kind == FileKind.picture || isText(e.name)) {
      final files = pane.entries.where((x) => x.kind == FileKind.picture).toList();
      return openPage(context, id: ('preview', s), title: s.path.split(RegExp(r'[/\\]')).last, icon: fileIcon(e.kind),
          page: (_) => PreviewPage(hub, folder: pane.spot, entry: e, others: e.kind == FileKind.picture ? files : [e]));
    }
    await openOutside(e);
  }

  /// Opens a file in the program that the device uses for it.
  Future<void> openOutside(FileEntry e) => attempt(context, () async {
        final path = await waitFor(context, 'Getting ${e.name.split('/').last}', (stop) => hub.here(hub.below(pane.spot, e.name), e, stop: stop));
        if (path != null && !await Native.openFile(path)) m.say('No app can open this file');
      });

  Future<void> hold(List<FileEntry> what, {required bool move}) async {
    if (what.isEmpty) return;
    final h = hub.held.value = pane.hold(what, move: move);
    if (Native.isWindows) {
      // So that it can also be pasted in other programs.
      if (pane.spot.device == null && !move) await Native.writeClipboard({'files': utf8.encode([for (final x in h.paths) x.path].join('\n'))});
      _seen = await _clipboard();
    }
    m.say('${count(what.length, 'item')} ready. Open a folder and choose Paste.');
  }

  static Future<String> _clipboard() async {
    try {
      final f = (await Native.readClipboard())['files'];
      return f == null ? '' : utf8.decode(f);
    } on Exception {
      return '';
    }
  }

  Future<void> paste() async {
    var what = hub.held.value;
    if (Native.isWindows) {
      final now = await _clipboard();
      if (now.isNotEmpty && now != _seen) {
        final paths = now.split('\n').where((x) => x.isNotEmpty).toList();
        what = await heldFrom(hub, paths);
      }
    }
    if (what == null) return m.say('Copy something first');
    if (await send(what, pane.spot) && what.move) hub.held.value = null;
  }

  /// Copies or moves [what] into [to], and asks when something has the same name there.
  Future<bool> send(Held what, Spot to) async {
    var sent = false;
    await attempt(context, () async {
      if (to.path.isEmpty) throw FileProblem('Open a folder first.');
      if (!hub.canChange(to)) throw FileProblem('You can look at this folder, but not change it.');
      var policy = IfExists.keepBoth;
      final source = hub.parentOf((device: what.from.device, path: what.paths.first.path));
      if (source == to) {
        if (what.move) return;
      } else {
        final there = {for (final e in await hub.list(to)) e.name.toLowerCase()};
        final same = what.paths.where((x) => there.contains(x.name.toLowerCase())).toList();
        if (same.isNotEmpty) {
          if (!context.mounted) return;
          final v = await showDialog<IfExists>(context: context, builder: (_) => _SameName(same.length == 1 ? '"${same.single.name}" is there already' : '${same.length} items are there already'));
          if (v == null) return;
          policy = v;
        }
      }
      sent = await hub.send(what, to, policy);
      m.say(sent ? '${what.move ? 'Moving' : 'Copying'} ${count(what.paths.length, 'item')} to ${hub.nameOf(to)}' : 'Everything is there already');
    });
    return sent;
  }

  Future<void> sendTo(List<FileEntry> what, {required bool move}) async {
    final held = pane.hold(what, move: move);
    final to = await pickFolder(context, hub, title: move ? 'Move to' : 'Copy to', ok: move ? 'Move here' : 'Copy here');
    if (to != null) await send(held, to);
  }

  Future<void> delete(List<FileEntry> what, {bool forever = false}) async {
    if (what.isEmpty) return;
    final name = what.length == 1 ? '"${what.single.name.split('/').last}"' : count(what.length, 'item');
    final ok = forever
        ? await confirm(context, 'Delete $name for good?', "This can't be undone.", 'Delete')
        : await confirm(context, 'Delete $name?', 'It goes to the bin on ${hub.deviceName(pane.spot.device)}. You can put it back for ${hub.binDays} days.', 'Delete');
    if (!ok || !context.mounted) return;
    await attempt(context, () async {
      await pane.each(what, 'delete', {'forever': forever});
      m.say(forever ? 'Deleted' : 'Moved to the bin');
    });
  }

  Future<void> rename(FileEntry e) async {
    final old = e.name.split('/').last;
    final name = await askText(context, 'Rename', value: old, ok: 'Rename');
    if (name == null || name == old || !context.mounted) return;
    await attempt(context, () => pane.rename(e, name));
  }

  Future<void> newFolder() async {
    final name = await askText(context, 'New folder', hint: 'Name', ok: 'Create');
    if (name == null || !context.mounted) return;
    await attempt(context, () => pane.makeFolder(name));
  }

  Future<void> properties(FileEntry e) =>
      showDialog<void>(context: context, builder: (_) => _Properties(hub, hub.below(pane.spot, e.name), e));

  void share(FileEntry e) {
    final s = hub.addShare(hub.below(pane.spot, e.name).path, e.name.split('/').last);
    if (s != null) openTool(context, FileTool.sharing);
  }

  void openInTab(Spot s) => openPage(context, id: ('files', UniqueKey()), title: hub.nameOf(s), icon: Icons.folder_outlined, page: (_) => FilesTab(s));

  /// Everything that fits [what], for a menu. Null is a line between groups.
  List<({String name, IconData icon, String keys, VoidCallback run})?> menu(List<FileEntry> what) {
    final one = what.length == 1 ? what.single : null, local = pane.spot.device == null, change = canChange;
    ({String name, IconData icon, String keys, VoidCallback run}) item(String name, IconData icon, VoidCallback run, [String keys = '']) => (name: name, icon: icon, keys: keys, run: run);
    return [
      if (one != null) item('Open', Icons.open_in_browser, () => open(one), m.keyLabel(Hotkey.openFile)),
      if (one != null && one.dir && m.tabs) item('Open in a new tab', Icons.tab, () => openInTab(hub.below(pane.spot, one.name))),
      if (one != null && !one.dir) item('Open in its app', Icons.open_in_new, () => openOutside(one)),
      if (one != null && pane.query != null)
        item('Show in its folder', Icons.folder_open, () {
          final s = hub.parentOf(hub.below(pane.spot, one.name));
          if (s != null) pane.go(s).then((_) => pane.select(one.name.split('/').last));
        }),
      null,
      item('Copy', Icons.copy, () => hold(what, move: false), m.keyLabel(Hotkey.copy)),
      if (change) item('Cut', Icons.content_cut, () => hold(what, move: true), m.keyLabel(Hotkey.cut)),
      item('Copy to…', Icons.drive_file_move_outline, () => sendTo(what, move: false)),
      if (change) item('Move to…', Icons.drive_file_move_outlined, () => sendTo(what, move: true)),
      if (other case final o? when o.spot.path.isNotEmpty) item('Copy to the other side', Icons.compare_arrows, () => send(pane.hold(what, move: false), o.spot), 'F8'),
      null,
      if (one != null && change) item('Rename', Icons.drive_file_rename_outline, () => rename(one), m.keyLabel(Hotkey.rename)),
      if (change) item('Delete', Icons.delete_outline, () => delete(what), m.keyLabel(Hotkey.delete)),
      if (change) item('Delete for good', Icons.delete_forever_outlined, () => delete(what, forever: true), 'Shift + Del'),
      null,
      if (one != null && one.dir) item('Calculate the size', Icons.data_usage, () => attempt(context, () => pane.countNow(one))),
      if (one != null && one.dir && local && m.on(Feature.sharing) && !hub.shareAll) item('Share with my devices', Icons.folder_shared_outlined, () => share(one)),
      if (one != null && local && Native.isWindows) item('Show in Windows Explorer', Icons.folder_open, () => Native.showInFolder(hub.below(pane.spot, one.name).path)),
      if (one != null) item('Properties', Icons.info_outline, () => properties(one)),
    ];
  }
}

class _SameName extends StatelessWidget {
  const _SameName(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
            for (final v in IfExists.values) OutlinedButton(onPressed: () => Navigator.pop(context, v), child: Text(v.label, textAlign: TextAlign.center)),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      );
}

class _Properties extends StatefulWidget {
  const _Properties(this.hub, this.spot, this.entry);
  final FilesHub hub;
  final Spot spot;
  final FileEntry entry;
  @override
  State<_Properties> createState() => _PropertiesState();
}

class _PropertiesState extends State<_Properties> {
  final _stop = Stop();
  Map<Object?, Object?>? _size;
  String? _problem;

  @override
  void initState() {
    super.initState();
    if (!widget.entry.dir) return;
    void take(Map<Object?, Object?> v) => mounted ? setState(() => _size = v) : null;
    widget.hub.call(widget.spot.device, 'size', {'path': widget.spot.path, 'fresh': true}, stop: _stop, progress: take).then((v) => take(v! as Map),
        onError: (Object e) => mounted ? setState(() => _problem = '${FileProblem.from(e)}') : null);
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry, c = Leaf.of(context), s = _size, up = widget.hub.parentOf(widget.spot);
    Widget row(String name, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 92, child: Text(name, style: TextStyle(color: c.muted))),
            Expanded(child: SelectableText(value)),
          ]),
        );
    return AlertDialog(
      title: Row(spacing: 12, children: [Icon(fileIcon(e.kind), color: c.accent), Expanded(child: Text(e.name.split('/').last, maxLines: 2, overflow: TextOverflow.ellipsis))]),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          row('Kind', e.dir ? 'Folder' : '${e.kind.label}${p.extension(e.name).isEmpty ? '' : ', ${p.extension(e.name).substring(1).toUpperCase()}'}'),
          row('Device', widget.hub.deviceName(widget.spot.device)),
          if (up != null) row('Folder', widget.hub.wayTo(up)),
          row('Size', _problem ?? (e.dir ? (s == null ? 'Counting' : sizeText(s['size']! as int)) : '${sizeText(e.size)}${e.size < 1024 ? '' : ' (${e.size} bytes)'}')),
          if (e.dir && s != null) row('Contains', '${count(s['files']! as int, 'file')}, ${count(s['folders']! as int, 'folder')}'),
          if (s?['skipped'] case final int n when n > 0) row('Closed', '${count(n, 'folder')} that Copyleaf may not open'),
          if (e.modified > 0) row('Changed', when(e.modified)),
        ]),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
