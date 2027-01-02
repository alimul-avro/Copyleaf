import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;

import '../app_model.dart';
import '../core/store.dart';
import 'common.dart';
import 'theme.dart';
import 'workspace.dart';
import '../platform/native.dart';

Future<void> openEditor(BuildContext context, AppModel model, Clip clip) async {
  final Formats f;
  try {
    f = await model.store.formats(clip.id);
  } on Exception catch (e) {
    return model.say('$e');
  }
  if (!context.mounted || f['files'] != null) return;
  final picture = f['png'] != null, name = clip.title.isEmpty ? clip.preview : clip.title;
  await openPage(context, id: ('clip', clip.id), title: picture ? 'Edit picture' : name, icon: picture ? Icons.image_outlined : Icons.notes,
      page: (_) => picture ? ImageEditor(clip: clip, png: f['png']!) : TextEditor(clip: clip, formats: f));
}

/// Edits plain text, or the code of an HTML clip. Without a clip, it makes a new one.
class TextEditor extends StatefulWidget {
  const TextEditor({super.key, this.clip, this.formats = const {}, this.folder});
  final Clip? clip;
  final Formats formats;
  final String? folder;
  @override
  State<TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<TextEditor> {
  late final _title = TextEditingController(text: widget.clip?.title);
  late final String _plain = Store.textOf(widget.formats) ?? '';
  late final String? _html = switch (widget.formats['html']) { null => null, final h => utf8.decode(h, allowMalformed: true) };
  late final _text = TextEditingController(text: _plain);
  bool _asHtml = false;
  late String _start;
  final _undo = UndoHistoryController();

  @override
  void initState() {
    super.initState();
    _start = _plain;
  }

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    _undo.dispose();
    super.dispose();
  }

  bool get _changed => _text.text != _start || _title.text != (widget.clip?.title ?? '');

