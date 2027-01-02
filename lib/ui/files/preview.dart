import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_model.dart';
import '../../core/features.dart';
import '../../core/save_files.dart';
import '../../files/copier.dart' show sizeText;
import '../../files/hub.dart';
import '../../files/names.dart';
import '../../platform/native.dart';
import '../common.dart';
import '../editors.dart';
import '../theme.dart';
import '../workspace.dart';
import 'file_actions.dart';
import 'files_page.dart' show HubUser;

const _textEndings = 'txt md csv json xml html htm log ini cfg conf yaml yml toml bat cmd ps1 sh dart js ts css py java kt c cpp h cs go rs sql srt vtt';
final _texts = _textEndings.split(' ').toSet();
bool isText(String name) => _texts.contains(name.substring(name.lastIndexOf('.') + 1).toLowerCase());

/// The small picture of a file in a list, or the sign of its kind.
class FileThumb extends StatefulWidget {
  const FileThumb(this.hub, this.folder, this.entry, {super.key, required this.size});
  final FilesHub hub;
  final Spot folder;
  final FileEntry entry;
  final double size;
  @override
  State<FileThumb> createState() => _FileThumbState();
}

class _FileThumbState extends State<FileThumb> {
  Uint8List? _bytes;
  Timer? _soon;

  bool get _local => widget.folder.device == null;
  bool get _shown {
    final k = widget.entry.kind, hub = widget.hub;
    return (k == FileKind.picture || k == FileKind.video && (Native.isPhone || Native.isWindows || !_local)) && hub.m.on(Feature.previews) && hub.budget.thumbs && hub.budget.why.isEmpty;
  }

  @override
  void initState() {
    super.initState();
    _get();
  }

  @override
  void didUpdateWidget(FileThumb old) {
    super.didUpdateWidget(old);
    if (old.folder == widget.folder && old.entry.name == widget.entry.name && old.entry.modified == widget.entry.modified) return;
    _bytes = null;
    _get();
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }

  void _get() {
    _soon?.cancel();
    if (!_shown || _local && widget.entry.kind == FileKind.picture) return;
    final e = widget.entry;
    // Not for what only passes by while the person scrolls.
    _soon = Timer(const Duration(milliseconds: 120), () async {
      try {
        final b = await widget.hub.thumb(widget.hub.below(widget.folder, e.name), e, widget.size > 60 ? 320 : 96);
        if (mounted && e == widget.entry) setState(() => _bytes = b);
      } on Object {
        // The sign of its kind stays.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), e = widget.entry, size = widget.size;
    final sign = Icon(fileIcon(e.kind), size: size > 60 ? 44 : size * .7, color: e.dir ? c.accent : c.muted);
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    final ImageProvider? image = !_shown
        ? null
        : _bytes != null
            ? ResizeImage(MemoryImage(_bytes!), width: pixels, height: pixels, policy: ResizeImagePolicy.fit)
            : _local && e.kind == FileKind.picture && e.size < 60 << 20
                ? ResizeImage(FileImage(File(widget.hub.below(widget.folder, e.name).path)), width: pixels, height: pixels, policy: ResizeImagePolicy.fit)
                : null;
    return SizedBox(
      width: size,
      height: size,
      child: image == null
          ? Center(child: sign)
          : ClipRRect(
              borderRadius: BorderRadius.circular(size > 60 ? 8 : 5),
              child: Image(
                  image: image,
                  fit: size > 60 ? BoxFit.contain : BoxFit.cover,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                  frameBuilder: (_, child, frame, now) => frame == null && !now ? Center(child: sign) : child,
                  errorBuilder: (_, _, _) => Center(child: sign))),
    );
  }
}

/// A picture or a text, without another app.
class PreviewPage extends StatefulWidget {
  const PreviewPage(this.hub, {super.key, required this.folder, required this.entry, this.others = const []});
  final FilesHub hub;
  final Spot folder;
  final FileEntry entry;

  /// The pictures before and after it.
  final List<FileEntry> others;
  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  late FileEntry _now = widget.entry;
  Stop _stop = Stop();
  String? _path, _text, _problem;
  bool _cut = false;
  static const _textLimit = 262144;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Spot get _spot => widget.hub.below(widget.folder, _now.name);

  Future<void> _load() async {
    _stop();
    final stop = _stop = Stop(), e = _now, s = _spot;
    setState(() => _path = _text = _problem = null);
    try {
      if (e.kind == FileKind.picture) {
        final path = await widget.hub.here(s, e, stop: stop);
        if (mounted && !stop.stopped) setState(() => _path = path);
      } else {
        final b = base64.decode(await widget.hub.call(s.device, 'text', {'path': s.path, 'length': _textLimit}, stop: stop) as String);
        if (mounted && !stop.stopped) {
          setState(() {
            _text = _read(b);
            _cut = e.size > b.length;
          });
        }
      }
    } on Object catch (x) {
      if (mounted && !stop.stopped) setState(() => _problem = '${FileProblem.from(x)}');
    }
  }

  static String _read(Uint8List b) {
    if (b.length >= 2 && b[0] == 0xff && b[1] == 0xfe) {
      final d = ByteData.sublistView(b);
      return String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) d.getUint16(i, Endian.little)]);
    }
    return utf8.decode(b, allowMalformed: true).replaceFirst('\ufeff', '');
  }

