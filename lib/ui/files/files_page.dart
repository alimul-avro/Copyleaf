import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_model.dart';
import '../../core/features.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/engine.dart';
import '../../files/hub.dart';
import '../../files/pane.dart';
import '../../platform/native.dart';
import '../theme.dart';
import '../workspace.dart';
import 'browser.dart';
import 'places.dart';
import 'tools.dart';

enum FileTool {
  transfers('Transfers', Icons.swap_vert),
  sharing('Shared folders', Icons.folder_shared_outlined, Feature.sharing),
  sync('Folders in step', Icons.sync_outlined, Feature.folderSync),
  storage('Storage', Icons.pie_chart_outline),
  duplicates('Duplicates', Icons.file_copy_outlined),
  bin('Bin', Icons.delete_outline);

  const FileTool(this.label, this.icon, [this.feature]);
  final String label;
  final IconData icon;
  final Feature? feature;
}

/// Where the person is in the files, kept while they look at other pages.
class FilesMemory {
  FilesMemory(this.hub);
  final FilesHub hub;
  Pane? left, right;
  FileTool? tool;

  /// Whether the right list is the one in use.
  bool onRight = false;
  bool get dual => hub.m.setting('dual') == true;
  Pane? get active => onRight && dual ? right : left;

  void dispose() {
    left?.dispose();
    right?.dispose();
    left = right = null;
  }
}

/// Opens a tool in a tab, or as a page.
void openTool(BuildContext context, FileTool t) =>
    unawaited(openPage(context, id: t, title: t.label, icon: t.icon, page: (_) => ToolPage(t)));

class ToolPage extends StatelessWidget {
  const ToolPage(this.tool, {super.key});
  final FileTool tool;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tool.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 20))),
        body: SafeArea(child: HubUser(hub: AppScope.read(context).files, child: ToolView(tool))),
      );
}

/// Keeps the engine at work while something on the screen needs it.
class HubUser extends StatefulWidget {
  const HubUser({super.key, required this.hub, required this.child});
  final FilesHub hub;
  final Widget child;
  @override
  State<HubUser> createState() => _HubUserState();
}

