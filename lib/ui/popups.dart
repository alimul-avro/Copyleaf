import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;

import '../app_model.dart';
import '../core/features.dart';
import '../core/store.dart';
import '../core/text_actions.dart';
import '../platform/native.dart';
import 'theme.dart';
import 'timeline.dart';

/// Opens at the cursor. Enter or a click pastes, and Shift, Ctrl and Alt change how.
class PasteMenu extends StatefulWidget {
  const PasteMenu({super.key});
  @override
  State<PasteMenu> createState() => _PasteMenuState();
}

class _PasteMenuState extends State<PasteMenu> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  int? _index;
  View _view = const HistoryView();
  static const _rowHeight = 44.0;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _paste(Clip c) {
    final keys = HardwareKeyboard.instance;
    AppScope.read(context).paste(c,
        how: keys.isShiftPressed
            ? PasteAs.plain
            : keys.isControlPressed
                ? PasteAs.file
                : keys.isAltPressed
                    ? PasteAs.title
                    : PasteAs.normal);
  }

  void _move(int to, int count) {
    if (count == 0) return;
    setState(() => _index = to.clamp(0, count - 1));
    _show(_index!);
  }

  void _show(int i) {
    if (!_scroll.hasClients) return;
    final top = i * _rowHeight, view = _scroll.position.viewportDimension;
    if (top < _scroll.offset) _scroll.jumpTo(top);
    if (top + _rowHeight > _scroll.offset + view) _scroll.jumpTo(top + _rowHeight - view);
  }

  @override
  Widget build(BuildContext context) {
    final model = AppScope.of(context), c = Leaf.of(context);
    final clips = model.store.list(_view, query: _query.text);
    if (_index == null) {
      _index = model.pasteStart(clips);
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _show(_index!) : null);
    }
    final int at = math.min(_index!, math.max(0, clips.length - 1));
    final views = <(String, View)>[
      ('History', const HistoryView()),
      ('Pinned', const PinnedView()),
      for (final f in model.store.folders)
        if (!f.locked) (f.name, FolderView(f.id)),
    ];
    bool same(View v) => v is FolderView ? _view is FolderView && (_view as FolderView).id == v.id : v.runtimeType == _view.runtimeType;
    void turn(int by) {
      final i = views.indexWhere((v) => same(v.$2));
      setState(() {
        _view = views[(i + by) % views.length].$2;
        _index = 0;
      });
    }

    KeyEventResult onKey(FocusNode _, KeyEvent e) {
      if (e is KeyUpEvent) return KeyEventResult.ignored;
      final k = e.logicalKey;
      // Keys can arrive faster than the menu is drawn again.
      final at = math.min(_index!, math.max(0, clips.length - 1));
      if (k == LogicalKeyboardKey.escape) {
        model.closePopup();
      } else if (k == LogicalKeyboardKey.arrowDown) {
        _move(at + 1, clips.length);
      } else if (k == LogicalKeyboardKey.arrowUp) {
        _move(at - 1, clips.length);
      } else if (k == LogicalKeyboardKey.pageDown) {
        _move(at + 8, clips.length);
      } else if (k == LogicalKeyboardKey.pageUp) {
        _move(at - 8, clips.length);
      } else if (k == LogicalKeyboardKey.tab) {
        turn(HardwareKeyboard.instance.isShiftPressed ? views.length - 1 : 1);
      } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
        if (clips.isNotEmpty && e is KeyDownEvent) _paste(clips[at]);
      } else {
        // The number keys paste directly until the person starts to search. The physical
        // key counts, because Shift turns 1 into another character.
        final digit = e.physicalKey.usbHidUsage - PhysicalKeyboardKey.digit1.usbHidUsage;
        if (_query.text.isEmpty && digit >= 0 && digit < 9 && e is KeyDownEvent) {
          if (digit < clips.length) _paste(clips[digit]);
        } else {
          return KeyEventResult.ignored;
        }
      }
      return KeyEventResult.handled;
    }

    return Scaffold(
      body: Focus(
        onKeyEvent: onKey,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(border: Border.all(color: c.line), borderRadius: BorderRadius.circular(8)),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              child: TextField(
                controller: _query,
                autofocus: true,
                onChanged: (_) => setState(() => _index = 0),
                decoration: InputDecoration(
                    hintText: 'Search and press Enter', prefixIcon: Icon(Icons.search, size: 20, color: c.muted)),
              ),
            ),
            SizedBox(
              height: 32,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                for (final (name, v) in views)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: TextButton(
                      onPressed: () => setState(() {
                        _view = v;
                        _index = 0;
                      }),
                      style: TextButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          foregroundColor: same(v) ? c.accent : c.muted,
                          backgroundColor: same(v) ? c.selected : null),
                      child: Text(name, style: const TextStyle(fontSize: 13)),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: clips.isEmpty
                  ? Center(child: Text(_query.text.isEmpty ? 'Nothing here yet' : 'No matching clips', style: TextStyle(color: c.muted)))
                  : ListView.builder(
                      controller: _scroll,
                      itemExtent: _rowHeight,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: clips.length,
                      itemBuilder: (_, i) => _row(c, clips[i], i, i == at)),
            ),
            Container(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.line))),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(spacing: 6, children: [
                for (final (k, what) in const [('Shift', 'Plain'), ('Ctrl', 'File'), ('Alt', 'Title'), ('Tab', 'Folder')]) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(border: Border.all(color: c.muted), borderRadius: BorderRadius.circular(4)),
                    child: Text(k, style: const TextStyle(fontSize: 12)),
                  ),
                  Padding(padding: const EdgeInsets.only(right: 8), child: Text(what, style: TextStyle(fontSize: 12, color: c.muted))),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _row(Leaf c, Clip clip, int i, bool on) {
    final color = on ? c.onAccent : c.text, soft = on ? c.onAccent : c.muted;
    return Material(
      color: on ? c.accent : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        canRequestFocus: false,
        onTap: () => _paste(clip),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(spacing: 12, children: [
            Icon(clip.onPhone ? Icons.smartphone : Icons.desktop_windows_outlined, size: 17, color: soft),
            if (clip.kind == ClipKind.image) ClipImage(clip, width: 52, height: 34),
            Expanded(
              child: Text(clip.title.isEmpty ? clip.preview : clip.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (clip.kind == ClipKind.text && looksLikeCode(clip.preview) ? mono : const TextStyle(fontSize: 14)).copyWith(color: color)),
            ),
            if (i < 9) Text('${i + 1}', style: TextStyle(fontSize: 12, color: soft)),
          ]),
        ),
      ),
    );
  }
}

