import 'dart:io';

import 'package:path/path.dart' as p;

import '../app_model.dart';
import '../files/names.dart';
import '../platform/native.dart';

/// A screenshot or a screen recording that is a file.
class Capture {
  const Capture(this.path, this.entry, {required this.video});
  final String path;
  final FileEntry entry;
  final bool video;
}

// Only names that Copyleaf gives, so that other pictures in the same folder are never touched.
final _shot = RegExp(r'^Screenshot \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d( .*)?\.png$');
final _recording = RegExp(r'^Recording \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d( .*)?\.mp4$');

/// Where phones keep them. Each maker has its own folder.
const _phoneFolders = [
  'DCIM/Screenshots', 'Pictures/Screenshots', 'Screenshots', //
  'DCIM/ScreenRecorder', 'DCIM/Screen recordings', 'DCIM/ScreenRecord', 'Movies/ScreenRecord', 'Movies/Screen Recordings', 'Movies/ScreenRecordings', 'Movies/ScreenRecorder', 'Pictures/ScreenRecord',
  'ScreenRecorder', 'Recordings/ScreenRecordings',
];

Future<List<Capture>> findCaptures(AppModel m) async {
  final out = <String, Capture>{};
  Future<void> look(String folder, bool? Function(String name) video) async {
    try {
      await for (final f in Directory(folder).list(followLinks: false)) {
        final name = p.basename(f.path), kind = f is File ? video(name) : null;
        if (kind == null) continue;
        final s = await f.stat();
        out[f.path] = Capture(f.path, FileEntry(name, size: s.size, modified: s.modified.millisecondsSinceEpoch), video: kind);
      }
    } on FileSystemException {
      // There is no such folder, or it may not be opened.
    }
  }

  if (Native.isPhone) {
    if (!await Native.filesAllowed()) return [];
    for (final v in await Native.volumes()) {
      for (final folder in _phoneFolders) {
        await look(
            p.join(v.path, folder),
            (n) => switch (FileKind.of(n)) {
                  _ when n.startsWith('.') => null,
                  FileKind.picture => false,
                  FileKind.video => true,
                  _ => null,
                });
      }
    }
  } else {
    await look(m.shotFolder, (n) => _shot.hasMatch(n) ? false : null);
    await look(m.recordingFolder, (n) => _recording.hasMatch(n) ? true : null);
  }
  return out.values.toList()..sort((a, b) => b.entry.modified - a.entry.modified);
}

/// Deletes files for good, and returns how many stayed.
Future<int> eraseFiles(Iterable<String> paths) async {
  final gone = <String>[];
  var failed = 0;
  for (final x in paths) {
    try {
      await File(x).delete();
      gone.add(x);
    } on FileSystemException {
      failed++;
    }
  }
  if (gone.isNotEmpty) await Native.scan(gone);
  return failed;
}
