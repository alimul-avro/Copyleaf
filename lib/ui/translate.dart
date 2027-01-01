import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart' hide Clip;

import '../app_model.dart';
import '../core/store.dart';
import '../lang/engine.dart';
import '../lang/languages.dart';
import '../lang/translator.dart';
import '../platform/native.dart';
import 'common.dart';
import 'theme.dart';

/// Opens the translation of [text], or of the text in a picture.
Future<void> showTranslate(BuildContext context, {String text = '', Uint8List? png}) {
  if (MediaQuery.sizeOf(context).width < 720) {
    return Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(
              appBar: AppBar(title: const Text('Translate', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20))),
              body: SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), child: TranslatePanel(text: text, png: png))),
            )));
  }
  return showDialog<void>(
    context: context,
    builder: (d) => Dialog(
      child: SizedBox(
        width: 680,
        height: 560,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 20),
          child: Column(children: [
            Row(children: [
              const Expanded(child: Text('Translate', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
              IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(d), icon: const Icon(Icons.close, size: 20)),
            ]),
            const SizedBox(height: 8),
            Expanded(child: TranslatePanel(text: text, png: png)),
          ]),
        ),
      ),
    ),
  );
}

/// The translation beside the cursor, over other programs.
class TranslatePopup extends StatelessWidget {
  const TranslatePopup(this.what, {super.key, required this.onDone});
  final ({String text, Uint8List? png})? what;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): onDone},
        child: FocusScope(
          autofocus: true,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: TranslatePanel(text: what?.text ?? '', png: what?.png, onCopied: onDone),
            ),
          ),
        ),
      );
}

class TranslatePanel extends StatefulWidget {
  const TranslatePanel({super.key, this.text = '', this.png, this.onCopied});

  /// Called after the translation was copied.
  final VoidCallback? onCopied;
  final String text;
  final Uint8List? png;
  @override
  State<TranslatePanel> createState() => _TranslatePanelState();
}

class _TranslatePanelState extends State<TranslatePanel> {
  late final _text = TextEditingController(text: widget.text);
  Translator? _translator;
  Language? _from, _found, _to;
  String _result = '', _status = '';
  double? _part;

  /// Set when a download waits for the person, because it may cost money.
  Set<LangFile>? _ask;
  Timer? _typing;
  int _turn = 0;

