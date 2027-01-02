import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_model.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../files/pane.dart';
import '../../platform/native.dart';
import '../common.dart';
import '../theme.dart';
import '../workspace.dart';
import 'drag.dart';
import 'file_actions.dart';
import 'preview.dart';

typedef MenuLine = ({String name, IconData icon, String keys, VoidCallback run});

/// The menu at the mouse. Null is a line between groups.
void showFileMenu(BuildContext context, List<MenuLine?> items, Offset at) {
  final c = Leaf.of(context), size = MediaQuery.sizeOf(context);
  unawaited(showMenu<VoidCallback>(
    context: context,
    useRootNavigator: true,
    position: RelativeRect.fromLTRB(at.dx, at.dy, size.width - at.dx, size.height - at.dy),
    items: [
      for (final x in items)
        if (x == null)
          const PopupMenuDivider(height: 8)
        else
          PopupMenuItem(
              value: x.run,
              height: 36,
              child: Row(spacing: 12, children: [
                Icon(x.icon, size: 18, color: c.accent),
                Expanded(child: Text(x.name)),
                Text(x.keys, style: TextStyle(fontSize: 12, color: c.muted)),
              ])),
    ],
  ).then((run) => run?.call()));
}

/// The same menu from below, for a phone.
void showFileSheet(BuildContext context, FileActions act, List<FileEntry> what) {
  final c = Leaf.of(context);
  unawaited(showModalBottomSheet<VoidCallback>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(0, 16, 0, 16), children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(what.length == 1 ? what.single.name.split('/').last : count(what.length, 'item'), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
      for (final x in act.menu(what).nonNulls)
        ListTile(dense: true, leading: Icon(x.icon, color: c.accent), title: Text(x.name, style: const TextStyle(fontSize: 15)), onTap: () => Navigator.pop(sheet, x.run)),
    ]),
  ).then((run) {
    if (run == null) return;
    act.pane.clearSelection();
    run();
  }));
}

/// One list of files, with everything that can be done with them.
class Browser extends StatefulWidget {
  const Browser(this.pane, {super.key, this.other, this.onSplit, this.split = false, this.onLeave});
  final Pane pane;

  /// The list beside it.
  final Pane? other;
  final VoidCallback? onSplit;
  final bool split;

  /// On a phone: back to the list of devices.
  final VoidCallback? onLeave;
  @override
  State<Browser> createState() => _BrowserState();
}

class _BrowserState extends State<Browser> {
  final _focus = FocusNode(), _searchFocus = FocusNode();
  final _search = TextEditingController(), _scroll = ScrollController();
  bool _searching = false;
  Timer? _typing;

  Pane get pane => widget.pane;
  FilesHub get hub => pane.hub;
  bool get _phone => Native.isPhone;
  double get _rowHeight => _phone ? 60 : 38;

  @override
  void initState() {
    super.initState();
    Native.dragEnded.addListener(_dragged);
  }

  /// Another program may have moved the files.
  void _dragged() => pane.spot.device == null ? unawaited(pane.load(quiet: true)) : null;

