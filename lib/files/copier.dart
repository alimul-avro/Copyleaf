import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'disk.dart';
import 'fast.dart';
import 'names.dart';
import 'wire.dart';

/// The files of this device, in the same shape as those of others.
class LocalPlace extends Place {
  LocalPlace(this.disk);
  final Disk disk;

  @override
  Future<Object?> call(String op, Args a, {Progress? progress, Stop? stop, Gate? gate}) async {
    switch (op) {
      case 'bin':
        return [for (final b in await disk.binned()) {'id': b.id, 'path': b.from, 'at': b.at, 'entry': b.entry.toJson()}];
      case 'restore' || 'erase':
        for (final b in await disk.binned()) {
          if (!(a['ids']! as List).contains(b.id)) continue;
          op == 'erase' ? await disk.eraseBinned(b) : await disk.restore(b);
        }
        return null;
    }
    return disk.call(op, a, progress: progress, stop: stop, gate: gate);
  }

  @override
  Future<Reading> read(String path, int from, {required bool check, Stop? stop}) async {
    try {
      return await disk.read(path, from, check: check, stop: stop);
    } on FileSystemException catch (e) {
      throw FileProblem.from(e);
    }
  }

  @override
  Future<String> write(String path, Reading r, int from, IfExists policy, {Stop? stop, void Function(int bytes)? wrote}) async {
    try {
      return await disk.write(path, r, from, policy, stop: stop, wrote: wrote);
    } on FileSystemException catch (e) {
      throw FileProblem.from(e);
    }
  }

  @override
  String below(String base, String rel) => Disk.below(base, rel);
}

/// What one transfer copies: a file or folder, and the full path that it gets.
typedef Item = ({String from, String to});

/// How far a transfer is.
class Tally {
  int bytes = 0, allBytes = 0, files = 0, allFiles = 0, skipped = 0;
  String now = '';

  /// Files that couldn't be copied, with the reason. The rest goes on without them.
  final problems = <String>[];
  Map<String, Object?> toJson() => {
        'bytes': bytes, 'allBytes': allBytes, 'files': files, 'allFiles': allFiles, 'skipped': skipped, 'now': now, 'problems': problems, //
      };
  void take(Map<Object?, Object?> j) {
    bytes = j['bytes']! as int;
    allBytes = j['allBytes']! as int;
    files = j['files']! as int;
    allFiles = j['allFiles']! as int;
    skipped = j['skipped']! as int;
    now = j['now']! as String;
    problems
      ..clear()
      ..addAll((j['problems']! as List).cast());
  }
}

/// Copies files and folders from one place to another. What is there already, complete and
/// unchanged, isn't sent again, so the same work can be started again after a break.
class Copier {
  Copier({required this.from, required this.to, required this.policy, required this.check, required this.lanes, required this.stop, required this.tally, this.windows = false, this.onProgress});
  final Place from, to;
  final IfExists policy;

  /// Whether every file is read back and compared.
  final bool check;

  /// How many files travel at once.
  final int lanes;
  final Stop stop;
  final Tally tally;

  /// Whether names must follow the rules of Windows where they arrive.
  final bool windows;
  final void Function()? onProgress;