/// Covers the screen with a picture of itself, so the person can mark an area.
class CaptureOverlay extends StatefulWidget {
  const CaptureOverlay({super.key});
  @override
  State<CaptureOverlay> createState() => _CaptureOverlayState();
}

class _CaptureOverlayState extends State<CaptureOverlay> {
  Offset? _from, _to;
  bool _done = false;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Rect? get _rect => _from == null || _to == null ? null : Rect.fromPoints(_from!, _to!);

  Future<void> _finish(Rect? area, String then) async {
    final model = AppScope.read(context);
    if (model.screenshot == null || _done) return;
    _done = true;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final r = area == null ? null : Rect.fromLTRB(area.left * ratio, area.top * ratio, area.right * ratio, area.bottom * ratio);
    if (then == 'record') {
      await model.closePopup();
      return model.record(r == null ? CaptureArea.screen : CaptureArea.area, area: r);
    }
    if (then == 'translate') {
      await model.closePopup();
      return model.translateArea(r);
    }
    try {
      final (png, _) = await (Native.shotPng(r), model.closePopup()).wait;
      if (png == null) return;
      if (then == 'text') return await model.extractText(png);
      final clip = await model.finishShot(png, keep: then == 'edit', toFile: then == 'file');
      if (then == 'edit' && clip != null) {
        await Native.showMain();
        model.editRequests.add(clip);
      }
    } on Exception {
      model.say("The screenshot can't be saved");
    }
  }

  void _nudge(double x, double y) {
    if (_to == null) return;
    final d = Offset(x, y) / MediaQuery.devicePixelRatioOf(context);
    setState(() {
      _from = _from! + d;
      _to = _to! + d;
    });
  }