  @override
  void dispose() {
    Native.dragEnded.removeListener(_dragged);
    _typing?.cancel();
    _focus.dispose();
    _searchFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _startSearch() {
    setState(() => _searching = true);
    _searchFocus.requestFocus();
  }

  void _endSearch() {
    _typing?.cancel();
    _search.clear();
    setState(() => _searching = false);
    if (pane.query != null) unawaited(pane.go(pane.spot, remember: false));
    if (!_phone) _focus.requestFocus();
  }

  void _typed(String s) {
    _typing?.cancel();
    // A search looks through the whole folder, so it waits for the end of the word.
    _typing = Timer(const Duration(milliseconds: 450), () => unawaited(pane.search(s)));
  }

  void _back() {
    if (pane.selected.isNotEmpty) return pane.clearSelection();
    if (_searching) return _endSearch();
    if (hub.parentOf(pane.spot) != null) return pane.up();
    widget.onLeave?.call();
  }

  void _move(int by) {
    final all = pane.entries;
    if (all.isEmpty) return;
    final at = all.indexWhere((e) => e.name == pane.cursor), i = at < 0 ? 0 : (at + by).clamp(0, all.length - 1);
    pane.select(all[i].name, range: HardwareKeyboard.instance.isShiftPressed);
    if (pane.grid || !_scroll.hasClients) return;
    final top = i * _rowHeight, view = _scroll.position;
    if (top < view.pixels) view.jumpTo(top);
    if (top + _rowHeight > view.pixels + view.viewportDimension) view.jumpTo(min(top + _rowHeight - view.viewportDimension, view.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([pane, hub.held]),
      builder: (context, _) {
        final act = FileActions(context, pane, other: widget.other);
        final content = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _head(context, act),
          if (pane.query != null) _searchLine(context),
          if (!_phone && !pane.grid && pane.spot.path.isNotEmpty) _columns(context),
          Expanded(child: _body(context, act)),
          _foot(context, act),
        ]);
        if (_phone) {
          return PopScope(
              canPop: widget.onLeave == null && pane.selected.isEmpty && !_searching && hub.parentOf(pane.spot) == null,
              onPopInvokedWithResult: (popped, _) => popped || behindTab(context) ? null : _back(),
              child: content);
        }
        return Focus(focusNode: _focus, autofocus: widget.other == null, onKeyEvent: (_, e) => _key(e, act), child: content);
      });

  KeyEventResult _key(KeyEvent e, FileActions act) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final m = hub.m, what = pane.chosen, change = act.canChange, some = what.isNotEmpty;
    bool on(int id) => m.keyOf(id).hits(e);
    VoidCallback? run;
    if (on(Hotkey.search)) {
      run = _startSearch;
    } else if (_searchFocus.hasFocus) {
      return KeyEventResult.ignored;
    } else {
      run = <(int, VoidCallback?)>[
            (Hotkey.openFile, what.length == 1 ? () => act.open(what.single) : null),
            (Hotkey.back, pane.back),
            (Hotkey.forward, pane.forward),
            (Hotkey.up, pane.up),
            (Hotkey.refresh, () => unawaited(pane.load())),
            (Hotkey.newFolder, change ? act.newFolder : null),
            (Hotkey.selectAll, pane.selectAll),
            (Hotkey.copy, some ? () => act.hold(what, move: false) : null),
            (Hotkey.cut, some && change ? () => act.hold(what, move: true) : null),
            (Hotkey.paste, change ? act.paste : null),
            (Hotkey.rename, what.length == 1 && change ? () => act.rename(what.single) : null),
            (Hotkey.delete, some && change ? () => act.delete(what) : null),
            (Hotkey.deleteForever, some && change ? () => act.delete(what, forever: true) : null),
            (Hotkey.copyAcross, some && widget.other != null ? () => act.send(pane.hold(what, move: false), widget.other!.spot) : null),
          ].where((x) => x.$2 != null && on(x.$1)).firstOrNull?.$2 ??
          (Hotkey.modsNow(HardwareKeyboard.instance) & ~Hotkey.shift != 0
              ? null
              : switch (e.logicalKey) {
                  LogicalKeyboardKey.arrowDown => () => _move(1),
                  LogicalKeyboardKey.arrowUp => () => _move(-1),
                  LogicalKeyboardKey.pageDown => () => _move(15),
                  LogicalKeyboardKey.pageUp => () => _move(-15),
                  LogicalKeyboardKey.home => () => _move(-1 << 30),
                  LogicalKeyboardKey.end => () => _move(1 << 30),
                  LogicalKeyboardKey.escape => pane.query != null || _searching ? _endSearch : pane.clearSelection,
                  _ => null,
                });
    }
    if (run == null) return KeyEventResult.ignored;
    run();
    return KeyEventResult.handled;
  }
  // Above the list

