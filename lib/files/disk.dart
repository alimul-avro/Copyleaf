import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/vault_crypto.dart' show newId;
import '../platform/windows_info.dart';
import 'fast.dart';
import 'names.dart';

typedef Args = Map<String, Object?>;
typedef Progress = void Function(Map<String, Object?> now);

/// Lets background work rest between steps, and wait while the device needs its power for
/// other things.
class Gate {
  Gate({this.rest = Duration.zero});

  /// A pause after every hundred files.
  Duration rest;
  Completer<void>? _closed;
  bool get open => _closed == null;
  set open(bool v) {
    if (v == open) return;
    if (v) {
      _closed!.complete();
      _closed = null;
    } else {
      _closed = Completer<void>();
    }
  }

  Future<void> pass() async {
    while (_closed != null) {
      await _closed!.future;
    }
    // Also without a rest, so that transfers and answers get their turn.
    await Future<void>.delayed(rest);
  }
}

/// A file that is being read, piece by piece.
class Reading {
  Reading(this.size, this.modified, this.pieces, this.root);
  final int size, modified;
  final Stream<Uint8List> pieces;

  /// The hash of the whole file, after all pieces are read. Null when it isn't checked.
  final Future<Uint8List?> Function() root;
}

/// What happens when a file is there already.
enum IfExists {
  keepBoth('Keep both'),
  replace('Replace, and keep the old one in the bin'),
  skip('Skip');

  const IfExists(this.label);
  final String label;
}

/// The files of this device, by their real paths. Everything that is asked about or changed
/// here, by the person or by another device, goes through this.
class Disk {
  Disk({Fast? fast, this.spaceOf, this.volumes = const []}) : fast = fast ?? Fast.system;
  final Fast fast;

  /// The free and the total bytes of the drive that a path is on.
  final Future<({int free, int total})?> Function(String path)? spaceOf;

  /// Android: the folders that hold the phone's storage and its cards.
  List<String> volumes;

  /// The bins that were used. They can be on several drives.
  final bins = <String>{};
  void Function()? onBins;

  /// A new file, for the phone's gallery.
  void Function(String path)? onWritten;

  /// Finds names in the search index. Null when it doesn't cover a folder.
  Map<String, Object?>? Function(String path, Args a)? lookup;

  /// How many results about folders are remembered.
  int cacheSize = 2000;

  /// The folder sizes of what was analyzed last, so that its tree opens at once. By the whole path.
  Map<String, ({int size, int files})> _tree = {};
  Timer? _treeEnd;
  final _sizes = <String, ({int size, int files, int folders, DateTime at})>{};

  /// The same operations for this device and, behind a check of their paths, for other devices.
  Future<Object?> call(String op, Args a, {Progress? progress, Stop? stop, Gate? gate}) async {
    final path = a['path'] as String? ?? '', s = stop ?? Stop();
    try {
      switch (op) {
        case 'list':
          return [for (final e in await list(path)) e.toJson()];
        case 'stat':
          return (await stat(path))?.toJson();
        case 'mkdir':
          await _noFile(path);
          await Directory(path).create(recursive: true);
          return null;
        case 'new':
          return await _new(path, a['name']! as String);
        case 'rename':
          return await _rename(path, a['name']! as String);
        case 'move':
          return await move(path, a['to']! as String);
        case 'delete':
          await delete(path, forever: a['forever'] == true);
          return null;
        case 'size':
          return await size(path, fresh: a['fresh'] == true, progress: progress, stop: s, gate: gate);
        case 'walk':
          return await _walked(path, progress, s, gate);
        case 'search':
          return await _search(path, a, progress, s, gate);
        case 'analyze':
          return await _analyze(path, progress, s, gate);
        case 'branch':
          return await _branch(path, {...?(a['known'] as List?)?.cast<String>()}, s);
        case 'dupes':
          return await _duplicates(path, progress, s, gate);
        case 'hash':
          return base64.encode(await hash(path, a['length'] as int?, stop: s));
        case 'part':
          final f = File('$path$partEnding');
          return await f.exists() ? await f.length() : 0;
        case 'partHash':
          return base64.encode(await hash('$path$partEnding', a['length'] as int?, stop: s));
        case 'unpart':
          final f = File('$path$partEnding');
          if (await f.exists()) await f.delete();
          if (await FileSystemEntity.isDirectory(path)) {
            await for (final e in Directory(path).list(recursive: true, followLinks: false)) {
              if (e is File && e.path.endsWith(partEnding)) await e.delete();
            }
          }
          return null;
        case 'plan':
          return await _plan(path, (a['names']! as List).cast<String>(), IfExists.values.byName(a['policy']! as String));
        case 'space':
          final v = await spaceOf?.call(path);
          return v == null ? null : {'free': v.free, 'total': v.total};
        case 'text':
          final f = await File(path).open();
          try {
            return base64.encode(await f.read(min(a['length'] as int? ?? 262144, 1 << 20)));
          } finally {
            await f.close();
          }
      }
    } on FileSystemException catch (e) {
      throw FileProblem.from(e);
    }
    throw FileProblem('Update Copyleaf on both devices.');
  }