  @override
  Widget build(BuildContext context) {
    final png = AppScope.of(context).screenshot, r = _rect, c = Leaf.dark;
    if (png == null) return const SizedBox();
    final ratio = MediaQuery.devicePixelRatioOf(context), size = MediaQuery.sizeOf(context);
    final use = AppScope.of(context).overlayFor;
    final (first, purpose) = switch (use) {
      OverlayUse.shot => ('copy', ''),
      OverlayUse.record => ('record', ' to record'),
      OverlayUse.text => ('text', ' with text'),
      OverlayUse.translate => ('translate', ' to translate'),
    };
    final m = AppScope.of(context);
    bool can(String then) => switch (then) {
          'text' => m.on(Feature.extract),
          'translate' => m.on(Feature.translation),
          'record' => m.on(Feature.recording),
          _ => true,
        };
    final oneUse = use == OverlayUse.text || use == OverlayUse.translate;
    final marked = r != null && r.width > 3 && r.height > 3;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): AppScope.read(context).closePopup,
        const SingleActivator(LogicalKeyboardKey.enter): () => _finish(marked ? r : null, first),
        const SingleActivator(LogicalKeyboardKey.keyR): () => can('record') ? _finish(marked ? r : null, 'record') : null,
        const SingleActivator(LogicalKeyboardKey.keyS): () => _finish(marked ? r : null, 'file'),
        const SingleActivator(LogicalKeyboardKey.keyE): () => _finish(marked ? r : null, 'edit'),
        const SingleActivator(LogicalKeyboardKey.keyT): () => can('text') ? _finish(marked ? r : null, 'text') : null,
        const SingleActivator(LogicalKeyboardKey.keyL): () => can('translate') ? _finish(marked ? r : null, 'translate') : null,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _nudge(-1, 0),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _nudge(1, 0),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _nudge(0, -1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _nudge(0, 1),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.precise,
          child: Stack(fit: StackFit.expand, children: [
            Image.memory(png, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.none),
            GestureDetector(
              onPanDown: (d) => setState(() {
                _from = d.localPosition;
                _to = null;
              }),
              onPanUpdate: (d) => setState(() => _to = d.localPosition),
              // Text and translations need no choice after the area.
              onPanEnd: (_) {
                final a = _rect;
                if (oneUse && a != null && a.width > 3 && a.height > 3) _finish(a, first);
              },
              child: CustomPaint(painter: _ShadePainter(r, c.accent)),
            ),
            if (_from == null || !marked)
              Positioned(
                left: 0,
                right: 0,
                top: 40,
                child: Center(child: _panel(c, Text('Drag to choose an area$purpose. Press Enter for the full screen, or Esc to cancel.'))),
              ),
            if (r != null)
              Positioned(
                left: r.left,
                top: r.top > 30 ? r.top - 30 : r.top + 4,
                child: _panel(c, Text('${(r.width * ratio).round()} × ${(r.height * ratio).round()}', style: mono.copyWith(color: c.text))),
              ),
            if (marked && !oneUse)
              Positioned(
                left: r.left.clamp(8, math.max(8, size.width - (use == OverlayUse.shot ? 670 : 180))),
                top: r.bottom + 60 < size.height ? r.bottom + 8 : math.max(8, r.bottom - 60),
                child: _panel(
                    c,
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      for (final (name, icon, then) in use == OverlayUse.record
                          ? const [('Record (Enter)', Icons.fiber_manual_record, 'record')]
                          : const [
                              ('Copy (Enter)', Icons.copy, 'copy'),
                              ('Save (S)', Icons.save_alt, 'file'),
                              ('Edit (E)', Icons.draw_outlined, 'edit'),
                              ('Text (T)', Icons.document_scanner_outlined, 'text'),
                              ('Translate (L)', Icons.translate, 'translate'),
                              ('Record (R)', Icons.fiber_manual_record, 'record'),
                            ])
                        if (can(then))
                          TextButton.icon(
                            onPressed: () => _finish(r, then),
                            style: TextButton.styleFrom(foregroundColor: c.accent),
                            icon: Icon(icon, size: 17),
                            label: Text(name)),
                    ])),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _panel(Leaf c, Widget child) => Material(
        color: c.panel,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: DefaultTextStyle(style: TextStyle(fontFamily: 'Instrument Sans', color: c.text, fontSize: 14), child: child)),
      );
}

class _ShadePainter extends CustomPainter {
  _ShadePainter(this.rect, this.accent);
  final Rect? rect;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size, shade = Paint()..color = const Color(0x73000000), r = rect;
    if (r == null) return canvas.drawRect(all, shade);
    canvas.drawPath(Path.combine(PathOperation.difference, Path()..addRect(all), Path()..addRect(r)), shade);
    canvas.drawRect(r, Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_ShadePainter old) => old.rect != rect;
}
