import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../files/disk.dart' show IfExists;
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../platform/native.dart';
import '../theme.dart';

/// Files of this device by their paths, such as from Windows Explorer.
Future<Held?> heldFrom(FilesHub hub, List<String> paths, {bool move = false}) async {
  final some = [for (final x in paths) if (x.isNotEmpty) x];
  if (some.isEmpty) return null;
  return Held((device: null, path: p.dirname(some.first)), [
    for (final x in some) (path: x, name: p.basename(x).isEmpty ? x.replaceAll(RegExp(r'[\\:]'), '') : p.basename(x), dir: (await hub.call(null, 'stat', {'path': x}) as Map?)?['d'] == true),
  ], move: move);
}

/// A folder on the screen that takes files, from a list in Copyleaf and from other programs.
/// Shift moves, and everything else copies.
class DropZone extends StatefulWidget {
  const DropZone(this.hub, this.to, {super.key, required this.onDrop, required this.child});
  final FilesHub hub;
  final Spot to;
  final void Function(Held what) onDrop;
  final Widget child;

  /// Connects the zones to what Windows reports.
  static void listen() {
    Native.onDrag = _event;
  }

  static _DropZoneState? _over;

  static Future<void> _event(Map<Object?, Object?> e) async {
    final kind = e['kind'], view = WidgetsBinding.instance.platformDispatcher.implicitView;
    _DropZoneState? zone;
    if (kind != 'leave' && view != null) {
      final at = Offset((e['x']! as int).toDouble(), (e['y']! as int).toDouble()) / view.devicePixelRatio, found = HitTestResult();
      WidgetsBinding.instance.hitTestInView(found, at, view.viewId);
      for (final x in found.path) {
        if (x.target case RenderMetaData(metaData: final _DropZoneState s) when s.takes) {
          zone = s;
          break;
        }
      }
    }
    if (kind == 'drop') {
      _light(null);
      if (zone == null) return;
      try {
        final what = await heldFrom(zone.widget.hub, (e['paths']! as String).split('\n'), move: e['shift'] == true);
        if (what != null && zone.mounted) zone.widget.onDrop(what);
      } on Object catch (x) {
        zone.widget.hub.m.say('${FileProblem.from(x)}');
      }
      return;
    }
    _light(zone);
    await Native.acceptDrop(zone != null);
  }

  static void _light(_DropZoneState? z) {
    if (_over == z) return;
    if (_over?.mounted ?? false) _over!._set(false);
    (_over = z)?._set(true);
  }

  @override
  State<DropZone> createState() => _DropZoneState();
}

class _DropZoneState extends State<DropZone> {
  bool _on = false;
  bool get takes => widget.to.path.isNotEmpty && widget.hub.canChange(widget.to);
  void _set(bool on) => setState(() => _on = on);

  @override
  void dispose() {
    if (DropZone._over == this) DropZone._over = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MetaData(
        metaData: this,
        behavior: HitTestBehavior.translucent,
        child: DragTarget<Held>(
          onWillAcceptWithDetails: (d) =>
              takes && d.data.from != widget.to && !d.data.paths.any((x) => d.data.from.device == widget.to.device && x.path == widget.to.path),
          onAcceptWithDetails: (d) =>
              widget.onDrop(Held(d.data.from, d.data.paths, move: HardwareKeyboard.instance.isShiftPressed && widget.hub.canChange(d.data.from))),
          builder: (context, over, _) => DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                  border: Border.all(width: 2, color: over.isEmpty && !_on ? Colors.transparent : Leaf.of(context).accent), borderRadius: BorderRadius.circular(8)),
              child: widget.child),
        ),
      );
}

/// Something that can be dragged to a folder in Copyleaf, or out of the window.
class DragFiles extends StatefulWidget {
  const DragFiles(this.hub, {super.key, required this.what, required this.label, required this.child});
  final FilesHub hub;
  final Held Function() what;
  final String label;
  final Widget child;
  @override
  State<DragFiles> createState() => _DragFilesState();
}

class _DragFilesState extends State<DragFiles> {
  bool _gone = false;

  void _update(DragUpdateDetails d) {
    if (_gone || !Native.isWindows) return;
    final size = MediaQuery.sizeOf(context), what = widget.what();
    if (what.from.device != null || (Offset.zero & size).contains(d.globalPosition)) return;
    // From here on, Windows shows where the files can go.
    _gone = true;
    unawaited(Native.dragOut([for (final x in what.paths) x.path]));
  }

  /// Files of another device aren't on this PC, so that Explorer can't take them. They travel to
  /// the folder that it shows.
  Future<void> _end(DraggableDetails d) async {
    final gone = _gone, what = widget.what(), hub = widget.hub;
    _gone = false;
    if (d.wasAccepted || gone || !Native.isWindows || what.from.device == null) return;
    final folder = await Native.folderUnderMouse();
    if (folder == null || folder.isEmpty) return;
    try {
      // Never replaces anything, because this can't ask in front of another window.
      if (await hub.send(what, (device: null, path: folder), IfExists.keepBoth)) hub.m.say('Copying to ${p.basename(folder)}');
    } on Object catch (e) {
      hub.m.say('${FileProblem.from(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return Draggable<Held>(
      data: widget.what(),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragUpdate: _update,
      onDragEnd: _end,
      feedback: Material(
        color: Colors.transparent,
        child: Container(
            margin: const EdgeInsets.only(left: 14, top: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(color: c.text, borderRadius: BorderRadius.circular(8)),
            child: Text('${widget.label}   Shift moves', style: TextStyle(color: c.bg, fontSize: 13))),
      ),
      child: widget.child,
    );
  }
}