  /// A path below [base], from one with `/` between its parts.
  static String below(String base, String rel) => rel.isEmpty ? base : p.joinAll([base, ...rel.split('/')]);

  static FileEntry? _entry(FileSystemEntity e, [String? name]) {
    final n = name ?? p.basename(e.path), link = e is Link;
    final FileStat s;
    try {
      s = e.statSync();
    } on FileSystemException {
      return null;
    }
    if (s.type == FileSystemEntityType.notFound && !link) return null;
    final dir = s.type == FileSystemEntityType.directory;
    return FileEntry(n,
        dir: dir,
        size: dir ? 0 : max(0, s.size),
        modified: max(0, s.modified.millisecondsSinceEpoch),
        hidden: n.startsWith('.') || Platform.isWindows && WindowsInfo.hidden(e.path),
        link: link);
  }

  Future<List<FileEntry>> list(String path) async {
    final out = <FileEntry>[];
    var n = 0;
    await for (final e in Directory(path).list(followLinks: false)) {
      if (p.basename(e.path) == binFolder || e.path.endsWith(partEnding)) continue;
      if (_entry(e) case final v?) out.add(v);
      if (++n % 200 == 0) await Future<void>.delayed(Duration.zero);
    }
    return out;
  }

  Future<FileEntry?> stat(String path) async {
    final t = await FileSystemEntity.type(path, followLinks: false);
    return switch (t) {
      FileSystemEntityType.notFound => null,
      FileSystemEntityType.directory => _entry(Directory(path)),
      FileSystemEntityType.link => _entry(Link(path)),
      _ => _entry(File(path)),
    };
  }

  static Future<bool> there(String path) async => await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.notFound;

  Future<void> _noFile(String path) async {
    if (await FileSystemEntity.isFile(path)) throw FileProblem('"${p.basename(path)}" is a file, not a folder.', kind: 'exists');
  }

  static void _nameOk(String name) {
    if (badName(name) case final why?) throw FileProblem(why);
  }

  Future<String> _new(String folder, String name) async {
    _nameOk(name);
    final to = p.join(folder, name);
    if (await there(to)) throw FileProblem('"$name" exists already.', kind: 'exists');
    await Directory(to).create();
    return name;
  }

  Future<String> _rename(String path, String name) async {
    _nameOk(name);
    final to = p.join(p.dirname(path), name);
    if (to == path) return name;
    // Only the case may change on Windows, where both names are the same file.
    if (await there(to) && !(await FileSystemEntity.identical(path, to))) throw FileProblem('"$name" exists already.', kind: 'exists');
    await _renameTo(path, to);
    return name;
  }

  static Future<void> _renameTo(String path, String to) async {
    switch (await FileSystemEntity.type(path, followLinks: false)) {
      case FileSystemEntityType.directory:
        await Directory(path).rename(to);
      case FileSystemEntityType.link:
        await Link(path).rename(to);
      case FileSystemEntityType.notFound:
        throw FileProblem('"${p.basename(path)}" isn\'t there any more.', kind: 'gone');
      default:
        await File(path).rename(to);
    }
  }

