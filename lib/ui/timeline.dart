
import 'dart:ui' show ImmutableBuffer, TargetImageSize;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:flutter/widgets.dart' as w show Clip;

import '../app_model.dart';
import '../core/store.dart';
import '../core/text_actions.dart';
import 'common.dart';
import 'theme.dart';

/// The picture of a clip, decoded at the size it is shown. Only the small result stays in
/// memory, so a list with many large screenshots scrolls well on a slow computer.
class ClipPicture extends ImageProvider<ClipPicture> {
  const ClipPicture(this.store, this.clip, this.width);
  final Store store;
  final Clip clip;

  /// In pixels of the screen.
  final int width;

  @override
  Future<ClipPicture> obtainKey(ImageConfiguration c) => SynchronousFuture(this);

  static Future<void> _line = Future.value();

  /// Each test has its own clock, so the line of the test before would never move.
  @visibleForTesting
  static void startOver() => _line = Future.value();

  @override
  ImageStreamCompleter loadImage(ClipPicture key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) {
    // One after another. Many large pictures at once would fill the memory.
    final mine = _line.then((_) async {
      final png = (await store.formats(clip.id))['png'];
      if (png == null) throw StateError('no picture');
      final codec = await decode(await ImmutableBuffer.fromUint8List(png),
          getTargetSize: (w, h) => w <= width ? const TargetImageSize() : TargetImageSize(width: width));
      final frame = await codec.getNextFrame();
      codec.dispose();
      return ImageInfo(image: frame.image);
    });
    _line = mine.then((_) {}, onError: (Object _) {});
    return mine;
  }

  @override
  bool operator ==(Object other) =>
      other is ClipPicture && other.clip.id == clip.id && other.clip.hash == clip.hash && other.width == width;
  @override
  int get hashCode => Object.hash(clip.id, clip.hash, width);
}

class ClipImage extends StatelessWidget {
  const ClipImage(this.clip, {super.key, required this.width, required this.height});
  final Clip clip;
  final double width, height;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        clipBehavior: w.Clip.antiAlias,
        decoration: BoxDecoration(
            color: Leaf.of(context).panel,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Leaf.of(context).line)),
        child: Image(
            image: ClipPicture(AppScope.read(context).store, clip, (width * MediaQuery.devicePixelRatioOf(context)).round()),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            semanticLabel: clip.preview,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined)),
      );
}

