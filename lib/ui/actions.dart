import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:url_launcher/url_launcher.dart';

import '../app_model.dart';
import '../core/features.dart';
import '../core/html_tools.dart';
import '../core/image_actions.dart';
import '../core/store.dart';
import '../core/text_actions.dart';
import '../platform/native.dart';
import 'common.dart';
import 'editors.dart';
import 'theme.dart';
import 'translate.dart';

class ClipAction {
  const ClipAction(this.group, this.name, this.icon, this.run);
  final String group, name;
  final IconData icon;
  final Future<void> Function() run;
}

/// Everything that can be done with [clip], given its [f] contents. Actions that open
/// another window or dialog are left out when [popup] is set.
List<ClipAction> actionsFor(BuildContext context, AppModel model, Clip clip, Formats f, {bool popup = false}) {
  final text = f['files'] == null ? Store.textOf(f)?.trimRight() : null;
  final png = f['png'];
  final html = f['html'];
  final out = <ClipAction>[];
  void add(String group, String name, IconData icon, Future<void> Function() run) =>
      out.add(ClipAction(group, name, icon, run));
  Future<void> web(Uri u) async {
    if (!await launchUrl(u, mode: LaunchMode.externalApplication)) model.say("The browser can't be opened");
  }

  if (text != null && text.isNotEmpty) {
    final url = asUrl(text), mails = emailsIn(text);
    if (url != null) {
      add('Suggested', 'Open in browser', Icons.open_in_new, () => web(url));
      add('Suggested', 'Look up the domain owner', Icons.travel_explore,
          () => web(Uri.parse('https://who.is/whois/${Uri.encodeComponent(url.host.replaceFirst('www.', ''))}')));
    }
    if (mails.isNotEmpty) {
      add('Suggested', 'Send an email', Icons.mail_outline,
          () => web(Uri.parse('mailto:${mails.map(Uri.encodeComponent).join(',')}')));
    }
    if (model.on(Feature.translation)) {
      if (!popup) add('Translate', 'Translate…', Icons.translate, () => showTranslate(context, text: text));
      add('Translate', 'Translate and copy', Icons.g_translate, () => model.translateAndCopy(text));
    }
    if (html != null) {
      add('Formatting', 'Remove formatting', Icons.format_clear, () => model.addResult(textClip(text)));
      add('Formatting', 'Simplify formatting', Icons.format_paint_outlined, () {
        final s = simplifyHtml(utf8.decode(html, allowMalformed: true));
        return model.addResult({'text': utf8.encode(text), 'html': utf8.encode(s)});
      });
      add('Formatting', 'Get the HTML code', Icons.code,
          () => model.addResult(textClip(utf8.decode(html, allowMalformed: true))));
    } else if (f['rtf'] != null) {
      add('Formatting', 'Remove formatting', Icons.format_clear, () => model.addResult(textClip(text)));
    }
    for (final a in textActions) {
      final (group, icon) = switch (a.group) {
        ActionGroup.capitalization => ('Change case', Icons.text_format),
        ActionGroup.convert => ('Convert', Icons.swap_horiz),
        ActionGroup.cleanUp => ('Clean up', Icons.cleaning_services_outlined),
        ActionGroup.order => ('Lines and values', Icons.sort),
      };
      add(group, a.name, icon, () {
        final result = a.run(text);
        return model.addResult(
            a.name == 'Markdown to HTML' ? {'text': utf8.encode(text), 'html': utf8.encode(result)} : textClip(result));
      });
    }
    if (!popup) {
      add('Lines and values', 'Split into a list…', Icons.format_list_bulleted, () async {
        final d = await askText(context, 'Split into a list',
            value: text.contains('\n') ? r'\n' : ',', ok: 'Split', note: r'Split at this text. \n is a line break.');
        if (d == null) return;
        final parts = splitText(text, d);
        if (parts.length < 2) throw ActionError("This clip doesn't contain that text.");
        final id = await model.store.addFolder(clip.title.isEmpty ? 'List' : clip.title, isList: true);
        for (final p in parts) {
          await model.store.add(textClip(p), folder: id);
        }
        model.say('Made a list of ${parts.length} clips');
      });
    }
    add('Tools', 'Count words and characters', Icons.numbers, () async {
      final n = TextCount(text);
      model.say('${n.words} words, ${n.characters} characters, ${n.lines} lines');
    });
    add('Tools', 'Read aloud', Icons.volume_up_outlined, () => Native.speak(text));
    add('Tools', 'Stop reading', Icons.volume_off_outlined, Native.stopSpeaking);
    add('Tools', 'New random password', Icons.password, () => model.addResult(textClip(randomString(16, special: true))));
    if (text.length <= 4000) {
      for (final t in translateTargets) {
        add('Translate in the browser', t.name, Icons.translate, () => web(t.url(text)));
      }
      for (final t in searchTargets) {
        add('Search the web', t.name, Icons.search, () => web(t.url(text)));
      }
    }
  }
  if (png != null) {
    if (!popup) {
      add('Picture', 'Draw and crop…', Icons.draw_outlined, () async => openEditor(context, model, clip));
    }
    if ((Native.isWindows || Native.isPhone) && model.on(Feature.extract)) {
      add('Picture', 'Extract text', Icons.document_scanner_outlined, () => model.extractText(png));
    }
    if (!popup && model.on(Feature.translation)) add('Picture', 'Translate the picture…', Icons.translate, () => showTranslate(context, png: png));
    for (final a in imageActions) {
      add('Picture', a.name, Icons.auto_fix_high, () async => model.addResult({'png': await a.apply(png)}));
    }
  }
  if (f['files'] != null && Native.isWindows) {
    for (final path in utf8.decode(f['files']!).split('\n').take(10)) {
      add('Files', 'Open ${path.split(r'\').last}', Icons.open_in_new, () async {
        if (!await Native.openFile(path)) model.say("This file can't be opened");
      });
    }
    add('Files', 'Show in folder', Icons.folder_open, () async {
      if (!await Native.showInFolder(utf8.decode(f['files']!).split('\n').first)) model.say("This file isn't there any more");
    });
    add('Files', 'Copy the paths as text', Icons.copy, () => model.addResult(textClip(utf8.decode(f['files']!))));
  }
  if (Native.isWindows && f['files'] == null) {
    add('Tools', 'Open in its app', Icons.launch, () async {
      if (!await Native.openFile(await model.saveAsFile(clip))) model.say('No app can open this clip');
    });
  }
  if (!Native.isPhone || f['files'] == null) add('Tools', 'Save as…', Icons.save_alt, () => model.saveAs(clip));
  if (Native.isPhone && f['files'] == null) {
    add('Suggested', 'Share', Icons.share_outlined, () => Native.share(text: text, png: png));
  }
  // Keep each group together, in the order of its first action. The list sort isn't stable.
  final groups = {'Suggested', 'Formatting', 'Change case', for (final a in out) a.group};
  return [
    for (final g in groups)
      for (final a in out)
        if (a.group == g) a
  ];
}