  /// Within one drive, where it takes no time. Fails with `cross` for two drives.
  Future<String> move(String path, String to) async {
    if (p.equals(path, to)) return p.basename(to);
    if (p.isWithin(path, to)) throw FileProblem("A folder can't be moved into itself.");
    if (await there(to)) throw FileProblem('"${p.basename(to)}" exists already.', kind: 'exists');
    if (Platform.isWindows && p.rootPrefix(path).toLowerCase() != p.rootPrefix(to).toLowerCase()) {
      throw FileProblem('"${p.basename(path)}" is on a different drive.', kind: 'cross');
    }
    await _renameTo(path, to);
    _forget(path);
    return p.basename(to);
  }

  // The bin

  Future<void> delete(String path, {bool forever = false}) async {
    if (p.equals(path, p.rootPrefix(path)) || volumes.any((v) => p.equals(v, path))) throw FileProblem("A whole drive can't be deleted.");
    if (!await there(path)) throw FileProblem('"${p.basename(path)}" isn\'t there any more.', kind: 'gone');
    _forget(path);
    if (forever) return _erase(path);
    final places = [_volume(path), p.dirname(path)];
    for (final (i, place) in places.indexed) {
      if (place == null) continue;
      final bin = p.join(place, binFolder), id = newId(), home = Directory(p.join(bin, id));
      try {
        final fresh = !await Directory(bin).exists();
        await home.create(recursive: true);
        if (fresh) {
          if (Platform.isWindows) WindowsInfo.hide(bin);
          // Keeps deleted pictures out of the phone's gallery.
          await File(p.join(bin, '.nomedia')).writeAsString('');
        }
        await File(p.join(home.path, 'info.json')).writeAsString(jsonEncode({'path': path, 'at': DateTime.now().millisecondsSinceEpoch}), flush: true);
        await _renameTo(path, p.join(home.path, p.basename(path)));
        if (bins.add(bin)) onBins?.call();
        return;
      } on FileSystemException catch (e) {
        if (await home.exists()) await home.delete(recursive: true);
        final problem = FileProblem.from(e, p.basename(path));
        // Some drives don't let programs write at the top. Then the bin is beside the file.
        if (i == places.length - 1 || problem.kind == 'busy') throw problem;
      }
    }
  }

  String? _volume(String path) {
    if (Platform.isWindows) return p.rootPrefix(path);
    final on = volumes.where((v) => p.isWithin(v, path)).toList()..sort((a, b) => b.length - a.length);
    return on.firstOrNull;
  }

  static Future<void> _erase(String path) async {
    switch (await FileSystemEntity.type(path, followLinks: false)) {
      case FileSystemEntityType.directory:
        await Directory(path).delete(recursive: true);
      case FileSystemEntityType.link:
        await Link(path).delete();
      default:
        await File(path).delete();
    }
  }

  /// What is in the bins: an id, where it was, when it was deleted, and the entry.
  Future<List<({String id, String home, String from, int at, FileEntry entry})>> binned() async {
    final out = <({String id, String home, String from, int at, FileEntry entry})>[];
    for (final bin in bins.toList()) {
      final d = Directory(bin);
      if (!await d.exists()) continue;
      await for (final e in d.list(followLinks: false)) {
        if (e is! Directory) continue;
        try {
          final j = jsonDecode(await File(p.join(e.path, 'info.json')).readAsString()) as Map<String, dynamic>, from = j['path'] as String;
          final entry = await stat(p.join(e.path, p.basename(from)));
          if (entry != null) out.add((id: p.basename(e.path), home: e.path, from: from, at: j['at'] as int, entry: entry));
        } on Object {
          // Not complete, or not from Copyleaf.
        }
      }
    }
    return out..sort((a, b) => b.at - a.at);
  }

  /// Puts something back where it was. Returns its path, which is new when the old one is taken.
  Future<String> restore(({String id, String home, String from, int at, FileEntry entry}) b) async {
    final folder = p.dirname(b.from);
    await Directory(folder).create(recursive: true);
    final to = p.join(folder, await _free(folder, p.basename(b.from), dir: b.entry.dir));
    await _renameTo(p.join(b.home, p.basename(b.from)), to);
    await Directory(b.home).delete(recursive: true);
    _forget(to);
    return to;
  }

