import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../files/copier.dart' show sizeText;
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../files/pane.dart';
import '../../platform/native.dart';
import '../common.dart';
import '../theme.dart';
import 'browser.dart' show showFileMenu, showFileSheet;
import 'drag.dart';
import 'file_actions.dart';
import 'pick_folder.dart';

/// A file or folder in the tree.
class _Node {
  _Node(this.entry, this.parent, {this.files = 0});

  /// Its name is the way from the folder that was analyzed.
  FileEntry entry;
  final _Node? parent;
  int files;
  int get size => entry.size;
  List<_Node>? children;
  bool open = false, loading = false;
  int get depth => parent == null ? 0 : parent!.depth + 1;
}

/// What fills a drive or a folder, on any device: as a tree with the largest first, by kind, and
/// the largest files. Everything can be changed right there.
class StorageView extends StatefulWidget {
  const StorageView(this.hub, {super.key});
  final FilesHub hub;
  @override
  State<StorageView> createState() => StorageViewState();
}

enum _Show { tree, kinds, files }

class StorageViewState extends State<StorageView> {
  FilesHub get hub => widget.hub;
  List<(String? device, Root root)> _places = [];
  Spot? _spot;
  Stop? _stop;
  Map<Object?, Object?>? _result;
  String? _now;
  _Show _show = _Show.tree;
  List<FileEntry> _big = [];
  _Node? _top;

  /// Selects, copies, renames and deletes, as in a list of files.
  Pane? _pane;
  final _focus = FocusNode();
  String _connected = '';

  @override
  void initState() {
    super.initState();
    hub.addListener(_devices);
    hub.ended.addListener(_ended);
    _devices();
  }

