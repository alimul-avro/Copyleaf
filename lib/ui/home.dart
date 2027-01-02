import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;

import '../app_model.dart';
import '../core/features.dart';
import '../core/store.dart';
import '../platform/native.dart';
import '../sync/lan_sync.dart';
import 'actions.dart';
import 'captures.dart';
import 'common.dart';
import 'editors.dart';
import 'files/files_page.dart';
import 'folders.dart';
import 'pairing.dart';
import 'settings.dart';
import 'theme.dart';
import 'timeline.dart';
import 'workspace.dart';

enum _Place { clips, pinned, folders, lists, files, settings }

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  _Place _now = _Place.clips;
  late final _files = FilesMemory(AppScope.read(context).files);

  /// Turning the files off while they are open leads back to the clips.
  _Place get _place => _now == _Place.files && !AppScope.read(context).on(Feature.files) ? _Place.clips : _now;
  String? _selected;
  final _folder = <_Place, String>{};
  final _search = FocusNode();
  late final StreamSubscription<Clip> _edits;
  late final StreamSubscription<LanAsk> _asks;

  @override
  void initState() {
    super.initState();
    _files; // Made now, because it may not look for the model when it is disposed.
    _edits = AppScope.read(context).editRequests.stream.listen((c) {
      if (mounted) openEditor(context, AppScope.read(context), c);
    });
    _asks = AppScope.read(context).asks.stream.listen((ask) {
      if (!mounted) return ask.refuse();
      showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => AskDialog(ask, onAnswer: (yes) => yes ? ask.allow() : ask.refuse()));
    });
  }

  @override
  void dispose() {
    _edits.cancel();
    _asks.cancel();
    _search.dispose();
    _files.dispose();
    super.dispose();
  }

  void _go(_Place p) => setState(() {
        _now = p;
        _selected = null;
      });

  @override
  Widget build(BuildContext context) => WorkspaceView(child: MediaQuery.sizeOf(context).width < 720 ? _phone(context) : _desktop(context));

  Widget _empty(View v, AppModel m) => switch (v) {
        PinnedView() => const Empty('Nothing pinned', 'Pin a clip to keep it here and safe from the history limit.'),
        FolderView(:final id) => Empty('Nothing here yet', 'Move clips here, or write a new one.',
            action: OutlinedButton(onPressed: () => _write(id), child: const Text('New clip'))),
        _ => Empty('Copy something to start',
            Native.isPhone ? 'Copy in any app, come back and tap Save.' : 'Everything you copy appears here.'),
      };

  Future<void> _write([String? folder]) =>
      openPage(context, id: UniqueKey(), title: 'New clip', icon: Icons.notes, page: (_) => TextEditor(folder: folder));

  // Windows

  Widget _desktop(BuildContext context) {
    final m = AppScope.of(context), c = Leaf.of(context);
    final lists = _place == _Place.lists, foldered = lists || _place == _Place.folders;
    var folder = foldered ? m.store.folder(_folder[_place] ?? '') : null;
    if (folder?.locked ?? false) folder = null;
    final View? view = switch (_place) {
      _Place.clips => const HistoryView(),
      _Place.pinned => const PinnedView(),
      _Place.settings || _Place.files => null,
      _ => folder == null ? null : FolderView(folder.id),
    };
    final clips = view == null ? const <Clip>[] : m.store.list(view);
    final picked = m.store.clip(_selected ?? '');
    final clip = view == null ? null : (picked != null && clips.any((x) => x.id == picked.id) ? picked : clips.firstOrNull);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _search.requestFocus,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () => _write(folder?.id),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              width: 92,
              decoration: BoxDecoration(color: c.panel, border: Border(right: BorderSide(color: c.line))),
              padding: const EdgeInsets.fromLTRB(10, 14, 10, 14),
              child: LayoutBuilder(
                builder: (_, box) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight),
                    child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Column(children: [
                        _rail(c, 'Clips', Icons.content_paste, _place == _Place.clips, () => _go(_Place.clips)),
                        _rail(c, 'Pinned', Icons.push_pin_outlined, _place == _Place.pinned, () => _go(_Place.pinned)),
                        _rail(c, 'Folders', Icons.folder_outlined, _place == _Place.folders, () => _go(_Place.folders)),
                        _rail(c, 'Lists', Icons.format_list_bulleted, lists, () => _go(_Place.lists)),
                        if (m.on(Feature.files)) _rail(c, 'Files', Icons.folder_copy_outlined, _place == _Place.files, () => _go(_Place.files)),
                        _captureMenu(c, m),
                        _rail(c, 'New', Icons.add, false, () => _write(folder?.id)),
                      ]),
                      _rail(c, 'Settings', Icons.tune, _place == _Place.settings, () => _go(_Place.settings)),
                    ]),
                  ),
                ),
              ),
            ),
            if (_place == _Place.settings)
              const Expanded(child: SettingsPage())
            else if (_place == _Place.files)
              Expanded(child: FilesPage(_files))
            else ...[
              if (foldered)
                Container(
                  width: 220,
                  decoration: BoxDecoration(border: Border(right: BorderSide(color: c.line))),
                  child: FolderList(
                      lists: lists,
                      selected: folder?.id,
                      onOpen: (f) => setState(() {
                            _folder[_place] = f.id;
                            _selected = null;
                          })),
                ),
              Expanded(
                child: Column(children: [
                  if (m.busyHotkeys.isNotEmpty)
                    Container(
                      color: c.selected,
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 6),
                      child: Row(children: [
                        Expanded(
                            child: Text(
                                'Another program uses ${m.activeHotkeys.where((k) => m.busyHotkeys.contains(k.id)).map((k) => k.label).join(', ')}.')),
                        TextButton(onPressed: () => _go(_Place.settings), child: const Text('Change shortcuts')),
                      ]),
                    ),
                  if (m.paused)
                    Container(
                      color: c.selected,
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 6),
                      child: Row(children: [
                        const Expanded(child: Text("Paused. Copyleaf isn't saving what you copy.")),
                        TextButton(onPressed: () => m.paused = false, child: const Text('Resume')),
                      ]),
                    ),
                  Expanded(
                    child: view == null
                        ? Empty(lists ? 'Choose a list' : 'Choose a folder', 'Or make a new one with the plus button.')
                        : ClipPane(
                            key: ValueKey('$_place${folder?.id}'),
                            view: view,
                            selected: clip?.id,
                            searchFocus: _search,
                            onSelect: (x) => setState(() => _selected = x.id),
                            onOpen: m.paste,
                            onMenu: (x) {
                              setState(() => _selected = x.id);
                              showActions(context, x);
                            },
                            empty: _empty(view, m)),
                  ),
                ]),
              ),
              Container(
                width: MediaQuery.sizeOf(context).width < 1000 ? 280 : 336,
                decoration: BoxDecoration(border: Border(left: BorderSide(color: c.line))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(
                      child: clip == null
                          ? const SizedBox()
                          : ClipDetail(clip, key: ValueKey(clip.id), view: view is HistoryView ? null : view)),
                  _DevicesCard(onOpen: () => _openSync(context)),
                ]),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _captureMenu(Leaf c, AppModel m) {
    if (m.recording) return _rail(c, 'Stop', Icons.stop_circle_outlined, true, () => m.record(CaptureArea.area));
    MenuItemButton item(String name, IconData icon, int hotkey, VoidCallback run) {
      final k = m.hotkeys.singleWhere((k) => k.id == hotkey);
      return MenuItemButton(
          onPressed: run,
          leadingIcon: Icon(icon, size: 20),
          trailingIcon: Text(k.enabled ? k.label : '', style: TextStyle(fontSize: 12, color: c.muted)),
          child: Text(name));
    }

    Widget title(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
        child: Text(s, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.muted)));
    void shoot(CaptureArea a) => m.takeScreenshot(a, fromApp: true);
    void record(CaptureArea a) => m.record(a, fromApp: true);
    final shots = m.on(Feature.screenshots), records = m.on(Feature.recording);
    return MenuAnchor(
      alignmentOffset: const Offset(78, -58),
      menuChildren: [
        if (shots) ...[
          title('Screenshot'),
          item('Area', Icons.crop_free, Hotkey.screenshot, () => shoot(CaptureArea.area)),
        item('Active window', Icons.web_asset, Hotkey.window, () => shoot(CaptureArea.window)),
        item('Full screen', Icons.desktop_windows_outlined, Hotkey.screen, () => shoot(CaptureArea.screen)),
        ],
        if (m.on(Feature.extract)) item('Extract text', Icons.document_scanner_outlined, Hotkey.extract, m.extractFromScreen),
        if (m.on(Feature.translation)) item(m.live.on ? 'Stop translating' : 'Translate the screen', Icons.translate, Hotkey.translate, () => m.translateScreen(fromApp: true)),
        if (records) ...[
          const Divider(height: 12),
          title('Record video'),
        item('Area', Icons.crop_free, Hotkey.recordArea, () => record(CaptureArea.area)),
        item('Active window', Icons.web_asset, Hotkey.recordWindow, () => record(CaptureArea.window)),
        item('Full screen', Icons.desktop_windows_outlined, Hotkey.recordScreen, () => record(CaptureArea.screen)),
        ],
        const Divider(height: 12),
        MenuItemButton(onPressed: () => openCaptures(context), leadingIcon: const Icon(Icons.photo_library_outlined, size: 20), child: const Text('See all captures')),
      ],
      builder: (_, menu, _) =>
          _rail(c, 'Capture', Icons.crop_free, menu.isOpen, () => menu.isOpen ? menu.close() : menu.open()),
    );
  }

  static void _openSync(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncPage()));

  Widget _rail(Leaf c, String name, IconData icon, bool on, VoidCallback run) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Semantics(
          selected: on,
          button: true,
          child: Material(
            color: on ? c.selected : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: run,
              child: SizedBox(
                width: 72,
                height: 58,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 4, children: [
                  Icon(icon, size: 21, color: on ? c.accent : c.text),
                  Text(name, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: on ? c.accent : c.text)),
                ]),
              ),
            ),
          ),
        ),
      );

  // Android

  Widget _phone(BuildContext context) {
    final m = AppScope.of(context), c = Leaf.of(context);
    void sheet(Clip x) => showModalBottomSheet<void>(
        context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => ClipDetail(x, sheet: true));
    Widget pane(View v, {Widget? header}) => ClipPane(
        key: ValueKey(v.runtimeType),
        view: v,
        selected: null,
        searchBelow: true,
        header: header,
        onSelect: sheet,
        onOpen: sheet,
        onMenu: (x) => showActions(context, x),
        empty: _empty(v, m));
    final body = switch (_place) {
      _Place.clips => pane(const HistoryView(), header: Column(children: [
            if (!m.autoCopy) _SaveBanner(onSave: () => attempt(context, m.saveFromPhone)),
            if (!m.lan.devices.any((d) => d.isHub)) const _NearbyBanner(),
          ])),
      _Place.pinned => pane(const PinnedView()),
      _Place.settings => const SettingsPage(),
      _Place.files => FilesPage(_files),
      _ => Column(children: [
          for (final lists in [false, true])
            Expanded(
              child: FolderList(
                  lists: lists,
                  onOpen: (f) => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => Builder(builder: (context) {
                            // Rebuilds with the store, because the folder can be deleted from the PC.
                            final now = AppScope.of(context).store.folder(f.id);
                            return Scaffold(
                              appBar: AppBar(title: Text(now?.name ?? f.name)),
                              floatingActionButtonLocation: FloatingActionButtonLocation.endTop,
                              body: now == null || now.locked
                                  ? const Empty('This folder is not open', 'It was locked or deleted.')
                                  : pane(FolderView(f.id)),
                            );
                          })))),
            ),
        ]),
    };
    final places = [_Place.clips, _Place.pinned, _Place.folders, if (m.on(Feature.files)) _Place.files, _Place.settings];
    return Scaffold(
      appBar: _place == _Place.settings || _place == _Place.files
          ? null
          : AppBar(
              titleSpacing: 16,
              title: const Row(spacing: 12, children: [
                LeafMark(size: 28),
                Text('Copyleaf', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              ]),
              actions: [
                IconButton(
                    tooltip: m.anySync ? syncStatus(m) : 'Set up sync',
                    onPressed: () => _openSync(context),
                    icon: Icon(m.lan.devices.any((d) => d.connected)
                        ? Icons.cloud_done_outlined
                        : !m.syncOn
                        ? Icons.cloud_off_outlined
                        : m.syncError != null
                            ? Icons.cloud_off
                            : m.syncing
                                ? Icons.cloud_sync_outlined
                                : Icons.cloud_done_outlined)),
                PopupMenuButton<VoidCallback>(
                  tooltip: 'More',
                  onSelected: (run) => run(),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: _write, child: const Text('New clip')),
                    if (m.syncOn) PopupMenuItem(value: m.syncNow, child: const Text('Sync now')),
                  ],
                ),
              ],
            ),
      body: SafeArea(child: body),
      bottomNavigationBar: NavigationBar(
        backgroundColor: c.panel,
        height: 68,
        selectedIndex: places.indexOf(_place).clamp(0, places.length - 1),
        onDestinationSelected: (i) => _go(places[i]),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.content_paste), label: 'Clips'),
          const NavigationDestination(icon: Icon(Icons.push_pin_outlined), label: 'Pinned'),
          const NavigationDestination(icon: Icon(Icons.folder_outlined), label: 'Folders'),
          if (m.on(Feature.files)) const NavigationDestination(icon: Icon(Icons.folder_copy_outlined), label: 'Files'),
          const NavigationDestination(icon: Icon(Icons.tune), label: 'Settings'),
        ],
      ),
    );
  }
}