/// A searchable list of actions.
class ActionList extends StatefulWidget {
  const ActionList(this.clip, {super.key, required this.onDone, this.popup = false, this.query = ''});
  final Clip clip;
  final String query;

  /// Called before an action runs.
  final Future<void> Function() onDone;
  final bool popup;
  @override
  State<ActionList> createState() => _ActionListState();
}

class _ActionListState extends State<ActionList> {
  Formats? _formats;
  late String _query = widget.query;
  late final _search = TextEditingController(text: widget.query);
  int _index = 0;
  final _scroll = ScrollController();
  static const _rowHeight = 44.0;

  @override
  void initState() {
    super.initState();
    AppScope.read(context).store.formats(widget.clip.id).then((f) {
      if (mounted) setState(() => _formats = f);
    }, onError: (Object _) {
      widget.onDone();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(ClipAction a) async {
    final model = AppScope.read(context);
    await widget.onDone();
    try {
      await a.run();
    } on Exception catch (e) {
      model.say('$e');
    }
  }

  void _move(int by, int count) {
    if (count == 0) return;
    setState(() => _index = (_index + by).clamp(0, count - 1));
    final top = _index * _rowHeight;
    if (top < _scroll.offset) _scroll.jumpTo(top);
    final view = _scroll.position.viewportDimension;
    if (top + _rowHeight > _scroll.offset + view) _scroll.jumpTo(top + _rowHeight - view);
  }

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context), f = _formats;
    if (f == null) return const Center(child: CircularProgressIndicator());
    // The navigator's context stays valid after this list closes.
    final all = actionsFor(Navigator.of(context).context, AppScope.read(context), widget.clip, f, popup: widget.popup);
    final words = _query.toLowerCase().split(' ');
    final shown = all.where((a) => words.every('${a.group} ${a.name}'.toLowerCase().contains)).toList();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1, shown.length),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1, shown.length),
        const SingleActivator(LogicalKeyboardKey.escape): widget.onDone,
      },
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: TextField(
            controller: _search,
            autofocus: !Native.isPhone,
            decoration: InputDecoration(hintText: 'Find an action', prefixIcon: Icon(Icons.search, size: 20, color: c.muted)),
            onChanged: (v) => setState(() {
              _query = v;
              _index = 0;
            }),
            onSubmitted: (_) => shown.isEmpty ? null : _run(shown[_index]),
          ),
        ),
        Expanded(
          child: shown.isEmpty
              ? Center(child: Text('No matching actions', style: TextStyle(color: c.muted)))
              : ListView.builder(
                  controller: _scroll,
                  itemExtent: _rowHeight,
                  itemCount: shown.length,
                  itemBuilder: (_, i) {
                    final a = shown[i];
                    return InkWell(
                      onTap: () => _run(a),
                      child: Container(
                        color: i == _index && !Native.isPhone ? c.selected : null,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Row(spacing: 12, children: [
                          Icon(a.icon, size: 18, color: c.accent),
                          Expanded(child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          Text(a.group, style: TextStyle(fontSize: 12, color: c.muted)),
                        ]),
                      ),
                    );
                  }),
        ),
      ]),
    );
  }
}