  Future<void> eraseBinned(({String id, String home, String from, int at, FileEntry entry}) b) => Directory(b.home).delete(recursive: true);

  /// Erases what was deleted long ago.
  Future<void> tidyBins(Duration keep) async {
    final before = DateTime.now().subtract(keep).millisecondsSinceEpoch;
    for (final b in await binned()) {
      if (b.at < before) await eraseBinned(b).catchError((Object _) {});
    }
  }

  // Looking through folders

  void _forget(String path) {
    bool touched(String k) => p.equals(k, path) || p.isWithin(k, path) || p.isWithin(path, k);
    _sizes.removeWhere((k, _) => touched(k));
    _tree.removeWhere((k, _) => touched(k));
  }

  /// Everything below [path], with folders before what is in them. Links aren't followed.
  /// [skipped] counts folders that this device keeps closed.
  Stream<FileEntry> walk(String path, {required Stop stop, Gate? gate, void Function()? skipped}) async* {
    final todo = [''];
    var n = 0;
    while (todo.isNotEmpty) {
      final rel = todo.removeLast();
      stop.check();
      final inside = <FileSystemEntity>[];
      try {
        await for (final e in Directory(below(path, rel)).list(followLinks: false)) {
          inside.add(e);
        }
      } on FileSystemException {
        if (rel.isEmpty) rethrow;
        skipped?.call();
        continue;
      }
      for (final e in inside) {
        final name = p.basename(e.path);
        if (e is Link || name == binFolder || name.endsWith(partEnding)) continue;
        final v = _entry(e, rel.isEmpty ? name : '$rel/$name');
        if (v == null) continue;
        if (++n % 100 == 0) {
          await (gate?.pass() ?? Future<void>.delayed(Duration.zero));
          stop.check();
        }
        if (v.dir) todo.add(v.name);
        yield v;
      }
    }
  }

  Future<Map<String, Object?>> size(String path, {bool fresh = false, Progress? progress, required Stop stop, Gate? gate}) async {
    final e = await stat(path);
    if (e == null) throw FileProblem('"${p.basename(path)}" isn\'t there any more.', kind: 'gone');
    if (!e.dir) return {'size': e.size, 'files': 1, 'folders': 0};
    final old = _sizes[path];
    if (!fresh && old != null && DateTime.now().difference(old.at) < const Duration(minutes: 10)) {
      return {'size': old.size, 'files': old.files, 'folders': old.folders};
    }
    var size = 0, files = 0, folders = 0, skipped = 0;
    final say = _Pace(progress);
    await for (final v in walk(path, stop: stop, gate: gate, skipped: () => skipped++)) {
      if (v.dir) {
        folders++;
      } else {
        files++;
        size += v.size;
      }
      say(() => {'size': size, 'files': files, 'folders': folders});
    }
    if (cacheSize > 0) {
      if (_sizes.length >= cacheSize) _sizes.remove(_sizes.keys.first);
      _sizes[path] = (size: size, files: files, folders: folders, at: DateTime.now());
    }
    return {'size': size, 'files': files, 'folders': folders, if (skipped > 0) 'skipped': skipped};
  }

  /// Sends the entries in groups, because there can be very many.
  Future<Object?> _walked(String path, Progress? progress, Stop stop, Gate? gate) async {
    var group = <Map<String, Object?>>[];
    var skipped = 0;
    await for (final v in walk(path, stop: stop, gate: gate, skipped: () => skipped++)) {
      group.add(v.toJson());
      if (group.length >= 500) {
        progress?.call({'entries': group});
        group = [];
      }
    }
    return {'entries': group, 'skipped': skipped};
  }

  /// Whether a name has all the words, and the entry is of the wanted kind.
  static bool matches(FileEntry e, Args a) {
    final name = e.name.substring(e.name.lastIndexOf('/') + 1).toLowerCase();
    final kind = a['kind'] as String?, least = a['least'] as int? ?? 0;
    return (a['text'] as String? ?? '').toLowerCase().split(' ').every(name.contains) &&
        (kind == null || e.kind.name == kind) &&
        (least == 0 || e.size >= least);
  }