/// One clip on the line, with the device it came from.
class TimelineRow extends StatelessWidget {
  const TimelineRow(this.clip,
      {super.key, required this.selected, required this.first, required this.last, required this.onTap, this.onOpen, this.onMenu});
  final Clip clip;
  final bool selected, first, last;
  final VoidCallback onTap;
  final VoidCallback? onOpen;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    final code = clip.kind == ClipKind.text && looksLikeCode(clip.preview);
    final title = clip.title.isNotEmpty ? clip.title : clip.preview;
    return Semantics(
      button: true,
      selected: selected,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            width: 32,
            child: Stack(alignment: Alignment.topCenter, children: [
              Positioned(top: first ? 20 : 0, bottom: 0, child: last ? const SizedBox() : Container(width: 2, color: c.line)),
              if (last && !first) Positioned(top: 0, height: 20, child: Container(width: 2, color: c.line)),
              Container(
                margin: const EdgeInsets.only(top: 6),
                width: 32,
                height: 32,
                decoration: BoxDecoration(shape: BoxShape.circle, color: clip.onPhone ? c.accent : c.panel),
                child: Icon(clip.onPhone ? Icons.smartphone : Icons.desktop_windows_outlined,
                    size: 16, color: clip.onPhone ? c.onAccent : c.text),
              ),
            ]),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Material(
                color: selected ? c.selected : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onTap,
                  onDoubleTap: onOpen,
                  onLongPress: onMenu,
                  onSecondaryTap: onMenu,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 7, 12, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
                      if (clip.kind == ClipKind.image)
                        ClipImage(clip, width: 200, height: 90)
                      else
                        Text(title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: (code ? mono : const TextStyle(fontSize: 15))
                                .copyWith(color: c.text, height: 1.35, fontWeight: selected ? FontWeight.w600 : null)),
                      if (clip.kind == ClipKind.image && clip.title.isNotEmpty) Text(clip.title),
                      Row(spacing: 6, children: [
                        if (clip.pinned) Icon(Icons.push_pin, size: 12, color: c.accent),
                        Expanded(
                          child: Text('${kindName(clip.kind)} from ${clip.device}, ${ago(clip.created)}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: c.muted)),
                        ),
                      ]),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The search field, the device filter and the clips of one place.
class ClipPane extends StatefulWidget {
  const ClipPane({super.key, required this.view, required this.selected, required this.onSelect, required this.onOpen,
      required this.onMenu, required this.empty, this.header, this.searchBelow = false, this.searchFocus});
  final View view;
  final String? selected;
  final void Function(Clip) onSelect, onOpen, onMenu;
  final Widget empty;
  final Widget? header;

  /// On a phone the search field is near the thumb.
  final bool searchBelow;
  final FocusNode? searchFocus;
  @override
  State<ClipPane> createState() => _ClipPaneState();
}

class _ClipPaneState extends State<ClipPane> {
  final _query = TextEditingController();
  bool? _onPhone;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  static String _group(Clip c, bool dated) {
    if (!dated) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(c.created);
    if (DateTime.now().difference(t).inMinutes < 60) return 'Last hour';
    final d = dayName(t);
    return d == 'Today' ? 'Earlier today' : d;
  }

  @override
  Widget build(BuildContext context) {
    final model = AppScope.of(context), c = Leaf.of(context);
    final clips = model.store.list(widget.view, query: _query.text, onPhone: _onPhone);
    final isList = switch (widget.view) { FolderView(:final id) => model.store.folder(id)?.isList ?? false, _ => false };
    final dated = widget.view is! PinnedView && !isList;
    final search = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _step(clips, 1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _step(clips, -1),
        const SingleActivator(LogicalKeyboardKey.escape): () => setState(_query.clear),
      },
      child: TextField(
        controller: _query,
        focusNode: widget.searchFocus,
        onChanged: (s) {
          setState(() {});
          if (widget.searchBelow) return; // On a phone, selecting opens the clip.
          // The details beside the list must show a clip that is in the list.
          final found = model.store.list(widget.view, query: s, onPhone: _onPhone);
          if (found.isNotEmpty && !found.any((x) => x.id == widget.selected)) widget.onSelect(found.first);
        },
        onSubmitted: (_) {
          final s = clips.where((x) => x.id == widget.selected).firstOrNull ?? clips.firstOrNull;
          if (s != null) widget.onOpen(s);
        },
        decoration: InputDecoration(
          hintText: 'Search everything you copied',
          prefixIcon: Icon(Icons.search, size: 20, color: c.muted),
          suffixIcon: _query.text.isEmpty
              ? null
              : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close, size: 18), onPressed: () => setState(_query.clear)),
        ),
      ),
    );
    final devices = SegmentedButton<bool?>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
          selectedBackgroundColor: c.selected, selectedForegroundColor: c.accent, side: BorderSide(color: c.line),
          textStyle: const TextStyle(fontSize: 13, fontFamily: 'Instrument Sans', fontWeight: FontWeight.w600)),
      segments: const [
        ButtonSegment(value: null, label: Text('All devices')),
        ButtonSegment(value: false, label: Text('PC')),
        ButtonSegment(value: true, label: Text('Phone')),
      ],
      selected: {_onPhone},
      onSelectionChanged: (s) => setState(() => _onPhone = s.first),
    );
    final Widget body;
    if (clips.isEmpty) {
      body = _query.text.isNotEmpty || _onPhone != null
          ? const Empty('No matching clips', 'Try fewer words or choose all devices.')
          : widget.empty;
    } else {
      body = ListView.builder(
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: clips.length,
        itemBuilder: (context, i) {
          final clip = clips[i], g = _group(clip, dated);
          final first = i == 0 || _group(clips[i - 1], dated) != g;
          final last = i == clips.length - 1 || _group(clips[i + 1], dated) != g;
          return Column(key: ValueKey(clip.id), crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (first && g.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 2 : 14, bottom: 6),
                child: Text(g, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
            TimelineRow(clip,
                selected: clip.id == widget.selected,
                first: first,
                last: last,
                onTap: () => widget.onSelect(clip),
                onOpen: widget.searchBelow ? null : () => widget.onOpen(clip),
                onMenu: () => widget.onMenu(clip)),
          ]);
        },
      );
    }
    if (widget.searchBelow) {
      return Column(children: [
        ?widget.header,
        Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: body)),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 10), child: search),
      ]);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ?widget.header,
        Row(spacing: 12, children: [Expanded(child: search), devices]),
        const SizedBox(height: 16),
        Expanded(child: body),
      ]),
    );
  }

  void _step(List<Clip> clips, int by) {
    if (clips.isEmpty) return;
    final i = clips.indexWhere((x) => x.id == widget.selected);
    widget.onSelect(clips[(i + by).clamp(0, clips.length - 1)]);
  }
}