Future<void> showActions(BuildContext context, Clip clip, {String query = ''}) {
  if (MediaQuery.sizeOf(context).width < 720) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (s) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(s).bottom),
        child: FractionallySizedBox(heightFactor: .85, child: ActionList(clip, query: query, onDone: () async => Navigator.pop(s))),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (d) => Dialog(
      clipBehavior: .antiAlias,
      child: SizedBox(width: 440, height: 560, child: ActionList(clip, query: query, onDone: () async => Navigator.pop(d))),
    ),
  );
}

/// Lets the person choose a folder or list for [clip].
Future<void> moveClip(BuildContext context, AppModel model, Clip clip) async {
  final places = model.store.folders.where((f) => !f.locked).toList();
  final to = await showDialog<String>(
    context: context,
    builder: (d) => SimpleDialog(title: const Text('Move to'), children: [
      if (clip.folder != null)
        SimpleDialogOption(onPressed: () => Navigator.pop(d, ''), child: const Text('Clipboard history')),
      for (final f in places)
        if (f.id != clip.folder)
          SimpleDialogOption(
              onPressed: () => Navigator.pop(d, f.id),
              child: Row(spacing: 10, children: [
                Icon(f.isList ? Icons.format_list_bulleted : Icons.folder_outlined, size: 18),
                Expanded(child: Text(f.name)),
              ])),
      SimpleDialogOption(
          onPressed: () => Navigator.pop(d, '+'),
          child: const Row(spacing: 10, children: [Icon(Icons.add, size: 18), Text('New folder…')])),
    ]),
  );
  if (to == null || !context.mounted) return;
  var id = to.isEmpty ? null : to;
  if (to == '+') {
    final name = await askText(context, 'New folder', hint: 'Name', ok: 'Create');
    if (name == null || !context.mounted) return;
    if (!await attempt(context, () async => id = await model.store.addFolder(name))) return;
  }
  if (context.mounted) await attempt(context, () => model.store.move(clip.id, id));
}

/// The selected clip, with its main buttons and a few likely actions.
class ClipDetail extends StatefulWidget {
  const ClipDetail(this.clip, {super.key, this.view, this.onGone, this.sheet = false});
  final Clip clip;

  /// Set when the clip can be moved up and down in this view.
  final View? view;
  final VoidCallback? onGone;
  final bool sheet;
  @override
  State<ClipDetail> createState() => _ClipDetailState();
}

class _ClipDetailState extends State<ClipDetail> {
  Formats? _formats;
  String? _key;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(ClipDetail old) {
    super.didUpdateWidget(old);
    _load();
  }

  /// The clip as it is now. A sheet on the phone was opened with an older copy.
  Clip _now(AppModel model) => model.store.clip(widget.clip.id) ?? widget.clip;