  /// Returns the sources that arrived complete.
  Future<List<String>> run(List<Item> items) async {
    final files = <({String from, String to, int size, int modified, int item})>[], whole = List.filled(items.length, true);
    final made = <String>{};
    for (final (i, item) in items.indexed) {
      stop.check();
      final e = switch (await from.call('stat', {'path': item.from}, stop: stop)) { final Map<Object?, Object?> j => FileEntry.fromJson(j), _ => null };
      if (e == null) {
        whole[i] = false;
        tally.problems.add('"${item.from.split(RegExp(r'[/\\]')).last}" isn\'t there any more.');
        continue;
      }
      if (!e.dir) {
        files.add((from: item.from, to: item.to, size: e.size, modified: e.modified, item: i));
        continue;
      }
      await to.call('mkdir', {'path': item.to}, stop: stop);
      final folders = <String>[];
      void take(Object? group) {
        for (final j in group! as List) {
          final v = FileEntry.fromJson(j as Map);
          final rel = windows ? v.name.split('/').map((n) => cleanName(n, windows: true)).join('/') : v.name;
          if (v.dir) {
            folders.add(rel);
          } else {
            files.add((from: from.below(item.from, v.name), to: to.below(item.to, rel), size: v.size, modified: v.modified, item: i));
          }
        }
      }

      final rest = await from.call('walk', {'path': item.from}, stop: stop, progress: (now) => take(now['entries'])) as Map;
      take(rest['entries']);
      if ((rest['skipped'] as int? ?? 0) > 0) {
        whole[i] = false;
        tally.problems.add('Some folders in "${e.name}" are closed for Copyleaf.');
      }
      // Only the ones that no file brings along.
      final needed = {for (final f in files) if (f.item == i) _parent(f.to)};
      for (final f in folders) {
        final path = to.below(item.to, f);
        if (!needed.contains(path) && made.add(path)) await to.call('mkdir', {'path': path}, stop: stop);
      }
    }
    tally
      ..allFiles = files.length
      ..allBytes = files.fold(0, (n, f) => n + f.size)
      ..files = 0
      ..bytes = 0;
    onProgress?.call();
    if (files.isEmpty) return [for (final (i, x) in items.indexed) if (whole[i]) x.from];

    final space = await to.call('space', {'path': _parent(items.first.to)}).catchError((Object _) => null);
    if (space case {'free': final int free} when free < tally.allBytes && files.length == tally.allFiles) {
      // Some of it may be there from last time, so only a clear lack of room stops this.
      var have = 0;
      for (final f in files.take(200)) {
        if (await _there(f.to, f.size, f.modified) != null) have += f.size;
      }
      if (free + have < tally.allBytes) throw FileProblem('There is not enough space. This needs ${sizeText(tally.allBytes)}, and ${sizeText(free)} are free.', kind: 'full');
    }

    var next = 0;
    Object? fatal;
    Future<void> lane() async {
      while (next < files.length && fatal == null) {
        final f = files[next++];
        var sent = 0;
        try {
          tally.now = f.from.split(RegExp(r'[/\\]')).last;
          final fresh = await copy(f.from, f.to, f.size, f.modified, (n) {
            sent += n;
            tally.bytes += n;
            onProgress?.call();
          });
          if (!fresh) tally.skipped++;
          tally.bytes += f.size - sent;
          tally.files++;
        } on Object catch (e) {
          final problem = FileProblem.from(e);
          tally.bytes -= sent;
          if (e is Stopped || stop.stopped || problem.kind == 'away' || problem.kind == 'full' || problem.kind == 'stopped') {
            fatal ??= e is Stopped || stop.stopped ? Stopped() : problem;
            return;
          }
          whole[f.item] = false;
          tally.bytes += f.size;
          tally.files++;
          if (tally.problems.length < 100) tally.problems.add('${tally.now}: $problem');
        }
        onProgress?.call();
      }
    }

    await Future.wait([for (var i = 0; i < min(lanes, files.length); i++) lane()]);
    if (fatal != null) throw fatal!;
    return [for (final (i, x) in items.indexed) if (whole[i]) x.from];
  }

  String _parent(String path) => path.contains('/') && to is! LocalPlace ? path.substring(0, path.lastIndexOf('/')) : p.dirname(path);

  /// The entry at [path], when it is the same file as the source by size and date.
  Future<FileEntry?> _there(String path, int size, int modified) async {
    if (await to.call('stat', {'path': path}, stop: stop) case final Map<Object?, Object?> j) {
      final e = FileEntry.fromJson(j);
      // Some cards keep dates only to two seconds.
      if (!e.dir && e.size == size && (e.modified - modified).abs() <= 2000) return e;
    }
    return null;
  }

  /// Returns false when the file was there already.
  Future<bool> copy(String source, String target, int size, int modified, [void Function(int bytes)? sent]) async {
    var mine = 0;
    void count(int n) {
      mine += n;
      sent?.call(n);
    }

    if (await to.call('stat', {'path': target}, stop: stop) case final Map<Object?, Object?> j) {
      final e = FileEntry.fromJson(j);
      if (policy == IfExists.skip) return false;
      if (!e.dir && e.size == size && (e.modified - modified).abs() <= 2000) return false;
    }
    for (var n = 0;; n++) {
      try {
        // What an earlier try left is used again, when it has the same contents.
        var at = size < 4 * pieceSize ? 0 : (await to.call('part', {'path': target}, stop: stop))! as int;
        at = min(at, size) ~/ pieceSize * pieceSize;
        if (at > 0) {
          final (a, b) = await (
            to.call('partHash', {'path': target, 'length': at}, stop: stop),
            from.call('hash', {'path': source, 'length': at}, stop: stop),
          ).wait;
          if (a != b) at = 0;
        }
        if (at > 0) count(at);
        final r = await from.read(source, at, check: check, stop: stop);
        await to.write(target, r, at, policy, stop: stop, wrote: count);
        return true;
      } on ParallelWaitError<Object?, Object?> {
        stop.check();
        if (n >= 2) throw FileProblem.from(const SocketException('lost'));
      } on FileProblem catch (e) {
        stop.check();
        // Lost connections, and files that changed or arrived damaged, get another try.
        if (n >= 3 || !const {'away', 'changed', 'damaged'}.contains(e.kind)) rethrow;
      }
      sent?.call(-mine);
      mine = 0;
      await Future<void>.delayed(Duration(milliseconds: 400 << n));
    }
  }
}

String sizeText(int n) {
  if (n < 1024) return '$n bytes';
  var v = n / 1024, i = 0;
  const units = ['KB', 'MB', 'GB', 'TB'];
  for (; v >= 1000 && i < units.length - 1; i++) {
    v /= 1024;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}
