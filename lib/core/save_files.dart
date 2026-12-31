import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'store.dart';

/// A kind of file that a clip can be saved as.
class SaveType {
  const SaveType(this.name, this.ending, this.mime);
  final String name, ending, mime;
}

/// The kinds of files for a clip, with the best one first. Empty for copied files, which
/// keep their own kind.
List<SaveType> saveTypes(Formats f) => [
      if (f['png'] != null) ...const [SaveType('PNG picture', 'png', 'image/png'), SaveType('JPEG picture', 'jpg', 'image/jpeg')],
      if (f['png'] == null && f['files'] == null) const SaveType('Text', 'txt', 'text/plain'),
      if (f['html'] != null) const SaveType('Web page', 'html', 'text/html'),
      if (f['rtf'] != null) const SaveType('Rich text', 'rtf', 'application/rtf'),
    ];

Future<List<int>> contentsAs(Formats f, String ending) async => switch (ending.toLowerCase()) {
      'png' => f['png']!,
      'jpg' || 'jpeg' when f['png'] != null => await _jpeg(f['png']!),
      'html' || 'htm' when f['html'] != null => [...utf8.encode('<!DOCTYPE html>\n<meta charset="utf-8">\n'), ...f['html']!],
      'rtf' when f['rtf'] != null => f['rtf']!,
      _ => f['png'] ?? utf8.encode(Store.textOf(f) ?? ''),
    };

Future<Uint8List> _jpeg(Uint8List png) => Isolate.run(() {
      final i = img.decodeImage(png);
      if (i == null) throw const FormatException('This picture cannot be read.');
      // JPEG has no transparency. See-through parts become white, not black.
      final out = img.Image(width: i.width, height: i.height)..clear(img.ColorRgb8(255, 255, 255));
      return img.encodeJpg(img.compositeImage(out, i), quality: 92);
    });

/// A file name made from the text of a clip.
String fileNameFrom(String s) {
  final wanted = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
  final short = String.fromCharCodes(wanted.runes.take(60)).replaceAll(RegExp(r'[ .]+$'), '');
  // Windows reserves these names.
  return short.isEmpty || RegExp(r'^(con|prn|aux|nul|com\d|lpt\d)(\..*)?$', caseSensitive: false).hasMatch(short) ? 'Clip' : short;
}

/// Such as "Screenshot 2026-12-31 10.05.09".
String datedName(String what, DateTime t) {
  String two(int n) => '$n'.padLeft(2, '0');
  return '$what ${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}.${two(t.minute)}.${two(t.second)}';
}

/// A path in [folder] that nothing uses yet. Makes the folder when it is missing.
Future<String> freePath(String folder, String name, String ending) async {
  await Directory(folder).create(recursive: true);
  final e = ending.isEmpty ? '' : '.$ending';
  var path = p.join(folder, '$name$e');
  for (var i = 2; await FileSystemEntity.type(path) != FileSystemEntityType.notFound; i++) {
    path = p.join(folder, '$name $i$e');
  }
  return path;
}

/// Copies files and folders into [folder]. Never replaces anything.
Future<void> copyInto(List<String> paths, String folder) async {
  for (final from in paths) {
    final directory = await FileSystemEntity.isDirectory(from);
    if (directory && (p.equals(from, folder) || p.isWithin(from, folder))) {
      throw StoreError("A folder can't be saved inside itself.");
    }
    if (!directory) {
      final to = await freePath(folder, p.basenameWithoutExtension(from), p.extension(from).replaceFirst('.', ''));
      await File(from).copy(to);
      continue;
    }
    final to = await freePath(folder, p.basename(from), '');
    await Directory(to).create();
    await for (final e in Directory(from).list(recursive: true, followLinks: false)) {
      final path = p.join(to, p.relative(e.path, from: from));
      if (e is Directory) await Directory(path).create(recursive: true);
      if (e is File) {
        await Directory(p.dirname(path)).create(recursive: true);
        await e.copy(path);
      }
    }
  }
}