  static const searchLimit = 1000;

  Future<Object?> _search(String path, Args a, Progress? progress, Stop stop, Gate? gate) async {
    if (a['fresh'] != true) {
      if (lookup?.call(path, a) case final known?) return known;
    }
    var found = <Map<String, Object?>>[];
    var total = 0, seen = 0;
    final say = _Pace(progress, every: 250);
    await for (final v in walk(path, stop: stop, gate: gate)) {
      seen++;
      if (matches(v, a)) {
        found.add(v.toJson());
        if (++total >= searchLimit) break;
      }
      say(() {
        final now = found;
        found = [];
        return {'found': now, 'seen': seen};
      });
    }
    return {'found': found, 'seen': seen, 'more': total >= searchLimit};
  }

  Future<Object?> _analyze(String path, Progress? progress, Stop stop, Gate? gate) async {
    final kinds = <String, List<int>>{}, sums = <String, List<int>>{'': [0, 0]};
    final big = <FileEntry>[];
    var size = 0, files = 0, folders = 0, skipped = 0, smallest = 0;
    final say = _Pace(progress);
    await for (final v in walk(path, stop: stop, gate: gate, skipped: () => skipped++)) {
      if (v.dir) {
        folders++;
        sums[v.name] = [0, 0];
        continue;
      }
      files++;
      size += v.size;
      final k = kinds.putIfAbsent(v.kind.name, () => [0, 0]);
      k[0] += v.size;
      k[1]++;
      final cut = v.name.lastIndexOf('/'), own = sums[cut < 0 ? '' : v.name.substring(0, cut)]!;
      own[0] += v.size;
      own[1]++;
      if (v.size > smallest) {
        big.add(v);
        if (big.length >= 200) {
          big
            ..sort((a, b) => b.size - a.size)
            ..length = 100;
          smallest = big.last.size;
        }
      }
      say(() => {'size': size, 'files': files});
    }
    big.sort((a, b) => b.size - a.size);
    // A folder comes after the one that it is in, so that this goes from the inside out.
    for (final name in sums.keys.toList().reversed) {
      if (name.isEmpty) continue;
      final cut = name.lastIndexOf('/'), up = sums[cut < 0 ? '' : name.substring(0, cut)]!, own = sums[name]!;
      up[0] += own[0];
      up[1] += own[1];
    }
    _tree = {for (final MapEntry(:key, :value) in sums.entries) below(path, key): (size: value[0], files: value[1])};
    _treeEnd?.cancel();
    _treeEnd = Timer(const Duration(minutes: 20), () => _tree = {});
    return {
      'size': size, 'files': files, 'folders': folders, 'skipped': skipped, 'kinds': kinds, //
      'big': [for (final e in big.take(100)) e.toJson()],
    };
  }

  /// What is in a folder, with the size of each folder and the number of files in it. The
  /// sizes of [known] folders aren't needed, so nobody waits for them.
  Future<Object?> _branch(String path, Set<String> known, Stop stop) async {
    final files = <String, int>{}, entries = <Map<String, Object?>>[];
    for (final e in await list(path)) {
      if (!e.dir || e.link) {
        entries.add(e.toJson());
        continue;
      }
      var own = _tree[below(path, e.name)];
      if (own == null && known.contains(e.name)) own = (size: 0, files: 0);
      if (own == null) {
        try {
          final r = await size(below(path, e.name), stop: stop);
          own = (size: r['size']! as int, files: r['files']! as int);
        } on FileSystemException {
          own = (size: 0, files: 0); // This device keeps it closed.
        }
      }
      entries.add(FileEntry(e.name, dir: true, size: own.size, modified: e.modified, hidden: e.hidden).toJson());
      files[e.name] = own.files;
    }
    return {'entries': entries, 'files': files};
  }