  Future<void> _load() async {
    final clip = _now(AppScope.read(context));
    final key = '${clip.id}${clip.hash}${clip.size}';
    if (key == _key) return;
    _key = key;
    try {
      final f = await AppScope.read(context).store.formats(widget.clip.id);
      if (mounted && _key == key) setState(() => _formats = f);
    } on Exception {
      widget.onGone?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = AppScope.of(context), c = Leaf.of(context), clip = _now(model), f = _formats;
    final text = f == null ? clip.preview : Store.textOf(f) ?? clip.preview;
    final long = text.length > 160;
    final host = Navigator.of(context).context;
    void done() {
      if (widget.sheet) Navigator.pop(context);
    }

    final quick = f == null
        ? const <ClipAction>[]
        : actionsFor(host, model, clip, f)
            .where((a) => {
                  'Open in browser', 'Send an email', 'Remove formatting', 'Translate…', 'Translate the picture…', 'Google', if (Native.isPhone) 'Google Translate', //
                  'Read aloud', 'Extract text', 'Draw and crop…', 'Grayscale', 'Share', 'Open in its app', 'Save as…', 'Show in folder',
                }.contains(a.name) || clip.kind == ClipKind.files && a.name.startsWith('Open '))
            .toList();
    String chip(ClipAction a) => switch (a.name) { 'Translate…' || 'Translate the picture…' || 'Google Translate' => 'Translate', 'Google' => 'Search the web', final n => n };
    final buttons = Row(spacing: 8, children: [
      Expanded(
        child: FilledButton.icon(
          onPressed: () {
            done();
            model.paste(clip);
          },
          icon: const Icon(Icons.copy, size: 18),
          label: Text(Native.isWindows ? 'Paste' : 'Copy'),
        ),
      ),
      _square(context, clip.pinned ? 'Unpin' : 'Pin', clip.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          () => attempt(context, () => model.store.setPinned(clip.id, !clip.pinned))),
      if (clip.kind != ClipKind.files)
        _square(context, 'Edit', Icons.edit_outlined, () {
          done();
          openEditor(host, model, clip);
        }),
    ]);
    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, spacing: 14, children: [
      if (clip.title.isNotEmpty) Text(clip.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      if (f?['png'] != null)
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: Image(
              image: ResizeImage(MemoryImage(f!['png']!),
                  width: (640 * MediaQuery.devicePixelRatioOf(context)).round(),
                  height: (260 * MediaQuery.devicePixelRatioOf(context)).round(),
                  policy: ResizeImagePolicy.fit),
              fit: BoxFit.contain, semanticLabel: clip.preview, gaplessPlayback: true,
              errorBuilder: (_, _, _) => const Text("This picture can't be shown.")),
        )
      else
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: SingleChildScrollView(
            child: SelectableText(text.length > 20000 ? '${text.substring(0, 20000)}…' : text,
                style: looksLikeCode(text) ? mono : TextStyle(fontSize: long ? 15 : 18, height: 1.45, fontWeight: long ? null : FontWeight.w500)),
          ),
        ),
      Text('${kindName(clip.kind)}, ${bytes(clip.size)}, from ${clip.device} ${ago(clip.created)}',
          style: TextStyle(fontSize: 12, color: c.muted)),
      buttons,
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (f != null && f['png'] == null && f['files'] == null)
          _chip(context, 'Change case', Icons.text_format, () {
            done();
            showActions(host, clip, query: 'Change case');
          }),
        for (final a in quick) _chip(context, chip(a), a.icon, () {
          done();
          attempt(host, a.run);
        }),
        _chip(context, 'All actions', Icons.bolt_outlined, () {
          done();
          showActions(host, clip);
        }),
        if (Native.isWindows) ...[
          _chip(context, 'Copy only', Icons.content_copy, () => model.copy(clip)),
          _chip(context, 'Paste as plain text', Icons.notes, () => model.paste(clip, how: PasteAs.plain)),
        ],
        _chip(context, 'Rename', Icons.drive_file_rename_outline, () async {
          final s = await askText(context, 'Rename clip', value: clip.title, hint: 'Title');
          if (s != null && context.mounted) await attempt(context, () => model.store.rename(clip.id, s));
        }),
        _chip(context, 'Move', Icons.drive_file_move_outlined, () => moveClip(context, model, clip)),
        if (widget.view case final v?) ...[
          _chip(context, 'Up', Icons.arrow_upward, () => model.store.shift(v, clip.id, down: false)),
          _chip(context, 'Down', Icons.arrow_downward, () => model.store.shift(v, clip.id, down: true)),
        ],
        _chip(context, 'Delete', Icons.delete_outline, () {
          done();
          model.store.delete([clip.id]);
        }),
      ]),
    ]);
    return widget.sheet
        ? SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 18), child: body))
        : SingleChildScrollView(padding: const EdgeInsets.all(20), child: body);
  }

  Widget _square(BuildContext context, String name, IconData icon, VoidCallback run) => Tooltip(
        message: name,
        child: OutlinedButton(
            onPressed: run,
            style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, fixedSize: const Size(44, 42)),
            child: Icon(icon, size: 18, semanticLabel: name)),
      );

  Widget _chip(BuildContext context, String name, IconData icon, VoidCallback run) => OutlinedButton.icon(
        onPressed: run,
        style: OutlinedButton.styleFrom(
            minimumSize: Size(0, Native.isPhone ? 44 : 34),
            tapTargetSize: Native.isPhone ? null : MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            textStyle: const TextStyle(fontFamily: 'Instrument Sans', fontSize: 13, fontWeight: FontWeight.w500)),
        icon: Icon(icon, size: 16),
        label: Text(name),
      );
}
