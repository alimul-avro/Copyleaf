import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_model.dart';
import '../core/captures.dart';
import '../core/save_files.dart';
import '../files/copier.dart' show sizeText;
import '../files/hub.dart';
import '../platform/native.dart';
import 'common.dart';
import 'files/file_actions.dart' show count, when;
import 'files/preview.dart';
import 'theme.dart';
import 'workspace.dart';

void openCaptures(BuildContext context) => unawaited(openPage(context, id: 'captures', title: 'Screenshots and recordings', icon: Icons.photo_library_outlined, page: (_) => const CapturesPage()));

/// The screenshots and recordings that are files: look, edit, and delete some or all.
class CapturesPage extends StatefulWidget {
  const CapturesPage({super.key});
  @override
  State<CapturesPage> createState() => _CapturesPageState();
}

class _CapturesPageState extends State<CapturesPage> {
  List<Capture>? _all;
  bool? _video;
  bool _allowed = true;
  final _marked = <String>{};
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final m = AppScope.read(context);
    final allowed = await Native.filesAllowed(), all = await findCaptures(m);
    if (!mounted) return;
    setState(() {
      _allowed = allowed;
      _all = all;
      _marked.retainAll({for (final c in all) c.path});
    });
  }

  Spot _folder(Capture c) => (device: null, path: p.dirname(c.path));

  Future<void> _open(Capture c) async {
    final hub = AppScope.read(context).files;
    if (c.video) {
      if (Native.isPhone) {
        if (!await Native.openFile(c.path)) hub.m.say('No app can open this file');
        return;
      }
      await openPage(context, id: ('video', c.path), title: c.entry.name, icon: Icons.movie_outlined, page: (_) => VideoPage(c.path));
    } else {
      final beside = [for (final x in _all!) if (!x.video && p.dirname(x.path) == p.dirname(c.path)) x.entry];
      await openPage(context, id: ('preview', _folder(c), c.entry.name), title: c.entry.name, icon: Icons.image_outlined,
          page: (_) => PreviewPage(hub, folder: _folder(c), entry: c.entry, others: beside));
    }
    if (mounted) await _load();
  }

  Future<void> _delete(List<Capture> what) async {
    final m = AppScope.read(context);
    final size = what.fold(0, (n, c) => n + c.entry.size);
    if (!await confirm(context, 'Delete ${count(what.length, 'file')}?', "This frees ${sizeText(size)} and can't be undone.", 'Delete')) return;
    final failed = await eraseFiles(what.map((c) => c.path));
    m.say(failed == 0 ? 'Deleted' : "${count(failed, 'file')} couldn't be deleted, because another program uses them");
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), all = _all, hub = AppScope.of(context).files;
    final shown = [for (final x in all ?? const <Capture>[]) if (_video == null || x.video == _video) x];
    final marked = [for (final x in shown) if (_marked.contains(x.path)) x];
    void mark(Capture x) => setState(() => _marked.remove(x.path) ? null : _marked.add(x.path));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Screenshots and recordings', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
        actions: [IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh)), const SizedBox(width: 8)],
      ),
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
            child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              for (final (name, v) in const [('All', null), ('Screenshots', false), ('Recordings', true)])
                ChoiceChip(label: Text(name), selected: _video == v, onSelected: (_) => setState(() => _video = v)),
              if (shown.isNotEmpty) ...[
                TextButton(
                    onPressed: () => setState(() => marked.length == shown.length ? _marked.clear() : _marked.addAll(shown.map((x) => x.path))),
                    child: Text(marked.length == shown.length ? 'Select none' : 'Select all')),
                TextButton(onPressed: () => _delete(shown), child: const Text('Delete all')),
              ],
            ]),
          ),
          Expanded(
            child: all == null
                ? const Center(child: CircularProgressIndicator())
                : !_allowed
                    ? Empty('Allow Copyleaf to manage files', 'Then the screenshots and recordings of this phone appear here. They stay on this phone.',
                        action: FilledButton(onPressed: () => attempt(context, Native.askFiles), child: const Text('Allow')))
                    : shown.isEmpty
                        ? Empty('Nothing here yet',
                            Native.isPhone ? 'Take a screenshot, and it appears here.' : 'Recordings appear here, and screenshots that are saved as files. Choose that in Settings, under After a screenshot.')
                        : GridView.builder(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: Native.isPhone ? 190 : 230, childAspectRatio: 1.05, crossAxisSpacing: 10, mainAxisSpacing: 10),
                            itemCount: shown.length,
                            itemBuilder: (_, i) {
                              final x = shown[i], on = _marked.contains(x.path);
                              return Material(
                                color: on ? c.selected : c.panel,
                                borderRadius: BorderRadius.circular(12),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () => _marked.isEmpty ? _open(x) : mark(x),
                                  onLongPress: () => mark(x),
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                      Expanded(
                                        child: Stack(children: [
                                          Center(child: LayoutBuilder(builder: (_, box) => FileThumb(hub, _folder(x), x.entry, size: box.biggest.shortestSide))),
                                          if (x.video) const Center(child: CircleAvatar(radius: 17, backgroundColor: Color(0x99000000), child: Icon(Icons.play_arrow, color: Colors.white))),
                                          Align(alignment: Alignment.topRight, child: Checkbox(value: on, semanticLabel: 'Select ${x.entry.name}', onChanged: (_) => mark(x))),
                                        ]),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(when(x.entry.modified), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                      Text(sizeText(x.entry.size), style: TextStyle(fontSize: 12, color: c.muted)),
                                    ]),
                                  ),
                                ),
                              );
                            }),
          ),
          if (marked.isNotEmpty)
            Container(
              color: c.panel,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              child: Row(spacing: 10, children: [
                Expanded(child: Text('${marked.length} selected, ${sizeText(marked.fold(0, (n, x) => n + x.entry.size))}')),
                TextButton(onPressed: () => setState(_marked.clear), child: const Text('Cancel')),
                FilledButton(onPressed: () => _delete(marked), child: const Text('Delete')),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Cuts the start and the end off a recording. The original stays.
class VideoPage extends StatefulWidget {
  const VideoPage(this.path, {super.key});
  final String path;
  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  int _length = 0;
  RangeValues _range = const RangeValues(0, 0);
  Uint8List? _first, _last;
  String? _problem;
  bool _saving = false;
  Timer? _soon;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }

  Future<void> _open() async {
    try {
      final n = await Native.videoLength(widget.path);
      if (!mounted) return;
      setState(() {
        _length = n;
        _range = RangeValues(0, n.toDouble());
      });
      await _frames();
    } on Exception {
      if (mounted) setState(() => _problem = "This video can't be edited here.");
    }
  }

  Future<void> _frames() async {
    try {
      final r = _range;
      final first = await Native.videoFrame(widget.path, r.start.round(), 640), last = await Native.videoFrame(widget.path, (r.end.round() - 50).clamp(0, _length), 640);
      if (mounted && r == _range) {
        setState(() {
          _first = first;
          _last = last;
        });
      }
    } on Exception catch (e) {
      debugPrint('frame: $e'); // Cutting works without the pictures.
    }
  }

  static String _time(double ms) {
    final s = ms / 1000;
    return '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final m = AppScope.read(context);
    await attempt(context, () async {
      final to = await freePath(p.dirname(widget.path), '${p.basenameWithoutExtension(widget.path)} cut', 'mp4');
      await Native.cutVideo(widget.path, _range.start.round(), _range.end.round(), to);
      m.say('Saved ${p.basename(to)}');
    });
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), whole = _range.start == 0 && _range.end == _length;
    Widget frame(String name, double at, Uint8List? b) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
            Text('$name  ${_time(at)}', style: const TextStyle(fontWeight: FontWeight.w600)),
            Expanded(
              child: Container(
                  decoration: BoxDecoration(color: c.panel, borderRadius: BorderRadius.circular(12)),
                  clipBehavior: Clip.antiAlias,
                  child: b == null ? null : Image.memory(b, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox())),
            ),
          ]),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(p.basename(widget.path), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        actions: [
          TextButton.icon(onPressed: () => Native.openFile(widget.path), icon: const Icon(Icons.play_arrow), label: const Text('Play')),
          TextButton.icon(onPressed: () => Native.showInFolder(widget.path), icon: const Icon(Icons.folder_open), label: const Text('Show in folder')),
          const SizedBox(width: 8),
        ],
      ),
      body: _problem != null
          ? Empty(_problem!, 'You can still play it.')
          : _length == 0
              ? const Center(child: CircularProgressIndicator())
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(spacing: 16, children: [
                    Expanded(child: Row(spacing: 16, children: [frame('Start', _range.start, _first), frame('End', _range.end, _last)])),
                    RangeSlider(
                        min: 0,
                        max: _length.toDouble(),
                        values: _range,
                        onChanged: _saving
                            ? null
                            : (v) {
                                if (v.end - v.start < 200) return;
                                setState(() => _range = v);
                                _soon?.cancel();
                                _soon = Timer(const Duration(milliseconds: 250), _frames);
                              }),
                    Row(children: [
                      Expanded(child: Text('Drag both ends to keep only a part. ${_time(_range.end - _range.start)} of ${_time(_length.toDouble())} stays. The original is not changed.', style: TextStyle(color: c.muted))),
                      FilledButton(onPressed: _saving || whole ? null : _save, child: Text(_saving ? 'Saving…' : 'Save as a new video')),
                    ]),
                  ]),
                ),
    );
  }
}