  /// Files with the same contents. Compares sizes first, then both ends, and then everything.
  Future<Object?> _duplicates(String path, Progress? progress, Stop stop, Gate? gate) async {
    final bySize = <int, List<FileEntry>>{};
    var seen = 0;
    final say = _Pace(progress);
    await for (final v in walk(path, stop: stop, gate: gate)) {
      if (v.dir || v.size == 0) continue;
      seen++;
      (bySize[v.size] ??= []).add(v);
      say(() => {'seen': seen, 'part': 0.0});
    }
    final groups = bySize.values.where((g) => g.length > 1).toList()..sort((a, b) => b.first.size - a.first.size);
    final total = groups.fold(0, (n, g) => n + g.length * g.first.size);
    final out = <Map<String, Object?>>[];
    var done = 0;
    Future<Map<String, List<FileEntry>>> split(List<FileEntry> g, Future<String> Function(FileEntry) key) async {
      final by = <String, List<FileEntry>>{};
      for (final e in g) {
        stop.check();
        await (gate?.pass() ?? Future<void>.value());
        try {
          (by[await key(e)] ??= []).add(e);
        } on FileSystemException {
          // In use, or closed. It can't be compared.
        }
      }
      return by..removeWhere((_, g) => g.length < 2);
    }

    for (final g in groups) {
      for (final h in (await split(g, (e) => _ends(below(path, e.name), e.size))).values) {
        final same = g.first.size <= 131072 ? [h] : (await split(h, (e) async => base64.encode(await hash(below(path, e.name), null, stop: stop, gate: gate)))).values;
        for (final s in same) {
          out.add({'size': s.first.size, 'files': [for (final e in s) e.toJson()]});
        }
      }
      done += g.length * g.first.size;
      say(() => {'seen': seen, 'part': total == 0 ? 1.0 : done / total});
      if (out.length >= 1000) break;
    }
    out.sort((a, b) => (b['size']! as int) * (b['files']! as List).length - (a['size']! as int) * (a['files']! as List).length);
    return {'groups': out, 'seen': seen};
  }

  Future<String> _ends(String path, int size) async {
    final f = await File(path).open();
    try {
      final a = await f.read(65536);
      if (size > 131072) await f.setPosition(size - 65536);
      final b = await f.read(65536);
      return base64.encode(await fast.sha(Uint8List.fromList([...a, ...b])));
    } finally {
      await f.close();
    }
  }

  // Reading and writing

  /// Exactly [pieceSize] bytes, or what is left.
  static Future<Uint8List> _piece(RandomAccessFile f) async {
    final first = await f.read(pieceSize);
    if (first.length == pieceSize || first.isEmpty) return first;
    final all = BytesBuilder(copy: false)..add(first);
    while (all.length < pieceSize) {
      final more = await f.read(pieceSize - all.length);
      if (more.isEmpty) break;
      all.add(more);
    }
    return all.takeBytes();
  }

  /// The hash of the first [length] bytes, which is a whole number of pieces, or of everything.
  Future<Uint8List> hash(String path, int? length, {Stop? stop, Gate? gate}) async =>
      rootOf(await _hashes(path, length, stop: stop, gate: gate));

  Future<List<Uint8List>> _hashes(String path, int? length, {Stop? stop, Gate? gate}) async {
    final f = await File(path).open(), out = <Uint8List>[];
    try {
      while (length == null || out.length * pieceSize < length) {
        stop?.check();
        if (gate != null) await gate.pass();
        final b = await _piece(f);
        if (b.isEmpty) break;
        out.add(await fast.sha(b));
      }
    } finally {
      await f.close();
    }
    return out;
  }