  @override
  void dispose() {
    hub.removeListener(_devices);
    hub.ended.removeListener(_ended);
    _stop?.call();
    _pane?.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _devices() {
    final now = [for (final d in hub.devices) if (d.filesPort != null) d.peerId ?? d.id];
    if (_places.isNotEmpty && now.join() == _connected) return;
    _connected = now.join();
    unawaited(_findPlaces(now));
  }

  Future<void> _findPlaces(List<String> devices) async {
    final out = <(String?, Root)>[];
    for (final d in [null, ...devices]) {
      try {
        out.addAll([for (final r in await hub.roots(d)) if (!r.usual) (d, r)]);
      } on Object {
        // It went away. The others still count.
      }
    }
    if (mounted) setState(() => _places = out);
  }

  void _ended() {
    final j = hub.ended.value;
    if (j != null && _spot != null && (j.to == _spot!.device || j.move && j.from == _spot!.device)) unawaited(_refresh());
  }

  Future<void> start(Spot s) async {
    _stop?.call();
    final stop = _stop = Stop();
    _pane?.dispose();
    setState(() {
      _spot = s;
      _result = _top = _pane = null;
      _now = 'Looking at the files';
    });
    try {
      final r = await hub.call(s.device, 'analyze', {'path': s.path}, stop: stop, progress: (v) {
        if (mounted && _stop == stop) setState(() => _now = '${count(v['files']! as int, 'file')}, ${sizeText(v['size']! as int)} so far');
      }) as Map;
      if (!mounted || _stop != stop) return;
      final top = _Node(FileEntry('', dir: true, size: r['size'] as int), null, files: r['files'] as int)..open = true;
      await _load(top);
      if (!mounted || _stop != stop) return;
      setState(() {
        _result = r;
        _top = top;
        _big = [for (final j in r['big']! as List) FileEntry.fromJson(j as Map)];
        _pane = Pane.still(hub, s, onChange: _refresh);
        _now = null;
      });
    } on Object catch (e) {
      if (mounted && _stop == stop) setState(() => _now = stop.stopped ? 'Stopped' : '${FileProblem.from(e)}');
    }
    if (mounted && _stop == stop) setState(() => _stop = null);
  }

  Future<void> _load(_Node n) async {
    // Those that are open add up by themselves, from what is in them.
    final known = [for (final x in n.children ?? const <_Node>[]) if (x.children != null) x.entry.name.split('/').last];
    final r = await hub.call(_spot!.device, 'branch', {'path': hub.below(_spot!, n.entry.name).path, 'known': known}) as Map;
    final counts = (r['files']! as Map).cast<String, int>(), before = {for (final x in n.children ?? const <_Node>[]) x.entry.name: x};
    final prefix = n.entry.name.isEmpty ? '' : '${n.entry.name}/';
    n.children = [
      for (final j in r['entries']! as List)
        () {
          final e = FileEntry.fromJson(j as Map), name = '$prefix${e.name}';
          final now = FileEntry(name, dir: e.dir, size: e.size, modified: e.modified, hidden: e.hidden, link: e.link), old = before[name];
          final x = old != null && old.entry.dir == e.dir ? (old..entry = now) : _Node(now, n);
          return x..files = e.dir ? counts[e.name] ?? 0 : 1;
        }()
    ];
    _sum(n);
  }

  /// The sizes of the folders above follow from what is in them.
  void _sum(_Node n) {
    for (_Node? x = n; x != null && x.children != null; x = x.parent) {
      final all = x.children!..sort((a, b) => b.size == a.size ? Pane.natural(a.entry.name.toLowerCase(), b.entry.name.toLowerCase()) : b.size - a.size);
      final e = x.entry;
      x.entry = FileEntry(e.name, dir: true, size: all.fold(0, (s, c) => s + c.size), modified: e.modified, hidden: e.hidden);
      x.files = all.fold(0, (s, c) => s + c.files);
    }
  }

  bool _refreshing = false, _again = false;

  /// Reads the open folders again, after something in them changed.
  Future<void> _refresh() async {
    final top = _top;
    if (top == null) return;
    if (_refreshing) {
      _again = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _again = false;
        Future<void> look(_Node n) async {
          try {
            await _load(n);
          } on FileProblem {
            return; // It is gone. Its parent knows.
          }
          for (final x in [...n.children!]) {
            if (x.children != null) await look(x);
          }
        }

        await look(top);
      } while (_again && mounted);
      if (!mounted || _top != top) return;
      final gone = <FileEntry>[];
      for (final e in _big) {
        final still = await hub.call(_spot!.device, 'stat', {'path': hub.below(_spot!, e.name).path}).catchError((Object _) => null);
        if (still == null) gone.add(e);
      }
      if (!mounted) return;
      final there = {for (final n in _rows()) n.entry.name};
      _pane?.selected.retainAll(there);
      setState(() => _big = [for (final e in _big) if (!gone.contains(e)) e]);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _toggle(_Node n) async {
    if (n.open || n.children != null) return setState(() => n.open = !n.open);
    setState(() => n.loading = true);
    await attempt(context, () => _load(n));
    if (!mounted) return;
    setState(() {
      n.loading = false;
      n.open = n.children != null;
    });
  }

  /// Everything that is visible now, from the top down.
  List<_Node> _rows() {
    final out = <_Node>[];
    void add(_Node n) {
      for (final x in n.children ?? const <_Node>[]) {
        out.add(x);
        if (x.open) add(x);
      }
    }

    if (_top != null) add(_top!);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), r = _result, spot = _spot;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final (device, root) in _places)
            ChoiceChip(
                avatar: Icon(device == null ? Icons.storage_outlined : Icons.devices_outlined, size: 17),
                label: Text('${device == null ? '' : '${hub.deviceName(device)}: '}${root.name}${root.total == null ? '' : ', ${sizeText(root.total! - root.free!)} used'}'),
                selected: spot == (device: device, path: root.path),
                onSelected: (_) => start((device: device, path: root.path))),
          OutlinedButton(
              onPressed: () async {
                final s = await pickFolder(context, hub, title: 'Analyze a folder', ok: 'Analyze', change: false);
                if (s != null && mounted) await start(s);
              },
              child: const Text('Choose a folder')),
        ]),
      ),
      if (_stop != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(spacing: 12, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 6, children: [const LinearProgressIndicator(), Text(_now ?? '', style: TextStyle(color: c.muted))])),
            OutlinedButton(onPressed: () => _stop?.call(), child: const Text('Stop')),
          ]),
        )
      else if (_now != null)
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(_now!, style: TextStyle(color: c.muted))),
      if (r == null)
        Expanded(child: _stop != null ? const SizedBox() : const Empty('See what fills your space', 'Choose a drive, or a folder that another device shares.'))
      else ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${hub.nameOf(spot!)}: ${sizeText(_top!.size)}, ${count(_top!.files, 'file')}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            SegmentedButton<_Show>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: _Show.tree, label: Text('Folders')),
                  ButtonSegment(value: _Show.kinds, label: Text('Kinds')),
                  ButtonSegment(value: _Show.files, label: Text('Largest files')),
                ],
                selected: {_show},
                onSelectionChanged: (v) => setState(() {
                      _show = v.single;
                      _pane!.clearSelection();
                    })),
            IconButton(tooltip: 'Analyze again', onPressed: () => start(spot), icon: const Icon(Icons.refresh)),
            if (r['skipped'] case final int n when n > 0) Text('${count(n, 'folder')} could not be opened', style: TextStyle(color: c.muted)),
          ]),
        ),
        Expanded(
            child: ListenableBuilder(
                listenable: _pane!,
                builder: (context, _) => switch (_show) {
                      _Show.kinds => _kinds(context, r),
                      _Show.tree => _list(context, [for (final n in _rows()) (n.entry, n)]),
                      _Show.files => _list(context, [for (final e in _big) (e, null)]),
                    })),
      ],
    ]);
  }

  // The tree, and the largest files

  Widget _list(BuildContext context, List<(FileEntry, _Node?)> rows) {
    final pane = _pane!, c = Leaf.of(context), phone = Native.isPhone;
    // What is selected may be deep in the tree, so the actions find it here.
    pane.entries = [for (final (e, _) in rows) e];
    final act = FileActions(context, pane), what = pane.chosen;
    final list = rows.isEmpty
        ? const Empty('Nothing here', 'This folder is empty.')
        : ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemExtent: phone ? 58 : 36,
            itemCount: rows.length,
            itemBuilder: (context, i) => _row(context, act, rows[i].$1, rows[i].$2));
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.delete): () => act.canChange ? act.delete(pane.chosen) : null,
        const SingleActivator(LogicalKeyboardKey.delete, shift: true): () => act.canChange ? act.delete(pane.chosen, forever: true) : null,
        const SingleActivator(LogicalKeyboardKey.f2): () => act.canChange && pane.chosen.length == 1 ? act.rename(pane.chosen.single) : null,
        const SingleActivator(LogicalKeyboardKey.keyC, control: true): () => act.hold(pane.chosen, move: false),
        const SingleActivator(LogicalKeyboardKey.keyX, control: true): () => act.canChange ? act.hold(pane.chosen, move: true) : null,
        const SingleActivator(LogicalKeyboardKey.escape): pane.clearSelection,
      },
      child: Focus(
        focusNode: _focus,
        child: Column(children: [
          Expanded(child: list),
          if (what.isNotEmpty)
            Container(
              color: c.panel,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(spacing: 8, children: [
                Expanded(child: Text('${what.length} selected, ${sizeText(what.fold(0, (n, e) => n + e.size))}')),
                IconButton(tooltip: 'Clear the selection', onPressed: pane.clearSelection, icon: const Icon(Icons.close)),
                if (act.canChange) ...[
                  OutlinedButton(onPressed: () => act.sendTo(what, move: true), child: const Text('Move to…')),
                  FilledButton(onPressed: () => act.delete(what), child: const Text('Delete')),
                ] else
                  const Text('You can only look here'),
              ]),
            ),
        ]),
      ),
    );
  }

  Widget _row(BuildContext context, FileActions act, FileEntry e, _Node? n) {
    final c = Leaf.of(context), pane = _pane!, phone = Native.isPhone, on = pane.selected.contains(e.name), cut = e.name.lastIndexOf('/');
    final whole = n?.parent?.size ?? _top!.size, part = whole == 0 ? 0.0 : (e.size / whole).clamp(0.0, 1.0), small = TextStyle(fontSize: 12, color: c.muted);
    final name = Text(e.name.substring(cut + 1), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: e.hidden ? c.muted : c.text));
    final bar = LinearProgressIndicator(value: part, minHeight: phone ? 4 : 10, borderRadius: BorderRadius.circular(5), backgroundColor: c.line);
    final arrow = n == null
        ? const SizedBox(width: 8)
        : SizedBox(
            width: 32,
            child: !e.dir
                ? null
                : n.loading
                    ? const Center(child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)))
                    : IconButton(
                        tooltip: n.open ? 'Close' : 'Open',
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _toggle(n),
                        icon: Icon(n.open ? Icons.expand_more : Icons.chevron_right, size: 20)));
    final Widget body = LayoutBuilder(
      builder: (_, box) => Row(children: [
        SizedBox(width: n == null ? 0 : ((n.depth - 1) * (phone ? 12.0 : 20.0)).clamp(0, box.maxWidth * .35)),
        arrow,
        Icon(fileIcon(e.kind), size: 19, color: e.dir ? c.accent : c.muted),
        const SizedBox(width: 10),
        if (phone) ...[
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, spacing: 4, children: [
              name,
              if (n == null && cut > 0) Text(e.name.substring(0, cut), maxLines: 1, overflow: TextOverflow.ellipsis, style: small) else bar,
            ]),
          ),
          const SizedBox(width: 10),
          Text(sizeText(e.size), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          IconButton(tooltip: 'Actions', onPressed: () => showFileSheet(context, act, [e]), icon: Icon(Icons.more_vert, size: 20, color: c.muted)),
        ] else ...[
          Expanded(
              flex: 3,
              child: n != null || cut < 0 ? name : Row(spacing: 8, children: [Flexible(child: name), Flexible(child: Text(e.name.substring(0, cut), maxLines: 1, overflow: TextOverflow.ellipsis, style: small))])),
          const SizedBox(width: 12),
          Expanded(child: bar),
          SizedBox(width: 50, child: Text('${(part * 100).round()}%', textAlign: TextAlign.right, style: small)),
          SizedBox(width: 82, child: Text(sizeText(e.size), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600))),
          if (box.maxWidth > 620) SizedBox(width: 90, child: Text(e.dir ? count(n?.files ?? 0, 'file') : '', textAlign: TextAlign.right, style: small)),
          if (box.maxWidth > 760) SizedBox(width: 130, child: Text(when(e.modified), textAlign: TextAlign.right, maxLines: 1, style: small)),
          const SizedBox(width: 6),
        ],
      ]),
    );
    Widget row = Material(
      color: on ? c.selected : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        canRequestFocus: false,
        onTap: () {
          if (phone) {
            if (pane.selected.isNotEmpty) return pane.select(e.name, add: true);
            return n != null && e.dir ? unawaited(_toggle(n)) : showFileSheet(context, act, [e]);
          }
          _focus.requestFocus();
          final k = HardwareKeyboard.instance;
          pane.select(e.name, add: k.isControlPressed, range: k.isShiftPressed);
        },
        onLongPress: phone ? () => pane.select(e.name, add: true) : null,
        onSecondaryTapUp: phone
            ? null
            : (d) {
                if (!on) pane.select(e.name);
                showFileMenu(context, act.menu(pane.chosen), d.globalPosition);
              },
        child: body,
      ),
    );
    if (phone) return row;
    if (e.dir) row = DropZone(hub, hub.below(_spot!, e.name), onDrop: (what) => act.send(what, hub.below(_spot!, e.name)), child: row);
    return DragFiles(hub,
        what: () => pane.hold(on ? pane.chosen : [e], move: false), label: on && pane.selected.length > 1 ? count(pane.selected.length, 'item') : e.name.substring(cut + 1), child: row);
  }

  // By kind

  static const _colors = [Color(0xff00705c), Color(0xff3f7fd0), Color(0xffc9822b), Color(0xff8a5cc2), Color(0xffc2496a), Color(0xff5f8f2f), Color(0xff7d8b87)];

  Widget _kinds(BuildContext context, Map<Object?, Object?> r) {
    final c = Leaf.of(context), total = r['size']! as int;
    final kinds = [
      for (final MapEntry(:key, :value) in (r['kinds']! as Map).entries) (kind: FileKind.values.byName(key! as String), size: (value as List)[0] as int, files: value[1] as int)
    ]..sort((a, b) => b.size - a.size);
    Color color(FileKind k) => _colors[(k.index - 1) % _colors.length];
    return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 24), children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 22,
          child: Row(spacing: 2, children: [
            for (final k in kinds)
              if (total > 0 && k.size / total > .004) Expanded(flex: (k.size / total * 1000).round(), child: ColoredBox(color: color(k.kind), child: const SizedBox.expand()))
          ]),
        ),
      ),
      const SizedBox(height: 12),
      for (final k in kinds)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(spacing: 12, children: [
            Container(width: 12, height: 12, decoration: BoxDecoration(color: color(k.kind), borderRadius: BorderRadius.circular(3))),
            Expanded(child: Text(k.kind.label)),
            Text(count(k.files, 'file'), style: TextStyle(color: c.muted)),
            SizedBox(width: 90, child: Text(sizeText(k.size), textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
        ),
      Padding(padding: const EdgeInsets.only(top: 8), child: Text('As it was when you analyzed it.', style: TextStyle(fontSize: 12, color: c.muted))),
    ]);
  }
}