class _SaveBanner extends StatelessWidget {
  const _SaveBanner({required this.onSave});
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), sync = AppScope.of(context).anySync;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(12)),
      child: Row(spacing: 12, children: [
        Icon(Icons.content_paste, color: c.onAccent, size: 20),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Save what you just copied', style: TextStyle(color: c.onAccent, fontWeight: FontWeight.w700)),
            Text(sync ? 'One tap sends it to your PC' : 'One tap keeps it here', style: TextStyle(color: c.onAccent, fontSize: 13)),
          ]),
        ),
        FilledButton(
            onPressed: onSave,
            style: FilledButton.styleFrom(backgroundColor: c.onAccent, foregroundColor: c.accent, minimumSize: const Size(72, 48)),
            child: const Text('Save')),
      ]),
    );
  }
}

/// Offers to connect to a PC as soon as one is found.
class _NearbyBanner extends StatefulWidget {
  const _NearbyBanner();
  @override
  State<_NearbyBanner> createState() => _NearbyBannerState();
}

class _NearbyBannerState extends State<_NearbyBanner> {
  static bool _hidden = false;

  @override
  Widget build(BuildContext context) {
    if (_hidden) return const SizedBox();
    final c = Leaf.of(context);
    return LookAround(builder: (context, found) {
      final pc = found.firstOrNull;
      if (pc == null) return const SizedBox();
      return Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        decoration: BoxDecoration(color: c.panel, borderRadius: BorderRadius.circular(12)),
        child: Row(spacing: 12, children: [
          Icon(Icons.desktop_windows_outlined, color: c.accent, size: 20),
          Expanded(child: Text('${pc.name} is nearby', style: const TextStyle(fontWeight: FontWeight.w600))),
          TextButton(onPressed: () => askToJoin(context, pc), child: const Text('Connect')),
          IconButton(tooltip: 'Not now', onPressed: () => setState(() => _hidden = true), icon: const Icon(Icons.close, size: 18)),
        ]),
      );
    });
  }
}

