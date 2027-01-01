import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import '../app_model.dart';
import '../core/store.dart';
import '../platform/native.dart';
import 'engine.dart';
import 'languages.dart';
import 'translator.dart';

/// Translates a part of the screen again each time it changes. Windows only.
class LiveTranslation {
  LiveTranslation(this._model);
  final AppModel _model;

  bool on = false, _paused = false, _original = false, _canCover = false, _again = false;
  int _turn = 0;
  Completer<void>? _wake;

  /// The language that the person chose for this area.
  Language? _from;
  Language? _found, _to;
  String _status = '';
  List<TextBlock> _blocks = [];
  List<String?> _done = [];
  List<Language> _fromMenu = [], _toMenu = [];

  Future<void> start(Map<String, Object?> area) async {
    await stop();
    on = true;
    _paused = _original = false;
    _from = _found = _to = null;
    _blocks = [];
    _done = [];
    _status = 'Reading the text';
    final turn = ++_turn;
    _canCover = await Native.liveStart(area);
    unawaited(_run(turn));
  }

  Future<void> stop() async {
    if (!on) return;
    on = false;
    _turn++;
    _poke();
    await Native.liveStop();
  }

  void _poke() {
    _again = true;
    if (_wake?.isCompleted == false) _wake!.complete();
  }

  Future<void> _run(int turn) async {
    final all = (await _model.translator).languages;
    List<Language> menu(Iterable<String> first) => [
          for (final c in first) ?all.of(c),
          for (final l in all.all) if (!first.contains(l.code)) l,
        ];
    _fromMenu = menu(_model.readLanguages);
    _toMenu = menu({_model.translateTo, _model.translateOther, 'en', 'bn'});
    if (turn != _turn) return;
    await _show();
    _again = true;
    while (turn == _turn) {
      final clock = Stopwatch()..start();
      try {
        if (!_paused || _again) await _step(turn);
      } on LangError catch (e) {
        await _fail(turn, e.message);
      } on Exception catch (e) {
        debugPrint('live: $e');
        await _fail(turn, "This part of the screen can't be translated.");
      }
      if (turn != _turn) return;
      if (_again) continue;
      // A video changes all the time. This leaves most of the processor to it.
      final rest = clock.elapsed * 2;
      _wake = Completer();
      await _wake!.future.timeout(rest < _shortest ? _shortest : rest, onTimeout: () {});
    }
  }

  static const _shortest = Duration(milliseconds: 600);

  Future<void> _fail(int turn, String why) async {
    if (turn != _turn) return;
    _blocks = [];
    _done = [];
    _status = why;
    await _show();
  }

  Future<void> _step(int turn) async {
    final always = _again;
    _again = false;
    final shot = await Native.liveShot(always: always);
    if (shot == null || turn != _turn) return;
    final t = await _model.translator;
    Future<void> say(String s) async {
      if (s == _status && _blocks.isEmpty || turn != _turn) return;
      _status = s;
      await _show();
    }

    void Function(double) getting(Language l) => (part) => say('Getting $l, only once: ${(part * 100).floor()}%');

    final readers = await _model.readersFor(t, only: _from, progress: (p) => say('Getting what reads this language: ${(p * 100).floor()}%'));
    final lines = await t.read(
        Pixels(shot['bgra']! as Uint8List, shot['width']! as int, shot['height']! as int, blueFirst: true), readers);
    if (turn != _turn) return;
    final blocks = TextBlock.of(lines), texts = [for (final b in blocks) b.text];
    final text = texts.join('\n'), from = _from ?? t.languages.detect(text, usual: _model.readLanguages);
    if (from == null) return _fail(turn, 'No text here yet. If you see some, choose its language.');
    final to = _model.targetFor(t.languages, from), missing = t.missing(from, to);
    if (missing.isNotEmpty) {
      await t.get(missing, progress: getting(from == t.languages.english ? to : from));
    }
    final done = await t.translateAll(texts, from, to);
    if (turn != _turn) return;
    _found = from;
    _to = to;
    _blocks = blocks;
    _done = done;
    _status = done.every((d) => d == null) ? 'Nothing to translate here' : '';
    await _show();
  }

  String get _text => [for (final (i, b) in _blocks.indexed) _done[i] ?? b.text].join('\n');
  bool get _covers => _canCover && _model.liveOver;

  Future<void> _show() async {
    if (!on) return;
    final to = _to ?? _toMenu.firstOrNull;
    List<String> names(List<Language> all, int first) => [
          for (final (i, l) in all.indexed) ...[if (i == first) '', if (l.own == l.name) l.name else '${l.name}, ${l.own}'],
        ];
    await Native.liveShow(
      blocks: [
        if (_covers && !_original)
          for (final (i, b) in _blocks.indexed)
            if (_done[i] case final d?)
              [
                b.place.left.round(), b.place.top.round(), b.place.width.round(), b.place.height.round(), b.lineHeight.round(), //
                to?.rightToLeft ?? false, d,
              ]
      ],
      text: _status.isNotEmpty ? _status : _covers || _original ? '' : _text,
      buttons: [
        [_from?.name ?? (_found == null ? 'Any language' : '$_found'), _from == null ? 0 : _at(_fromMenu, _from!, _reads) + 1, 'Automatic', ...names(_fromMenu, _reads)],
        ['To ${to ?? ''}', to == null ? -1 : _at(_toMenu, to, _targets), ...names(_toMenu, _targets)],
        ['Copy', -1],
        [_original ? 'Show translation' : 'Show original', -1],
        [_paused ? 'Continue' : 'Pause', -1],
        ['Close', -1],
      ],
    );
  }

  // The menus have a line after the languages that are used most.
  int get _reads => _model.readLanguages.length;
  int get _targets => {_model.translateTo, _model.translateOther, 'en', 'bn'}.length;
  static int _at(List<Language> menu, Language l, int line) {
    final i = menu.indexOf(l);
    return i < line ? i : i + 1;
  }

  static Language? _pick(List<Language> menu, int item, int line) => menu.elementAtOrNull(item < line ? item : item - 1);

  Future<void> pressed(int button, int item) async {
    if (!on) return;
    switch (button) {
      case 0:
        _from = item == 0 ? null : _pick(_fromMenu, item - 1, _reads);
        _poke();
      case 1:
        final l = _pick(_toMenu, item, _targets);
        if (l == null) return;
        // The menu keeps its order until it is closed, so only the choice changes here.
        if (_found == l) return;
        if (_found?.code == _model.translateTo) {
          _model.translateOther = l.code;
        } else {
          _model.translateTo = l.code;
        }
        final all = (await _model.translator).languages, first = {_model.translateTo, _model.translateOther, 'en', 'bn'};
        _toMenu = [for (final c in first) ?all.of(c), for (final x in all.all) if (!first.contains(x.code)) x];
        _poke();
      case 2 when _blocks.isNotEmpty:
        await _model.addResult(textClip(_original ? _blocks.map((b) => b.text).join('\n') : _text));
      case 3:
        _original = !_original;
        await _show();
      case 4:
        _paused = !_paused;
        if (!_paused) _poke();
        await _show();
      case 5:
        await stop();
    }
  }
}