class _HubUserState extends State<HubUser> {
  @override
  void initState() {
    super.initState();
    // Its listeners can't rebuild while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.hub.enter();
      _in = mounted;
    });
  }

  bool _in = false;
  @override
  void dispose() {
    if (_in) widget.hub.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// One folder in a tab of its own.
class FilesTab extends StatefulWidget {
  const FilesTab(this.spot, {super.key});
  final Spot spot;
  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> {
  late final Pane _pane = Pane(AppScope.read(context).files, spot: widget.spot);

  @override
  void dispose() {
    _pane.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: SafeArea(child: HubUser(hub: _pane.hub, child: Column(children: [Expanded(child: Browser(_pane)), TransferStrip(_pane.hub)]))));
}

/// The files of all devices.
class FilesPage extends StatefulWidget {
  const FilesPage(this.memory, {super.key});
  final FilesMemory memory;
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  FilesMemory get _at => widget.memory;
  FilesHub get _hub => _at.hub;

  @override
  void initState() {
    super.initState();
    for (final x in [_at.left, _at.right]) {
      if (x != null) unawaited(x.load(quiet: true));
    }
  }

  void _go(Spot s) => setState(() {
        _at.tool = null;
        final pane = _at.active;
        pane == null ? _at.left = Pane(_hub, spot: s) : unawaited(pane.go(s));
      });

  void _tool(FileTool t) => _hub.m.tabs ? openTool(context, t) : setState(() => _at.tool = t);

  void _split() => setState(() {
        final on = !_at.dual;
        _hub.m.set('dual', on);
        if (!on) return setState(() => _at.onRight = false);
        _at.right ??= Pane(_hub, spot: _at.left!.spot);
      });

  @override
  Widget build(BuildContext context) => HubUser(hub: _hub, child: Native.isPhone || MediaQuery.sizeOf(context).width < 720 ? _phone(context) : _desktop(context));

  Widget _phone(BuildContext context) {
    final pane = _at.left, tool = _at.tool;
    if (tool == null && pane == null) return Column(children: [Expanded(child: PlacesList(_hub, onSpot: _go, onTool: _tool)), TransferStrip(_hub, onOpen: () => _tool(FileTool.transfers))]);
    void home() => setState(() {
          if (tool != null) return _at.tool = null;
          _at.left?.dispose();
          _at.left = null;
        });
    if (tool != null) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) => popped || behindTab(context) ? null : home(),
        child: Column(children: [
          Row(children: [
            IconButton(tooltip: 'Back', onPressed: home, icon: const Icon(Icons.arrow_back)),
            Text(tool.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ]),
          Expanded(child: ToolView(tool)),
        ]),
      );
    }
    return Column(children: [
      Expanded(child: Browser(pane!, onLeave: home)),
      TransferStrip(_hub, onOpen: () => _tool(FileTool.transfers)),
    ]);
  }

  Widget _desktop(BuildContext context) {
    final c = Leaf.of(context), tool = _at.tool;
    if (_at.left == null) {
      final own = _hub.m.ownFolders;
      _at.left = Pane(_hub, spot: (device: null, path: own['downloads'] ?? own['documents'] ?? ''));
    }
    if (_at.dual) _at.right ??= Pane(_hub, spot: _at.left!.spot);
    final left = _at.left!, right = _at.dual ? _at.right : null;
    Widget side(Pane pane, Pane? other, bool isRight) => Listener(
          onPointerDown: (_) => _at.onRight != isRight ? setState(() => _at.onRight = isRight) : null,
          child: DecoratedBox(
            decoration: BoxDecoration(border: Border(top: BorderSide(width: 2, color: right != null && _at.onRight == isRight ? c.accent : Colors.transparent))),
            child: Browser(pane, key: ObjectKey(pane), other: other, onSplit: isRight ? null : _split, split: right != null),
          ),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        width: 216,
        decoration: BoxDecoration(border: Border(right: BorderSide(color: c.line))),
        child: ListenableBuilder(listenable: _at.active!, builder: (_, _) => PlacesList(_hub, onSpot: _go, onTool: _tool, spot: _at.active!.spot, tool: tool)),
      ),
      Expanded(
        child: Column(children: [
          Expanded(
            child: tool != null
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Padding(
                        padding: const EdgeInsets.fromLTRB(24, 18, 24, 6),
                        child: Text(tool.label, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
                    Expanded(child: ToolView(tool)),
                  ])
                : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(child: side(left, right, false)),
                    if (right != null) ...[Container(width: 1, color: c.line), Expanded(child: side(right, left, true))],
                  ]),
          ),
          TransferStrip(_hub, onOpen: () => _tool(FileTool.transfers)),
        ]),
      ),
    ]);
  }
}

/// One line about what travels now. Nothing without transfers.
class TransferStrip extends StatelessWidget {
  const TransferStrip(this.hub, {super.key, this.onOpen});
  final FilesHub hub;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return ListenableBuilder(
        listenable: Listenable.merge([hub.jobs, hub]),
        builder: (context, _) {
          final going = hub.jobs.value.where((j) => j.state == JobState.running || j.state == JobState.queued).toList();
          if (going.isEmpty) return const SizedBox();
          final done = going.fold(0, (n, j) => n + j.tally.bytes), all = going.fold(0, (n, j) => n + j.tally.allBytes), speed = going.fold(0, (n, j) => n + j.speed);
          return Material(
            color: c.panel,
            child: InkWell(
              onTap: onOpen ?? () => openTool(context, FileTool.transfers),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                child: Row(spacing: 14, children: [
                  Icon(Icons.swap_vert, size: 18, color: c.accent),
                  Expanded(
                      child: Text(
                          '${going.length == 1 ? going.single.title : '${going.length} transfers'}, ${sizeText(done)} of ${sizeText(all)}${speed > 0 ? ', ${sizeText(speed)}/s' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis)),
                  SizedBox(width: 110, child: LinearProgressIndicator(value: all == 0 ? null : (done / all).clamp(0, 1), borderRadius: BorderRadius.circular(3), backgroundColor: c.line)),
                ]),
              ),
            ),
          );
        });
  }
}