  Widget _head(BuildContext context, FileActions act) {
    final c = Leaf.of(context), s = pane.spot, what = pane.chosen;
    if (_phone && what.isNotEmpty) {
      return Container(
        color: c.selected,
        child: Row(children: [
          IconButton(tooltip: 'Clear the selection', onPressed: pane.clearSelection, icon: const Icon(Icons.close)),
          Expanded(child: Text('${what.length}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
          IconButton(tooltip: 'Copy', onPressed: () => act.hold(what, move: false).then((_) => pane.clearSelection()), icon: const Icon(Icons.copy)),
          if (act.canChange) ...[
            IconButton(tooltip: 'Cut', onPressed: () => act.hold(what, move: true).then((_) => pane.clearSelection()), icon: const Icon(Icons.content_cut)),
            IconButton(tooltip: 'Delete', onPressed: () => act.delete(what), icon: const Icon(Icons.delete_outline)),
          ],
          IconButton(tooltip: 'Select all', onPressed: pane.selectAll, icon: const Icon(Icons.select_all)),
          IconButton(tooltip: 'More', onPressed: () => showFileSheet(context, act, what), icon: const Icon(Icons.more_vert)),
        ]),
      );
    }
    final crumbs = hub.crumbs(s);
    final way = Expanded(
      child: _searching
          ? TextField(
              controller: _search,
              focusNode: _searchFocus,
              onChanged: _typed,
              onSubmitted: (v) {
                _typing?.cancel();
                unawaited(pane.search(v));
              },
              decoration: InputDecoration(
                  hintText: 'Search in ${hub.nameOf(s)}', prefixIcon: const Icon(Icons.search, size: 20), suffixIcon: IconButton(tooltip: 'End the search', onPressed: _endSearch, icon: const Icon(Icons.close, size: 18))))
          : Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (final (i, x) in crumbs.indexed) ...[
                  if (i > 0) Icon(Icons.chevron_right, size: 16, color: c.muted),
                  TextButton(
                      onPressed: () => unawaited(pane.go(x)),
                      style: TextButton.styleFrom(
                          foregroundColor: i == crumbs.length - 1 ? c.text : c.muted, padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(30, 36)),
                      child: Text(hub.nameOf(x))),
                ],
              ]),
            )),
    );
    final inside = s.path.isNotEmpty;
    final view = MenuAnchor(
      menuChildren: [
        for (final by in SortBy.values)
          MenuItemButton(
              leadingIcon: Icon(pane.sort == by ? (pane.down ? Icons.arrow_downward : Icons.arrow_upward) : null, size: 18),
              onPressed: () => pane.sortBy(by),
              child: Text('Sort by ${by.label.toLowerCase()}')),
        const Divider(height: 8),
        CheckboxMenuButton(value: pane.grid, onChanged: (v) => pane.showGrid(v!), child: const Text('Large pictures')),
        CheckboxMenuButton(value: pane.hidden, onChanged: (v) => pane.showHidden(v!), child: const Text('Show hidden files')),
        if (widget.onSplit != null) CheckboxMenuButton(value: widget.split, onChanged: (_) => widget.onSplit!(), child: const Text('Two lists side by side')),
        const Divider(height: 8),
        MenuItemButton(leadingIcon: const Icon(Icons.refresh, size: 18), onPressed: () => unawaited(pane.load()), child: const Text('Refresh')),
        if (AppScope.read(context).tabs && inside) MenuItemButton(leadingIcon: const Icon(Icons.tab, size: 18), onPressed: () => act.openInTab(s), child: const Text('Open in a new tab')),
        if (_phone && act.canChange) MenuItemButton(leadingIcon: const Icon(Icons.create_new_folder_outlined, size: 18), onPressed: act.newFolder, child: const Text('New folder')),
        if (_phone && inside) MenuItemButton(leadingIcon: const Icon(Icons.select_all, size: 18), onPressed: pane.selectAll, child: const Text('Select all')),
      ],
      builder: (_, menu, _) => IconButton(tooltip: 'View', onPressed: () => menu.isOpen ? menu.close() : menu.open(), icon: const Icon(Icons.more_vert, size: 20)),
    );
    if (_phone) {
      return Row(children: [
        IconButton(tooltip: 'Up', onPressed: _back, icon: const Icon(Icons.arrow_back)),
        way,
        if (!_searching && inside) IconButton(tooltip: 'Search', onPressed: _startSearch, icon: const Icon(Icons.search)),
        view,
      ]);
    }
    Widget tool(String tip, IconData icon, VoidCallback? run) =>
        IconButton(tooltip: tip, visualDensity: VisualDensity.compact, onPressed: run, icon: Icon(icon, size: 19));
    final some = what.isNotEmpty, change = act.canChange, other = widget.other;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          tool(hub.m.withKeys('Back', Hotkey.back), Icons.arrow_back, pane.canBack || pane.query != null ? pane.back : null),
          tool(hub.m.withKeys('Forward', Hotkey.forward), Icons.arrow_forward, pane.canForward ? pane.forward : null),
          tool(hub.m.withKeys('Up', Hotkey.up), Icons.arrow_upward, hub.parentOf(s) == null ? null : pane.up),
          way,
          if (!_searching) tool(hub.m.withKeys('Search', Hotkey.search), Icons.search, inside ? _startSearch : null),
        ]),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            tool(hub.m.withKeys('New folder', Hotkey.newFolder), Icons.create_new_folder_outlined, change && pane.query == null ? act.newFolder : null),
            tool(hub.m.withKeys('Copy', Hotkey.copy), Icons.copy, some ? () => act.hold(what, move: false) : null),
            tool(hub.m.withKeys('Cut', Hotkey.cut), Icons.content_cut, some && change ? () => act.hold(what, move: true) : null),
            tool(hub.m.withKeys('Paste', Hotkey.paste), Icons.content_paste, change ? act.paste : null),
            tool(hub.m.withKeys('Rename', Hotkey.rename), Icons.drive_file_rename_outline, what.length == 1 && change ? () => act.rename(what.single) : null),
            tool(hub.m.withKeys('Delete', Hotkey.delete), Icons.delete_outline, some && change ? () => act.delete(what) : null),
            if (other != null) tool(hub.m.withKeys('Copy to the other side', Hotkey.copyAcross), Icons.compare_arrows, some && hub.canChange(other.spot) ? () => act.send(pane.hold(what, move: false), other.spot) : null),
            if (widget.onSplit != null) tool(widget.split ? 'One list' : 'Two lists side by side', widget.split ? Icons.crop_square : Icons.vertical_split_outlined, widget.onSplit),
            view,
          ]),
        ),
      ]),
    );
  }

  Widget _searchLine(BuildContext context) {
    final c = Leaf.of(context);
    Widget chip(String name, bool on, VoidCallback run) => ChoiceChip(label: Text(name), selected: on, visualDensity: VisualDensity.compact, onSelected: (_) => run());
    void again() => unawaited(pane.search(_search.text));
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(spacing: 6, children: [
            for (final k in [null, ...FileKind.values.where((k) => k != FileKind.other)])
              chip(k?.label ?? 'Everything', pane.kind == k, () {
                pane.kind = k;
                again();
              }),
            chip('Over 100 MB', pane.least > 0, () {
              pane.least = pane.least > 0 ? 0 : 100 << 20;
              again();
            }),
          ]),
        ),
        Row(spacing: 10, children: [
          if (pane.searching) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          Expanded(
              child: Text('${pane.more ? 'The first ' : ''}${count(pane.entries.length, 'result')}${pane.seen > 0 ? ', looked at ${pane.seen}' : ''}', style: TextStyle(fontSize: 13, color: c.muted))),
          if (pane.searching) TextButton(onPressed: pane.stopSearch, child: const Text('Stop')) else TextButton(onPressed: () => unawaited(pane.search(_search.text, fresh: true)), child: const Text('Search again')),
        ]),
      ]),
    );
  }

  Widget _columns(BuildContext context) {
    final c = Leaf.of(context);
    Widget cell(SortBy by, {double? width}) {
      final on = pane.sort == by;
      final w = InkWell(
        onTap: () => pane.sortBy(by),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
          child: Row(spacing: 4, children: [
            Text(by.label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: on ? c.accent : c.muted)),
            if (on) Icon(pane.down ? Icons.arrow_downward : Icons.arrow_upward, size: 13, color: c.accent),
          ]),
        ),
      );
      return width == null ? Expanded(child: w) : SizedBox(width: width, child: w);
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 10),
      padding: const EdgeInsets.only(left: 38, right: 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.line))),
      child: LayoutBuilder(builder: (_, box) => Row(children: [cell(SortBy.name), cell(SortBy.size, width: 86), if (box.maxWidth > 380) cell(SortBy.modified, width: 132)])),
    );
  }

  // The list

  Widget _body(BuildContext context, FileActions act) {
    final s = pane.spot;
    if (pane.problem case final f?) {
      final denied = s.device == null && f.kind == 'denied' && _phone;
      return Empty(f.kind == 'away' ? 'Not connected' : "This folder can't be opened", f.message,
          action: OutlinedButton(onPressed: denied ? () => attempt(context, Native.askFiles) : () => unawaited(pane.load()), child: Text(denied ? 'Allow access' : 'Try again')));
    }
    if (pane.loading) return const Center(child: CircularProgressIndicator());
    final Widget list;
    if (s.path.isEmpty) {
      list = pane.roots.isEmpty
          ? const Empty('Nothing shared with this device', 'On the other device, open Files, then Sharing, and allow this device.')
          : ListView(padding: const EdgeInsets.all(12), children: [for (final r in pane.roots) _root(context, r)]);
    } else if (pane.entries.isEmpty) {
      list = pane.searching ? const SizedBox() : Empty(pane.query == null ? 'This folder is empty' : 'Nothing found', pane.query == null ? 'Paste something here, or make a folder.' : 'Try fewer words.');
    } else if (pane.grid) {
      list = GridView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(10),
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: _phone ? 130 : 150, childAspectRatio: .82, crossAxisSpacing: 6, mainAxisSpacing: 6),
          itemCount: pane.entries.length,
          itemBuilder: (context, i) => _tile(context, act, pane.entries[i]));
    } else {
      list = ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          itemExtent: _rowHeight,
          itemCount: pane.entries.length,
          itemBuilder: (context, i) => _row(context, act, pane.entries[i]));
    }
    final Widget area = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          if (!_phone) _focus.requestFocus();
          pane.clearSelection();
        },
        onSecondaryTapUp: _phone || s.path.isEmpty ? null : (d) => _menu(context, act, const [], d.globalPosition),
        child: list);
    return _phone ? RefreshIndicator(onRefresh: pane.load, child: area) : _target(act, s, area);
  }

  Widget _root(BuildContext context, Root r) {
    final c = Leaf.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: c.panel,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(pane.go((device: pane.spot.device, path: r.path))),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(spacing: 14, children: [
              Icon(pane.spot.device == null ? Icons.storage_outlined : Icons.folder_shared_outlined, color: c.accent),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text([if (pane.spot.device != null) r.write ? 'You can change it' : 'You can look at it', if (r.free != null) '${sizeText(r.free!)} free of ${sizeText(r.total!)}'].join(', '),
                    style: TextStyle(fontSize: 13, color: c.muted)),
              ])),
              const Icon(Icons.chevron_right),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _target(FileActions act, Spot to, Widget child) => DropZone(hub, to, onDrop: (what) => act.send(what, to), child: child);

  Widget _draggable(FileActions act, FileEntry e, Widget child) {
    if (_phone) return child;
    final what = pane.selected.contains(e.name) ? pane.chosen : [e];
    return DragFiles(hub, what: () => pane.hold(what, move: false), label: what.length == 1 ? e.name.split('/').last : count(what.length, 'item'), child: child);
  }

  Widget _press(FileActions act, FileEntry e, Widget child) {
    final c = Leaf.of(context), on = pane.selected.contains(e.name);
    final body = Material(
      color: on ? c.selected : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: GestureDetector(
        onSecondaryTapUp: _phone
            ? null
            : (d) {
                if (!on) pane.select(e.name);
                _menu(context, act, pane.chosen, d.globalPosition);
              },
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          canRequestFocus: false,
          onTap: () {
            if (_phone) return pane.selected.isEmpty ? unawaited(act.open(e)) : pane.select(e.name, add: true);
            _focus.requestFocus();
            final k = HardwareKeyboard.instance;
            final now = DateTime.now(), twice = _tapped == e.name && now.difference(_tappedAt).inMilliseconds < 400;
            _tapped = e.name;
            _tappedAt = now;
            // Selects at once. A double tap would make every single one wait.
            twice && !k.isControlPressed && !k.isShiftPressed ? unawaited(act.open(e)) : pane.select(e.name, add: k.isControlPressed, range: k.isShiftPressed);
          },
          onLongPress: _phone ? () => pane.select(e.name, add: true) : null,
          child: child,
        ),
      ),
    );
    return Semantics(
        selected: on, button: true, child: _draggable(act, e, e.dir && !_phone ? _target(act, hub.below(pane.spot, e.name), body) : body));
  }

  String? _tapped;
  DateTime _tappedAt = DateTime(0);

  String _size(FileEntry e) => e.dir
      ? pane.sizes.containsKey(e.name)
          ? pane.sizes[e.name] == null
              ? '…'
              : sizeText(pane.sizes[e.name]!)
          : ''
      : sizeText(e.size);

  Widget _row(BuildContext context, FileActions act, FileEntry e) {
    final c = Leaf.of(context), on = pane.selected.contains(e.name), cut = e.name.lastIndexOf('/');
    final name = Text(e.name.substring(cut + 1), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: e.hidden ? c.muted : c.text));
    if (_phone) {
      return _press(
        act,
        e,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(spacing: 14, children: [
            on ? SizedBox(width: 40, child: Icon(Icons.check_circle, color: c.accent)) : FileThumb(hub, pane.spot, e, size: 40),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                name,
                Text(cut > 0 ? 'in ${e.name.substring(0, cut)}' : [if (_size(e).isNotEmpty) _size(e), when(e.modified)].join(', '),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted)),
              ]),
            ),
            IconButton(tooltip: 'Actions', onPressed: () => showFileSheet(context, act, [e]), icon: Icon(Icons.more_vert, size: 20, color: c.muted)),
          ]),
        ),
      );
    }
    final small = TextStyle(fontSize: 13, color: c.muted);
    return _press(
      act,
      e,
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: LayoutBuilder(
          builder: (_, box) => Row(children: [
            FileThumb(hub, pane.spot, e, size: 24),
            const SizedBox(width: 12),
            Expanded(
                child: cut < 0
                    ? name
                    : Row(spacing: 8, children: [Flexible(flex: 2, child: name), Flexible(child: Text(e.name.substring(0, cut), maxLines: 1, overflow: TextOverflow.ellipsis, style: small))])),
            SizedBox(width: 86, child: Text(_size(e), style: small)),
            if (box.maxWidth > 400) SizedBox(width: 126, child: Text(when(e.modified), maxLines: 1, style: small)),
          ]),
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, FileActions act, FileEntry e) => _press(
        act,
        e,
        Padding(
          padding: const EdgeInsets.all(8),
          child: Column(spacing: 6, children: [
            Expanded(child: LayoutBuilder(builder: (_, box) => Center(child: FileThumb(hub, pane.spot, e, size: min(box.maxWidth, box.maxHeight))))),
            Text(e.name.split('/').last, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, height: 1.25)),
          ]),
        ),
      );

  // Menus

  void _menu(BuildContext context, FileActions act, List<FileEntry> what, Offset at) {
    final items = what.isNotEmpty
        ? act.menu(what)
        : <({String name, IconData icon, String keys, VoidCallback run})?>[
            if (act.canChange) ...[
              (name: 'Paste', icon: Icons.content_paste, keys: hub.m.keyLabel(Hotkey.paste), run: act.paste),
              (name: 'New folder', icon: Icons.create_new_folder_outlined, keys: hub.m.keyLabel(Hotkey.newFolder), run: act.newFolder),
            ],
            (name: 'Refresh', icon: Icons.refresh, keys: 'F5', run: () => unawaited(pane.load())),
          ];
    showFileMenu(context, items, at);
  }

  // Below the list

  Widget _foot(BuildContext context, FileActions act) {
    final c = Leaf.of(context), held = hub.held.value, what = pane.chosen;
    if (_phone) {
      if (held == null) return const SizedBox();
      return Container(
        color: c.panel,
        padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
        child: Row(children: [
          Expanded(child: Text('${count(held.paths.length, 'item')} to ${held.move ? 'move' : 'copy'}', style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton(onPressed: () => hub.held.value = null, child: const Text('Cancel')),
          FilledButton(onPressed: act.canChange ? act.paste : null, child: const Text('Paste here')),
        ]),
      );
    }
    final size = what.fold(0, (n, e) => n + pane.sizeOf(e)), why = hub.budget.why;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.line))),
      child: Row(children: [
        Expanded(
          child: Text(
              [
                if (pane.spot.path.isNotEmpty) count(pane.entries.length, 'item'),
                if (what.isNotEmpty) '${what.length} selected${size > 0 ? ', ${sizeText(size)}' : ''}',
                if (held != null) '${count(held.paths.length, 'item')} ready to ${held.move ? 'move' : 'paste'}',
              ].join('   '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.muted)),
        ),
        if (why.isNotEmpty) Flexible(child: Text('Folder sizes and previews wait, because $why', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted))),
      ]),
    );
  }
}
