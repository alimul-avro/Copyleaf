import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:ffi/ffi.dart';

/// A problem that the person can read.
class LangError implements Exception {
  LangError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A picture with 4 bytes for each pixel.
class Pixels {
  const Pixels(this.data, this.width, this.height, {this.blueFirst = false});
  final Uint8List data;
  final int width, height;
  final bool blueFirst;
}

/// One line of text in a picture.
class ReadLine {
  const ReadLine(this.text, this.sure, this.place, {this.starts = false});
  final String text;

  /// From 0 to 100.
  final double sure;
  final Rect place;

  /// Whether it starts a paragraph.
  final bool starts;
}

/// Translates from one language to another: the model, and its words for both.
typedef ModelPaths = ({String model, String source, String target});

typedef _Free = void Function(Pointer<Utf8>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _Open = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _OpenReader = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _Translate = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _Close = void Function(Pointer<Void>);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _Read = Pointer<Utf8> Function(Pointer<Void>, Pointer<Uint8>, int, int, int, int);
typedef _ReadC = Pointer<Utf8> Function(Pointer<Void>, Pointer<Uint8>, Int32, Int32, Int32, Int32);

/// The native library, on a thread of its own. It starts when it is needed, and ends after a
/// while without work, which gives its memory back.
class LangEngine {
  LangEngine({this.rest = const Duration(seconds: 60)});

  /// Another place for the library, for tests.
  static String? library;
  static String get _library => library ?? (Platform.isWindows ? 'leaf.dll' : 'libleaf.so');

  final Duration rest;
  Future<SendPort>? _port;
  ReceivePort? _answers;
  Timer? _idle;
  final _waiting = <int, Completer<Object?>>{};
  int _next = 0;

  /// Translates each of [texts] with one model after the other.
  Future<List<String>> translate(List<ModelPaths> models, List<String> texts) async =>
      texts.isEmpty || models.isEmpty ? texts : (await _ask(('translate', models, texts)) as List<Object?>).cast<String>();

  /// [files] are names of files in [folder], without their ending.
  Future<List<ReadLine>> read(String folder, String files, Pixels p) async {
    final data = TransferableTypedData.fromList([p.data]);
    final json = await _ask(('read', folder, files, data, p.width, p.height, p.blueFirst ? 2 : 0)) as String;
    return [
      for (final l in jsonDecode(json) as List<dynamic>)
        if (l case {'t': final String t, 'c': final num c, 'x': final num x, 'y': final num y, 'w': final num w, 'h': final num h})
          ReadLine(t, c.toDouble(), Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()), starts: l['p'] == true)
    ];
  }

  Future<Object?> _ask(Object work) async {
    _idle?.cancel();
    final id = _next++, c = _waiting[id] = Completer<Object?>();
    try {
      (await (_port ??= _start())).send((id, work));
      return await c.future;
    } finally {
      _waiting.remove(id);
      if (_waiting.isEmpty) {
        _idle?.cancel();
        _idle = Timer(rest, close);
      }
    }
  }

  Future<SendPort> _start() async {
    final answers = _answers = ReceivePort(), ready = Completer<SendPort>();
    answers.listen((m) {
      switch (m) {
        case final SendPort p:
          ready.complete(p);
        case (final int id, final Object? value, null):
          _waiting[id]?.complete(value);
        case (final int id, null, final String error):
          _waiting[id]?.completeError(LangError(error));
        default: // It ended.
          if (answers == _answers) _end('The language engine stopped. Try again.');
      }
    });
    await Isolate.spawn(_work, (answers.sendPort, _library), onExit: answers.sendPort, debugName: 'languages');
    return ready.future;
  }

  void _end(String why) {
    for (final c in _waiting.values) {
      if (!c.isCompleted) c.completeError(LangError(why));
    }
    _answers?.close();
    _answers = null;
    _port = null;
  }

  /// Frees everything. It starts again when it is needed.
  Future<void> close() async {
    _idle?.cancel();
    final port = _port;
    _port = null;
    if (port == null) return;
    final answers = _answers;
    (await port).send(null);
    // The isolate closes its models first, and then its end closes this.
    if (answers == _answers) {
      _answers = null;
    }
    answers?.close();
  }

  static void _work((SendPort, String) start) {
    final (answers, file) = start;
    final inbox = ReceivePort();
    answers.send(inbox.sendPort);
    _Native? native;
    inbox.listen((m) {
      if (m == null) {
        native?.close();
        inbox.close();
        return;
      }
      final (int id, Object work) = m as (int, Object);
      try {
        final n = native ??= _Native(file);
        final Object out = switch (work) {
          ('translate', final List<ModelPaths> models, final List<String> texts) => n.translate(models, texts),
          ('read', final String folder, final String files, final TransferableTypedData data, final int w, final int h, final int red) =>
            n.read(folder, files, data.materialize().asUint8List(), w, h, red),
          _ => throw LangError('Unknown work'),
        };
        answers.send((id, out, null));
      } on ArgumentError {
        answers.send((id, null, "The language engine isn't part of this build."));
      } catch (e) {
        answers.send((id, null, '$e'));
      }
    });
  }
}

/// The calls of native/leaf.h.
class _Native {
  _Native(String file) : this._(DynamicLibrary.open(file));
  _Native._(DynamicLibrary l)
      : _free = l.lookupFunction<_FreeC, _Free>('leaf_free'),
        _open = l.lookupFunction<_Open, _Open>('leaf_translator_open'),
        _translate = l.lookupFunction<_Translate, _Translate>('leaf_translate'),
        _closeTranslator = l.lookupFunction<_CloseC, _Close>('leaf_translator_close'),
        _openReader = l.lookupFunction<_OpenReader, _OpenReader>('leaf_reader_open'),
        _read = l.lookupFunction<_ReadC, _Read>('leaf_read'),
        _closeReader = l.lookupFunction<_CloseC, _Close>('leaf_reader_close');