  AppModel get _model => AppScope.read(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void dispose() {
    _typing?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final t = await _model.translator;
    if (!mounted) return;
    setState(() => _translator = t);
    await (widget.png == null ? _translate() : _read());
  }

  /// Runs [work] and shows its problem. Newer work takes the place of older.
  Future<void> _do(Future<void> Function(bool Function() old) work) async {
    final turn = ++_turn;
    bool old() => turn != _turn || !mounted;
    try {
      await work(old);
    } on Exception catch (e) {
      if (!old()) {
        setState(() {
          _part = null;
          _status = e is LangError ? e.message : "That didn't work. Try again.";
        });
      }
    }
  }

  void _progress(double part) {
    if (mounted) setState(() => _part = part);
  }

  Future<void> _read() => _do((old) async {
        setState(() {
          _status = 'Reading the picture';
          _result = '';
        });
        final png = widget.png!;
        final s = await _model.readPicture(await Translator.decode(png), png, only: _from, progress: _progress);
        if (old()) return;
        _part = null;
        _text.text = s;
        await _translate();
      });

  Future<void> _translate({bool allowed = false}) => _do((old) async {
        final t = _translator, text = _text.text;
        if (t == null) return;
        final from = _from ?? t.languages.detect(text, usual: _model.readLanguages);
        if (from == null) {
          return setState(() {
            _found = null;
            _result = _status = '';
          });
        }
        var to = _to;
        if (to == null || to == from) to = _model.targetFor(t.languages, from);
        setState(() {
          _found = from;
          _ask = null;
          _status = 'Translating';
        });
        final missing = t.missing(from, to);
        if (missing.isNotEmpty) {
          final name = from == t.languages.english ? to : from;
          if (!allowed && !await Native.unmetered()) {
            if (old()) return;
            return setState(() {
              _ask = missing;
              _status = '$name needs a download of ${(Translator.sizeOf(missing) / 1e6).ceil()} MB, only once. You are not on Wi-Fi.';
            });
          }
          if (old()) return;
          setState(() => _status = 'Getting $name, ${(Translator.sizeOf(missing) / 1e6).ceil()} MB, only once');
          await t.get(missing, progress: _progress);
          if (old()) return;
          setState(() {
            _part = null;
            _status = 'Translating';
          });
        }
        final result = await t.translate(text, from, to);
        if (old()) return;
        setState(() {
          _result = result;
          _status = '';
        });
      });

  Widget _choice(Language? value, Iterable<String> first, {String? any, required void Function(Language?) set}) {
    final all = _translator!.languages;
    final order = [for (final c in first) ?all.of(c), for (final l in all.all) if (!first.contains(l.code)) l];
    return DropdownButton<Language?>(
      value: value,
      isExpanded: true,
      menuMaxHeight: 420,
      underline: const SizedBox(),
      borderRadius: BorderRadius.circular(10),
      style: DefaultTextStyle.of(context).style.copyWith(fontWeight: FontWeight.w600),
      selectedItemBuilder: any == null
          ? null
          : (_) => [
                for (final l in [null, ...order])
                  Align(alignment: Alignment.centerLeft, child: Text(l?.name ?? any, overflow: TextOverflow.ellipsis)),
              ],
      items: [
        if (any != null) const DropdownMenuItem(value: null, child: Text('Automatic')),
        for (final l in order) DropdownMenuItem(value: l, child: Text(l.own == l.name ? l.name : '${l.name}, ${l.own}', overflow: TextOverflow.ellipsis)),
      ],
      onChanged: set,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _translator, m = AppScope.of(context), c = Leaf.of(context);
    if (t == null) return const Center(child: CircularProgressIndicator());
    final target = _to != null && _to != _found ? _to! : m.targetFor(t.languages, _found ?? t.languages.english);
    Widget box(Widget child, [Color? color]) => Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(color: color, border: Border.all(color: c.line), borderRadius: BorderRadius.circular(12)),
          child: child,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 10, children: [
      Row(spacing: 12, children: [
        Expanded(
          child: _choice(_from, m.readLanguages, any: _found == null ? 'Any language' : '$_found, found', set: (l) {
            setState(() => _from = l);
            // Another language may need another look at the picture.
            widget.png == null || l == null ? _translate() : _read();
          }),
        ),
        Icon(Icons.arrow_forward, size: 18, color: c.muted, semanticLabel: 'to'),
        Expanded(
          child: _choice(target, {m.translateTo, m.translateOther, 'en', 'bn'}, set: (l) {
            setState(() => _to = l);
            _translate();
          }),
        ),
      ]),
      Expanded(
        child: box(TextField(
          controller: _text,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          decoration: const InputDecoration(
              hintText: 'Type or paste text here', border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none, contentPadding: EdgeInsets.zero),
          onChanged: (_) {
            _typing?.cancel();
            _typing = Timer(const Duration(milliseconds: 450), _translate);
          },
        )),
      ),
      Expanded(
        child: box(
          Align(
            alignment: Alignment.topLeft,
            child: _status.isNotEmpty && _result.isEmpty || _ask != null || _part != null
                ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, spacing: 12, children: [
                    Text(_status, style: TextStyle(color: c.muted)),
                    if (_part != null) LinearProgressIndicator(value: _part),
                    if (_ask != null) FilledButton(onPressed: () => _translate(allowed: true), child: const Text('Download now')),
                  ])
                : SingleChildScrollView(
                    child: SizedBox(
                    width: double.infinity,
                    child: SelectableText(_result,
                        textDirection: target.rightToLeft ? TextDirection.rtl : TextDirection.ltr,
                        style: const TextStyle(fontSize: 16, height: 1.5)),
                  )),
          ),
          c.panel,
        ),
      ),
      Row(spacing: 12, children: [
        Expanded(
            child: Text(
                _status.isNotEmpty && _result.isNotEmpty ? _status : 'Translated on this device, without the internet. It can contain mistakes.',
                style: TextStyle(fontSize: 12, color: c.muted))),
        FilledButton.icon(
            onPressed: _result.isEmpty ? null : () async {
                    if (await attempt(context, () => m.addResult(textClip(_result)))) widget.onCopied?.call();
                  },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy')),
      ]),
    ]);
  }
}

/// Lets the person choose the languages that are read in pictures.
class ReadLanguagesDialog extends StatefulWidget {
  const ReadLanguagesDialog(this.all, this.chosen, {super.key});
  final Languages all;
  final List<String> chosen;
  @override
  State<ReadLanguagesDialog> createState() => _ReadLanguagesDialogState();
}

class _ReadLanguagesDialogState extends State<ReadLanguagesDialog> {
  late final _chosen = {...widget.chosen};

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Languages in pictures'),
        content: SizedBox(
          width: 360,
          height: 420,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [
            const Text('Choose only the ones you need. Each one more takes longer to read.'),
            Expanded(
              child: ListView(children: [
                for (final l in widget.all.all)
                  CheckboxListTile(
                    value: _chosen.contains(l.code),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l.own == l.name ? l.name : '${l.name}, ${l.own}', style: const TextStyle(fontSize: 14)),
                    onChanged: (v) => setState(() => v == true ? _chosen.add(l.code) : _chosen.remove(l.code)),
                  ),
              ]),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
              onPressed: _chosen.isEmpty ? null : () => Navigator.pop(context, [for (final l in widget.all.all) if (_chosen.contains(l.code)) l.code]),
              child: const Text('Save')),
        ],
      );
}

/// What was downloaded, and how to get the space back.
class SavedLanguagesDialog extends StatefulWidget {
  const SavedLanguagesDialog(this.translator, {super.key});
  final Translator translator;
  @override
  State<SavedLanguagesDialog> createState() => _SavedLanguagesDialogState();
}

class _SavedLanguagesDialogState extends State<SavedLanguagesDialog> {
  @override
  Widget build(BuildContext context) {
    final saved = widget.translator.saved;
    return AlertDialog(
      title: const Text('Downloaded languages'),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [
          Text(saved.isEmpty ? 'None yet. Copyleaf gets a language when you use it first.' : 'A language that you delete comes back when you use it again.'),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final MapEntry(key: l, value: size) in saved.entries)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('$l', style: const TextStyle(fontSize: 14)),
                  subtitle: Text(bytes(size)),
                  trailing: IconButton(
                      tooltip: 'Delete $l',
                      onPressed: () => attempt(context, () async {
                            await widget.translator.delete(l);
                            if (mounted) setState(() {});
                          }),
                      icon: const Icon(Icons.delete_outline, size: 20)),
                ),
            ]),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