  void _step(int by) {
    final i = widget.others.indexWhere((e) => e.name == _now.name) + by;
    if (i < 0 || i >= widget.others.length) return;
    _now = widget.others[i];
    _load();
  }

  Future<void> _edit() => attempt(context, () async {
        final m = AppScope.read(context), path = _path!, e = _now, local = widget.folder.device == null;
        final png = await HubPictures.png(path);
        if (!mounted) return;
        await openPage(context, id: ('edit', path), title: e.name.split('/').last, icon: Icons.edit_outlined,
            page: (_) => ImageEditor(
                png: png,
                onSave: (out) async {
                  // The original stays as it is.
                  final folder = local ? File(path).parent.path : m.shotFolder;
                  final name = e.name.split('/').last, dot = name.lastIndexOf('.');
                  final to = await freePath(folder, '${dot < 0 ? name : name.substring(0, dot)} edited', 'png');
                  await File(to).writeAsBytes(out, flush: true);
                  await Native.scan([to]);
                  m.say('Saved ${to.split(RegExp(r'[/\\]')).last}');
                }));
      });

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), i = widget.others.indexWhere((e) => e.name == _now.name), many = widget.others.length > 1;
    final pixels = (MediaQuery.sizeOf(context).longestSide * MediaQuery.devicePixelRatioOf(context)).round();
    final Widget body;
    if (_problem != null) {
      body = Empty("This can't be shown", _problem!);
    } else if (_path != null) {
      body = InteractiveViewer(
          maxScale: 12,
          child: Center(
              child: Image(
                  image: ResizeImage(FileImage(File(_path!)), width: pixels * 2, height: pixels * 2, policy: ResizeImagePolicy.fit),
                  errorBuilder: (_, _, _) => const Empty("This picture can't be shown", 'Open it in its app instead.'))));
    } else if (_text != null) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_cut) Container(color: c.panel, padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8), child: const Text('This is the first part of a large file.')),
        Expanded(child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: SelectableText(_text!, style: mono.copyWith(height: 1.5)))),
      ]);
    } else {
      body = const Center(child: CircularProgressIndicator());
    }
    return HubUser(
      hub: widget.hub,
      child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_now.name.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              Text('${sizeText(_now.size)}, ${when(_now.modified)}${many ? ', ${i + 1} of ${widget.others.length}' : ''}', style: TextStyle(fontSize: 12, color: c.muted)),
            ]),
            actions: [
              if (many) ...[
                IconButton(tooltip: 'Previous', onPressed: i > 0 ? () => _step(-1) : null, icon: const Icon(Icons.chevron_left)),
                IconButton(tooltip: 'Next', onPressed: i < widget.others.length - 1 ? () => _step(1) : null, icon: const Icon(Icons.chevron_right)),
              ],
              if (_path != null) IconButton(tooltip: 'Edit', onPressed: _edit, icon: const Icon(Icons.edit_outlined)),
              if (_text != null)
                IconButton(
                    tooltip: 'Copy all',
                    onPressed: () async {
                      final m = AppScope.read(context);
                      await Clipboard.setData(ClipboardData(text: _text!));
                      m.say('Copied');
                    },
                    icon: const Icon(Icons.copy)),
              IconButton(
                  tooltip: 'Open in its app',
                  onPressed: () => attempt(context, () async {
                        final m = AppScope.read(context);
                        final path = await waitFor(context, 'Getting the file', (stop) => widget.hub.here(_spot, _now, stop: stop));
                        if (path != null && !await Native.openFile(path)) m.say('No app can open this file');
                      }),
                  icon: const Icon(Icons.open_in_new)),
              const SizedBox(width: 8),
            ],
          ),
          body: body,
        ),
      ),
      ),
    );
  }
}

class HubPictures {
  /// Any picture that this device can show, as PNG, for the editor.
  static Future<Uint8List> png(String path) async {
    if (path.toLowerCase().endsWith('.png')) return File(path).readAsBytes();
    final b = await FilesHub.makeThumb(path, 6000);
    if (b == null) throw FileProblem("This picture can't be edited.");
    return b;
  }
}
