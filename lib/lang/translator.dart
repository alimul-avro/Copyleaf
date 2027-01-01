import 'dart:async';
import 'dart:convert' show ChunkedConversionSink;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'engine.dart';
import 'languages.dart';

/// A piece of text in a picture that belongs together.
class TextBlock {
  TextBlock(this.lines);
  final List<ReadLine> lines;
  ui.Rect get place => lines.map((l) => l.place).reduce((a, b) => a.expandToInclude(b));
  double get lineHeight => lines.map((l) => l.place.height).reduce((a, b) => a + b) / lines.length;

  /// Its lines as one text, because a sentence goes on in the next line.
  String get text {
    final b = StringBuffer(lines.first.text);
    for (var i = 1; i < lines.length; i++) {
      final before = lines[i - 1].text, next = lines[i].text;
      final script = Languages.scriptOf(before);
      if (script != 'Han' && script != 'Kana' && script != 'Thai') b.write(' ');
      b.write(next);
    }
    return b.toString();
  }

  static List<TextBlock> of(List<ReadLine> lines) {
    final out = <TextBlock>[];
    for (final l in lines) {
      final last = out.lastOrNull;
      if (last == null || l.starts || !last._goesOn(l)) {
        out.add(TextBlock([l]));
      } else {
        last.lines.add(l);
      }
    }
    return out;
  }

  /// A menu or a list has short lines, which are not one sentence.
  bool _goesOn(ReadLine l) {
    final a = lines.last.place, b = l.place, h = lineHeight;
    if (b.top - a.bottom > h * .9 || b.top < a.top) return false;
    if (b.height > h * 1.5 || b.height < h / 1.7) return false;
    if (RegExp(r'^\s*([•●▪*-]|\d{1,2}[.)])\s').hasMatch(l.text)) return false;
    final right = [for (final x in lines) x.place.right, b.right].reduce((a, b) => a > b ? a : b);
    final left = [for (final x in lines) x.place.left, b.left].reduce((a, b) => a < b ? a : b);
    return (b.left - a.left).abs() < h * 4 && a.width > (right - left) * .6;
  }
}

/// Reads and translates on this device. What it needs for a language is downloaded once.
class Translator {
  Translator(this.languages, this.folder, {http.Client? client, LangEngine? engine})
      : _http = client ?? http.Client(),
        engine = engine ?? LangEngine();

  static Future<Translator> open(Directory dir) async =>
      Translator(Languages(await rootBundle.loadString('assets/languages/languages.json')), Directory(p.join(dir.path, 'languages')));

  final Languages languages;
  final Directory folder;
  final LangEngine engine;
  final http.Client _http;

  void close() {
    _http.close();
    unawaited(engine.close());
  }

  // Files

  File _file(LangFile f) => File(p.join(folder.path, f.name));
  final _here = <String>{};
  bool has(LangFile f) {
    if (_here.contains(f.name)) return true;
    final s = _file(f).statSync();
    return s.type == FileSystemEntityType.file && s.size == f.size && _here.add(f.name);
  }

  /// The steps from one language to another. All go through English.
  List<List<LangFile>> _steps(Language from, Language to) =>
      from == to ? const [] : [if (from.from.isNotEmpty) from.from, if (to.to.isNotEmpty) to.to];

  /// What is missing to translate.
  Set<LangFile> missing(Language from, Language to) => {
        for (final s in _steps(from, to))
          for (final f in s)
            if (!has(f)) f
      };

  /// The files that read [from]. The ones for other scripts can also read English.
  List<LangFile> _readers(Iterable<Language> from) {
    final all = {for (final l in from) l.reader}.toList();
    if (all.isEmpty) all.add(languages.bangla.reader);
    final wide = all.any((f) => f.path.contains('/script/'));
    if (wide && all.length > 1) all.remove(languages.english.reader);
    if (!wide && !all.contains(languages.english.reader) && all.length == 1 && from.first.script != 'Latin') {
      all.add(languages.english.reader);
    }
    return all;
  }

  Set<LangFile> missingReaders(Iterable<Language> from) =>
      {for (final f in _readers(from)) if (!has(f) && f != languages.bangla.reader) f};

  static int sizeOf(Iterable<LangFile> files) => files.fold(0, (n, f) => n + f.packed);

  final _getting = <String, Future<void>>{};