  Future<Reading> read(String path, int from, {bool check = true, Stop? stop}) async {
    final s = await File(path).stat();
    if (s.type != FileSystemEntityType.file) throw FileProblem('"${p.basename(path)}" isn\'t there any more.', kind: 'gone');
    final hashes = check && from > 0 ? await _hashes(path, from, stop: stop) : <Uint8List>[];
    Stream<Uint8List> pieces() async* {
      final f = await File(path).open();
      Future<Uint8List>? next;
      try {
        await f.setPosition(from);
        next = _piece(f);
        while (true) {
          stop?.check();
          final b = await next!;
          next = null;
          if (b.isEmpty) return;
          // The disk works while this piece is on its way.
          if (b.length == pieceSize) next = _piece(f)..ignore();
          if (check) hashes.add(await fast.sha(b));
          yield b;
          if (next == null) return;
        }
      } finally {
        // ignore: body_might_complete_normally_catch_error
        await next?.then((_) {}, onError: (Object _) {});
        await f.close();
      }
    }

    return Reading(s.size, s.modified.millisecondsSinceEpoch, pieces(), () async {
      final now = await File(path).stat();
      if (now.size != s.size || now.modified != s.modified) throw FileProblem('"${p.basename(path)}" changed while it was copied.', kind: 'changed');
      return check ? rootOf(hashes) : null;
    });
  }

  /// Writes a file under a different name first, checks it, and gives it its name at the end.
  /// So nobody ever sees half a file. Returns the name, which can be new.
  Future<String> write(String path, Reading r, int from, IfExists policy, {Stop? stop, void Function(int bytes)? wrote}) async {
    final folder = p.dirname(path);
    await Directory(folder).create(recursive: true);
    final part = File('$path$partEnding');
    final f = await part.open(mode: from > 0 ? FileMode.append : FileMode.write);
    var at = from;
    try {
      if (from > 0) {
        await f.truncate(from);
        await f.setPosition(from);
      }
      Future<Object?>? writing;
      await for (final b in r.pieces) {
        stop?.check();
        await writing;
        writing = f.writeFrom(b)..ignore();
        at += b.length;
        wrote?.call(b.length);
      }
      await writing;
      await f.flush();
    } finally {
      await f.close();
    }
    if (at != r.size) throw FileProblem('"${p.basename(path)}" changed while it was copied.', kind: 'changed');
    final root = await r.root();
    if (root != null) {
      final mine = await hash(part.path, null, stop: stop);
      if (base64.encode(mine) != base64.encode(root)) {
        await part.delete();
        throw FileProblem('"${p.basename(path)}" arrived damaged.', kind: 'damaged');
      }
    }
    if (r.modified > 0) {
      try {
        await part.setLastModified(DateTime.fromMillisecondsSinceEpoch(r.modified));
      } on FileSystemException {
        // Some storages don't keep dates.
      }
    }
    var to = path;
    if (await there(path)) {
      if (policy == IfExists.replace) {
        await delete(path);
      } else {
        to = p.join(folder, await _free(folder, p.basename(path), dir: false));
      }
    }
    await part.rename(to);
    _forget(to);
    onWritten?.call(to);
    return p.basename(to);
  }

  Future<String> _free(String folder, String name, {required bool dir, Set<String> taken = const {}}) async {
    var n = name;
    for (var i = 2; taken.contains(n.toLowerCase()) || await there(p.join(folder, n)); i++) {
      n = numbered(name, i, dir: dir);
    }
    return n;
  }

  /// The names that things get in [folder]. Null for the ones that are skipped. A name that ends
  /// with `/` is a folder, which [IfExists.replace] merges with the one that is there.
  Future<Map<String, Object?>> _plan(String folder, List<String> names, IfExists policy) async {
    final out = <String?>[], taken = <String>{};
    for (final raw in names) {
      final dir = raw.endsWith('/'), name = cleanName(dir ? raw.substring(0, raw.length - 1) : raw);
      String? n = name;
      if (taken.contains(name.toLowerCase()) || await there(p.join(folder, name))) {
        n = switch (policy) {
          IfExists.skip => null,
          IfExists.replace when !taken.contains(name.toLowerCase()) => name,
          _ => await _free(folder, name, dir: dir, taken: taken),
        };
      }
      if (n != null) taken.add(n.toLowerCase());
      out.add(n);
    }
    return {'names': out, 'windows': Platform.isWindows};
  }
}

/// Reports progress a few times a second, not for every file.
class _Pace {
  _Pace(this._say, {this.every = 300});
  final Progress? _say;
  final int every;
  final _watch = Stopwatch()..start();
  void call(Map<String, Object?> Function() now) {
    if (_say == null || _watch.elapsedMilliseconds < every) return;
    _watch.reset();
    _say(now());
  }
}