class _DevicesCard extends StatelessWidget {
  const _DevicesCard({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context), c = Leaf.of(context);
    final phone = m.store.list(const EverythingView(), onPhone: true).firstOrNull;
    Widget row(IconData icon, String name, String note, bool ok) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(spacing: 12, children: [
            Icon(icon, size: 19, color: c.accent),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(note, style: TextStyle(fontSize: 12, color: c.muted)),
            ])),
            if (ok) Icon(Icons.check, size: 18, color: c.accent),
          ]),
        );
    return Container(
      margin: const EdgeInsets.all(20),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 14),
      decoration: BoxDecoration(color: c.panel, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(child: Text('Your devices', style: TextStyle(fontWeight: FontWeight.w700))),
          if (m.syncOn)
            IconButton(tooltip: 'Sync now', onPressed: m.syncing ? null : m.syncNow, icon: const Icon(Icons.sync, size: 18))
          else
            const SizedBox(height: 40),
        ]),
        for (final d in m.lan.devices.take(4))
          row(d.isPhone ? Icons.smartphone : Icons.desktop_windows_outlined, d.name, lanStatus(d), d.connected),
        if (m.lan.devices.isNotEmpty && !m.syncOn)
          TextButton(onPressed: onOpen, child: const Text('Manage devices'))
        else if (m.syncOn) ...[
          row(Icons.desktop_windows_outlined, 'This PC', syncStatus(m), m.syncError == null && m.lastSync != null),
          if (m.lan.devices.isEmpty)
            row(Icons.smartphone, phone?.device ?? 'Phone', phone == null ? 'Nothing received yet' : 'Last clip ${ago(phone.created)}', phone != null),
          const SizedBox(height: 6),
          Text('Encrypted, stored in ${placeName(m.syncPlace)}', style: TextStyle(fontSize: 12, color: c.muted)),
        ] else ...[
          Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 10),
              child: Text('Get your clips on your phone too, in real time over Wi-Fi or through free storage.', style: TextStyle(color: c.muted))),
          OutlinedButton(onPressed: onOpen, child: const Text('Set up sync')),
        ],
      ]),
    );
  }
}