  /// Downloads [files] and checks them. [progress] goes from 0 to 1.
  Future<void> get(Iterable<LangFile> files, {void Function(double part)? progress}) async {
    await folder.create(recursive: true);
    final all = sizeOf(files);
    var done = 0;
    for (final f in files) {
      if (!has(f)) {
        await (_getting[f.name] ??= _get(f, (n) => progress?.call((done + n) / all)).whenComplete(() {
          _getting.remove(f.name);
        }));
      }
      done += f.packed;
      progress?.call(done / all);
    }
  }

  Future<void> _get(LangFile f, void Function(int n) progress) async {
    final part = File('${_file(f).path}.part');
    try {
      final r = await _http.send(http.Request('GET', Uri.parse(f.path))).timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) throw LangError("The language can't be downloaded now (${r.statusCode}). Try again later.");
      var n = 0, size = 0;
      late final Digest digest;
      final hash = sha256.startChunkedConversion(ChunkedConversionSink.withCallback((d) => digest = d.single));
      final out = part.openWrite();
      try {
        final packed = r.stream.timeout(const Duration(seconds: 40)).map((b) {
          progress(n += b.length);
          return b;
        });
        await out.addStream((f.zipped ? packed.transform(gzip.decoder) : packed).map((b) {
          size += b.length;
          if (size > f.size) throw LangError('The download is not what was expected. Try again.');
          hash.add(b);
          return b;
        }));
      } finally {
        await out.close();
      }
      hash.close();
      if (size != f.size || '$digest' != f.hash) throw LangError('The download is not what was expected. Try again.');
      await part.rename(_file(f).path);
    } on LangError {
      rethrow;
    } on FileSystemException {
      throw LangError("The language can't be saved. Is there enough space?");
    } on Exception {
      throw LangError('The language needs the internet once. Check the connection and try again.');
    } finally {
      try {
        await part.delete();
      } on FileSystemException {
        // It has its real name now.
      }
    }
  }

  /// The languages that are on this device besides the ones that come with the app, and their sizes.
  Map<Language, int> get saved {
    final out = <Language, int>{};
    for (final l in languages.all) {
      final here = [for (final f in {...l.to, ...l.from, if (l.code != 'bn') l.reader}) if (has(f)) f];
      if (here.isNotEmpty) out[l] = here.fold(0, (n, f) => n + f.size);
    }
    return out;
  }

  /// Deletes a language. Files that it shares with a similar language go too, and come back when needed.
  Future<void> delete(Language l) async {
    await engine.close();
    for (final f in {...l.to, ...l.from, if (l.code != 'bn') l.reader}) {
      _here.remove(f.name);
      final file = _file(f);
      if (await file.exists()) await file.delete();
    }
  }

  // Reading

  /// Reads the text in a picture that has one or more of the languages [from].
  Future<List<ReadLine>> read(Pixels picture, Iterable<Language> from) async {
    final own = languages.bangla.reader;
    final files = _readers(from);
    if (files.contains(own) && !has(own)) {
      await folder.create(recursive: true);
      final data = await rootBundle.load('assets/languages/${own.name}');
      final part = File('${_file(own).path}.part');
      await part.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      await part.rename(_file(own).path);
    }
    return engine.read(folder.path, files.map((f) => p.basenameWithoutExtension(f.name)).join('+'), picture);
  }

  static Future<Pixels> decode(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
        return Pixels(data!.buffer.asUint8List(), image.width, image.height);
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  // Translating

  Future<List<String>> _translate(List<String> texts, Language from, Language to) => engine.translate([
        for (final s in _steps(from, to)) (model: _file(s[0]).path, source: _file(s[1]).path, target: s.length > 2 ? _file(s[2]).path : '')
      ], texts);

  /// Translates [text] and keeps its lines. The files must be here.
  Future<String> translate(String text, Language from, Language to) async => (await _translate([text], from, to)).single;

  /// Translates each block that isn't in [to] already. Returns null for the others.
  Future<List<String?>> translateAll(List<String> blocks, Language from, Language to) async {
    final out = List<String?>.filled(blocks.length, null);
    final work = <Language, List<int>>{};
    for (final (i, b) in blocks.indexed) {
      final script = Languages.scriptOf(b);
      if (script == null) continue;
      // A page often has pieces in a different language, most often English.
      final l = script == from.script || script == 'Han' && from.script == 'Kana'
          ? from
          : script == 'Latin'
              ? languages.english
              : languages.detect(b) ?? from;
      if (l == to || l != from && missing(l, to).isNotEmpty) continue;
      (work[l] ??= []).add(i);
    }
    for (final MapEntry(key: l, value: at) in work.entries) {
      final done = await _translate([for (final i in at) blocks[i]], l, to);
      for (final (n, i) in at.indexed) {
        out[i] = done[n];
      }
    }
    return out;
  }
}
