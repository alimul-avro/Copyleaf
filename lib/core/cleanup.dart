import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_model.dart';
import '../files/hub.dart';
import '../platform/native.dart';
import 'captures.dart';
import 'features.dart';
import 'store.dart';

/// Something that takes space and can be deleted.
class CleanItem {
  CleanItem(this.name, this.note, {required this.size, required this.count, required this.safe, required this.run});
  final String name, note;
  final int size, count;

  /// Comes back by itself when it is needed. Nothing that the person made.
  final bool safe;

  /// Returns how many things couldn't be deleted.
  final Future<int> Function() run;
}

Future<(int, int)> _sizeOf(Iterable<FileSystemEntity> all) async {
  var size = 0, count = 0;
  for (final e in all) {
    if (e is File) {
      if (!await e.exists()) continue;
      size += await e.length();
      count++;
    } else if (e is Directory && await e.exists()) {
      await for (final f in e.list(recursive: true, followLinks: false).handleError((Object _) {})) {
        if (f is! File) continue;
        size += (await f.stat()).size;
        count++;
      }
    }
  }
  return (size, count);
}

Future<int> _erase(Iterable<FileSystemEntity> all) async {
  var failed = 0;
  for (final e in all) {
    try {
      if (await e.exists()) await e.delete(recursive: true);
    } on FileSystemException {
      failed++; // Another program has it open.
    }
  }
  return failed;
}

/// Everything that can be cleaned on this device, without what is empty.
Future<List<CleanItem>> findCleanable(AppModel m) async {
  final out = <CleanItem>[];
  final temp = (await getTemporaryDirectory()).path;
  final cache = [
    Directory(p.join(temp, 'copyleaf')),
    await FilesHub.openFolder(),
    // On a PC this folder would belong to other programs.
    if (Native.isPhone) Directory(p.join(temp, 'shared')),
  ];
  final (cached, cachedFiles) = await _sizeOf(cache);
  out.add(CleanItem('Cache', 'Previews and copies of files that were opened or shared.', size: cached, count: cachedFiles, safe: true, run: () async {
    m.files.forgetThumbs();
    return _erase(cache);
  }));

  if (!const {UpdateStep.downloading, UpdateStep.ready, UpdateStep.ask}.contains(m.updateStep)) {
    final old = [Directory(p.join(m.folder.path, 'update'))];
    final (size, count) = await _sizeOf(old);
    out.add(CleanItem('Update leftovers', 'Installers that were used already.', size: size, count: count, safe: true, run: () => _erase(old)));
  }

  final names = [for (final e in const ['', '-wal', '-shm']) File(p.join(m.folder.path, 'files', 'names.db$e'))];
  final (listed, _) = await _sizeOf(names);
  out.add(CleanItem('Search list', 'The names for Fast search. It is made again when it is needed.', size: listed, count: listed > 0 ? 1 : 0, safe: true, run: () async {
    if (!m.on(Feature.files)) return _erase(names);
    await m.files.call(null, 'clearIndex', {});
    return 0;
  }));

  final ended = m.files.jobs.value.where((j) => j.over).length;
  out.add(CleanItem('Finished transfers', 'Only the list. The files stay.', size: 0, count: ended, safe: true, run: () async {
    m.files.clearJobs();
    return 0;
  }));

  final captures = await findCaptures(m);
  for (final video in [false, true]) {
    final some = captures.where((c) => c.video == video).toList();
    out.add(CleanItem(video ? 'Screen recordings' : 'Screenshots', Native.isPhone ? 'All in the folders of this phone.' : 'In ${video ? m.recordingFolder : m.shotFolder}',
        size: some.fold(0, (n, c) => n + c.entry.size), count: some.length, safe: false, run: () => eraseFiles(some.map((c) => c.path))));
  }

  final pictures = [for (final c in m.store.list(const HistoryView())) if (c.kind == ClipKind.image && !c.pinned) c];
  out.add(CleanItem('Pictures in the clip history', 'Also on your synced devices. Pinned ones and folders stay.',
      size: pictures.fold(0, (n, c) => n + c.size), count: pictures.length, safe: false, run: () async {
    m.store.delete(pictures.map((c) => c.id));
    return 0;
  }));

  if (m.on(Feature.files)) {
    try {
      final bin = (await m.files.call(null, 'bin', {}) as List).cast<Map<Object?, Object?>>();
      out.add(CleanItem('Bin', 'What you deleted in Files.',
          size: bin.fold(0, (n, b) => n + ((b['entry']! as Map)['s'] as int? ?? 0)), count: bin.length, safe: false, run: () async {
        await m.files.call(null, 'erase', {'ids': [for (final b in bin) b['id']]});
        return 0;
      }));
    } on Object {
      // No file access on this phone. Then there is no bin either.
    }
  }
  return [for (final x in out) if (x.count > 0) x];
}