  final _Free _free;
  final _Open _open;
  final _Translate _translate;
  final _Close _closeTranslator, _closeReader;
  final _OpenReader _openReader;
  final _Read _read;

  /// The newest is last. Two are enough for any pair of languages, and two more for a change.
  final _models = <ModelPaths, Pointer<Void>>{};
  (String, Pointer<Void>)? _reader;

  String _take(Pointer<Utf8> p) {
    final s = p.toDartString();
    _free(p);
    return s;
  }

  Pointer<Void> _opened(Pointer<Void> Function(Pointer<Utf8> Function(String), Pointer<Pointer<Utf8>>) open) => using((a) {
        final error = a<Pointer<Utf8>>()..value = nullptr;
        final p = open((s) => s.toNativeUtf8(allocator: a), error);
        if (error.value != nullptr) _free(error.value);
        if (p == nullptr) throw LangError("A language file can't be opened. Delete the language in Settings and get it again.");
        return p;
      });

  List<String> translate(List<ModelPaths> models, List<String> texts) {
    var out = texts;
    for (final m in models) {
      final t = _models.remove(m) ?? _opened((s, e) => _open(s(m.model), s(m.source), s(m.target), e));
      _models[m] = t;
      if (_models.length > 4) _closeTranslator(_models.remove(_models.keys.first)!);
      out = [for (final x in out) using((a) => _take(_translate(t, x.toNativeUtf8(allocator: a))))];
    }
    return out;
  }

  String read(String folder, String files, Uint8List pixels, int w, int h, int red) {
    final key = '$folder|$files';
    if (_reader?.$1 != key) {
      if (_reader case (_, final old)?) _closeReader(old);
      _reader = null;
      _reader = (key, _opened((s, e) => _openReader(s(folder), s(files), e)));
    }
    return using((a) {
      final p = a<Uint8>(pixels.length);
      p.asTypedList(pixels.length).setAll(0, pixels);
      return _take(_read(_reader!.$2, p, w, h, w * 4, red));
    });
  }

  void close() {
    _models.values.forEach(_closeTranslator);
    if (_reader case (_, final r)?) _closeReader(r);
  }
}