  Future<void> _save() async {
    final model = AppScope.read(context), nav = Navigator.of(context), clip = widget.clip;
    if (_text.text.trim().isEmpty) return model.say('Write something first');
    await attempt(context, () async {
      final Formats f;
      if (_text.text == _start && clip != null) {
        f = widget.formats;
      } else {
        f = _asHtml ? {'html': utf8.encode(_text.text)} : textClip(_text.text);
      }
      if (clip == null) {
        await model.store.add(f, title: _title.text.trim(), folder: widget.folder);
      } else {
        await model.store.update(clip.id, f, title: _title.text.trim());
      }
      nav.pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final nav = Navigator.of(context);
        if (!_changed || await confirm(context, 'Discard your changes?', "This clip has changes that aren't saved.", 'Discard')) {
          nav.pop();
        }
      },
      child: CallbackShortcuts(
        bindings: {Press(AppScope.read(context), Hotkey.save): _save},
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.clip == null ? 'New clip' : 'Edit clip', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
            actions: [
              ValueListenableBuilder(
                valueListenable: _undo,
                builder: (_, v, _) => Row(children: [
                  IconButton(tooltip: 'Undo', onPressed: v.canUndo ? _undo.undo : null, icon: const Icon(Icons.undo)),
                  IconButton(tooltip: 'Redo', onPressed: v.canRedo ? _undo.redo : null, icon: const Icon(Icons.redo)),
                ]),
              ),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: FilledButton(onPressed: _save, child: const Text('Save'))),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
              TextField(controller: _title, decoration: const InputDecoration(hintText: 'Title (optional)')),
              if (_html != null)
                Row(spacing: 12, children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [ButtonSegment(value: false, label: Text('Text')), ButtonSegment(value: true, label: Text('HTML code'))],
                    selected: {_asHtml},
                    onSelectionChanged: (s) => setState(() {
                      _asHtml = s.first;
                      _start = _text.text = _asHtml ? _html : _plain;
                    }),
                  ),
                  if (!_asHtml)
                    Expanded(child: Text('Saving edited text here removes its formatting.', style: TextStyle(fontSize: 13, color: c.muted))),
                ]),
              Expanded(
                child: TextField(
                  controller: _text,
                  undoController: _undo,
                  autofocus: true,
                  expands: true,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  style: _asHtml ? mono : const TextStyle(fontSize: 15, height: 1.5),
                  decoration: const InputDecoration(hintText: 'Write or paste here'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

enum _Tool { crop, pen, arrow, box, text, blur }

class _Mark {
  _Mark(this.tool, this.color, this.width, Offset at) : points = [at, at];
  final _Tool tool;
  final Color color;
  final double width;
  List<Offset> points;
  String text = '';
  Rect get rect => Rect.fromPoints(points.first, points.last);
}

/// Draws on a picture and crops it. All positions are in picture pixels.
class ImageEditor extends StatefulWidget {
  const ImageEditor({super.key, this.clip, required this.png, this.onSave});
  final Clip? clip;

  /// Takes the result when the picture is a file, not a clip.
  final Future<void> Function(Uint8List png)? onSave;
  final Uint8List png;
  @override
  State<ImageEditor> createState() => _ImageEditorState();
}

class _ImageEditorState extends State<ImageEditor> {
  ui.Image? _image;
  Rect _crop = Rect.zero;
  final _marks = <_Mark>[];
  _Mark? _drawing;
  _Tool _tool = _Tool.pen;
  Color _color = _colors.first;
  static const _colors = [Color(0xffd3222f), Color(0xff00705c), Color(0xff1f4fe0), Color(0xfff2b705), Color(0xff000000), Color(0xffffffff)];
  static const _colorNames = ['Red', 'Green', 'Blue', 'Yellow', 'Black', 'White'];

  @override
  void initState() {
    super.initState();
    ui.decodeImageFromList(widget.png, (i) {
      if (!mounted) return i.dispose();
      setState(() {
        _image = i;
        _crop = Offset.zero & Size(i.width.toDouble(), i.height.toDouble());
      });
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  double get _pen => math.max(2, math.max(_image!.width, _image!.height) / 300);

  Future<void> _end() async {
    final m = _drawing;
    if (m == null) return;
    setState(() => _drawing = null);
    if (m.tool == _Tool.text) {
      final s = await askText(context, 'Add text', ok: 'Add');
      if (s == null || s.trim().isEmpty || !mounted) return;
      m.text = s.trim();
    } else if (m.tool == _Tool.crop) {
      final r = m.rect.intersect(_crop);
      if (r.width >= 4 && r.height >= 4) {
        setState(() => _crop = Rect.fromLTRB(r.left.roundToDouble(), r.top.roundToDouble(), r.right.roundToDouble(), r.bottom.roundToDouble()));
      }
      return;
    } else if (m.tool != _Tool.pen && m.rect.longestSide < 3) {
      return;
    }
    setState(() => _marks.add(m));
  }

  Future<Uint8List> _render() async {
    final rec = ui.PictureRecorder(), canvas = Canvas(rec);
    canvas.translate(-_crop.left, -_crop.top);
    _paint(canvas, _image!, _marks);
    final picture = rec.endRecording();
    final out = await picture.toImage(_crop.width.round(), _crop.height.round());
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    out.dispose();
    return data!.buffer.asUint8List();
  }

  Future<void> _save({required bool copy}) async {
    final model = AppScope.read(context), nav = Navigator.of(context), clip = widget.clip;
    await attempt(context, () async {
      final Formats f = {'png': await _render()};
      if (!copy && widget.onSave != null) {
        await widget.onSave!(f['png']!);
      } else if (copy || clip == null) {
        await model.addResult(f);
      } else {
        await model.store.update(clip.id, f);
      }
      nav.pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), image = _image;
    final changed = image != null && (_marks.isNotEmpty || _crop.width != image.width || _crop.height != image.height);
    return PopScope(
      canPop: !changed,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final nav = Navigator.of(context);
        if (await confirm(context, 'Discard your changes?', "This picture has changes that aren't saved.", 'Discard')) nav.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Edit picture', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
          actions: [
            IconButton(
              tooltip: 'Undo',
              onPressed: changed
                  ? () => setState(() {
                        if (_marks.isNotEmpty) {
                          _marks.removeLast();
                        } else {
                          _crop = Offset.zero & Size(image.width.toDouble(), image.height.toDouble());
                        }
                      })
                  : null,
              icon: const Icon(Icons.undo),
            ),
            TextButton(onPressed: image == null ? null : () => _save(copy: true), child: const Text('Copy')),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: FilledButton(onPressed: image == null ? null : () => _save(copy: false), child: const Text('Save'))),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: image == null
                ? const Center(child: CircularProgressIndicator())
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: LayoutBuilder(builder: (_, box) {
                      final scale = math.min(1.0, math.min(box.maxWidth / _crop.width, box.maxHeight / _crop.height));
                      Offset at(Offset o) => o / scale + _crop.topLeft;
                      return Center(
                        child: MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          child: GestureDetector(
                            onPanDown: (d) => _drawing = _Mark(_tool, _color, _pen, at(d.localPosition)),
                            onPanUpdate: (d) => setState(() {
                              final m = _drawing;
                              if (m == null) return;
                              if (m.tool == _Tool.pen) {
                                m.points.add(at(d.localPosition));
                              } else {
                                m.points = [m.points.first, at(d.localPosition)];
                              }
                            }),
                            onPanEnd: (_) => _end(),
                            onTapUp: (_) => _end(),
                            onPanCancel: () {
                              if (_tool != _Tool.text) _drawing = null;
                            },
                            child: ClipRect(
                              child: CustomPaint(
                                size: _crop.size * scale,
                                painter: _EditPainter(image, _crop, scale, [..._marks, ?_drawing]),
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
          ),
          Container(
            color: c.panel,
            padding: const EdgeInsets.all(10),
            child: SafeArea(
              top: false,
              child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, runSpacing: 6, children: [
                for (final (t, icon, name) in const [
                  (_Tool.crop, Icons.crop, 'Crop'),
                  (_Tool.pen, Icons.edit, 'Pen'),
                  (_Tool.arrow, Icons.north_east, 'Arrow'),
                  (_Tool.box, Icons.crop_square, 'Box'),
                  (_Tool.text, Icons.title, 'Text'),
                  (_Tool.blur, Icons.blur_on, 'Hide an area'),
                ])
                  IconButton(
                      tooltip: name,
                      isSelected: _tool == t,
                      style: IconButton.styleFrom(backgroundColor: _tool == t ? c.selected : null, foregroundColor: _tool == t ? c.accent : c.text),
                      onPressed: () => setState(() => _tool = t),
                      icon: Icon(icon)),
                const SizedBox(width: 12),
                for (final (i, color) in _colors.indexed)
                  IconButton(
                    tooltip: _colorNames[i],
                    isSelected: _color == color,
                    onPressed: () => setState(() => _color = color),
                    icon: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(color: _color == color ? c.accent : c.muted, width: _color == color ? 3 : 1)),
                    ),
                  ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

void _paint(Canvas canvas, ui.Image image, List<_Mark> marks) {
  canvas.drawImage(image, Offset.zero, Paint());
  for (final m in marks) {
    final p = Paint()
      ..color = m.color
      ..strokeWidth = m.width
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (m.tool) {
      case _Tool.pen:
        final path = Path()..moveTo(m.points.first.dx, m.points.first.dy);
        for (final o in m.points.skip(1)) {
          path.lineTo(o.dx, o.dy);
        }
        canvas.drawPath(path, p);
      case _Tool.box:
        canvas.drawRect(m.rect, p);
      case _Tool.arrow:
        final a = m.points.first, b = m.points.last, dir = (b - a).direction, head = m.width * 6;
        canvas.drawLine(a, b, p);
        for (final turn in [-.5, .5]) {
          canvas.drawLine(b, b - Offset.fromDirection(dir + turn, head), p);
        }
      case _Tool.text:
        final t = TextPainter(
            text: TextSpan(text: m.text, style: TextStyle(fontFamily: 'Instrument Sans', color: m.color, fontSize: m.width * 9, fontWeight: FontWeight.w600)),
            textDirection: TextDirection.ltr)
          ..layout();
        t.paint(canvas, m.points.last - Offset(0, t.height / 2));
        t.dispose();
      case _Tool.blur:
        // Solid blocks. A blur can be undone well enough to read text.
        final r = m.rect.intersect(Offset.zero & Size(image.width.toDouble(), image.height.toDouble()));
        if (r.isEmpty) break;
        final step = math.max(6.0, m.width * 4);
        var i = 0;
        for (var y = r.top; y < r.bottom; y += step) {
          for (var x = r.left; x < r.right; x += step, i++) {
            final shade = 120 + (i * 53) % 70;
            canvas.drawRect(Rect.fromLTRB(x, y, math.min(x + step, r.right), math.min(y + step, r.bottom)),
                Paint()..color = Color.fromARGB(255, shade, shade, shade)..isAntiAlias = false);
          }
        }
      case _Tool.crop:
        canvas.drawRect(m.rect, Paint()..color = const Color(0x5500705c));
        canvas.drawRect(m.rect, p..color = const Color(0xff4fd6b4));
    }
  }
}

class _EditPainter extends CustomPainter {
  _EditPainter(this.image, this.crop, this.scale, this.marks);
  final ui.Image image;
  final Rect crop;
  final double scale;
  final List<_Mark> marks;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.scale(scale);
    canvas.translate(-crop.left, -crop.top);
    _paint(canvas, image, marks);
  }

  @override
  bool shouldRepaint(_EditPainter old) => true;
}
