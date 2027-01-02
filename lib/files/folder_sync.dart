import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'copier.dart';
import 'disk.dart';
import 'names.dart';
import 'wire.dart';

enum SyncWay {
  both('Keep both the same'),
  there('Back up this folder to the other device'),
  here('Back up the other device to this folder');

  const SyncWay(this.label);
  final String label;
}

/// A folder here and a folder on another device that are kept in step.
class SyncPair {
  SyncPair({required this.id, required this.local, required this.device, required this.remote, required this.remoteName, required this.way, this.on = true});
  SyncPair.fromJson(Map<Object?, Object?> j)
      : id = j['id']! as String,
        local = j['local']! as String,
        device = j['device']! as String,
        remote = j['remote']! as String,
        remoteName = j['remoteName']! as String,
        way = SyncWay.values.byName(j['way']! as String),
        on = j['on'] == true,
        last = j['last'] as int? ?? 0,
        note = j['note'] as String? ?? '',
        running = j['running'] == true,
        asks = j['asks'] as int? ?? 0;
  Map<String, Object?> toJson() => {
        'id': id, 'local': local, 'device': device, 'remote': remote, 'remoteName': remoteName, 'way': way.name, 'on': on, 'last': last, //
        'note': note, 'running': running, 'asks': asks,
      };
  final String id, local, device, remote;

  /// How the remote folder is called for the person.
  final String remoteName;
  final SyncWay way;
  bool on;

  /// When it last finished, in milliseconds, and what happened then.
  int last = 0;
  String note = '';
  bool running = false;

  /// So many files would be deleted that the person is asked first.
  int asks = 0;
}

typedef _Known = ({int size, int here, int there});

/// Compares both folders with how they were after the last time. So it knows whether a file is
/// new on one side or was deleted on the other.
class FolderSync {
  FolderSync(this.pair, this.local, this.remote, this._memory, {required this.otherName, required this.gate, required this.stop, required this.lanes});
  final SyncPair pair;
  final Place local, remote;
  final File _memory;
  final String otherName;
  final Gate gate;
  final Stop stop;
  final int lanes;

  static const _ignored = {'desktop.ini', 'thumbs.db', '.ds_store', '.nomedia'};

  Future<(Map<String, FileEntry>, bool)> _all(Place place, String path) async {
    final out = <String, FileEntry>{};
    void take(Object? group) {
      for (final j in group! as List) {
        final e = FileEntry.fromJson(j as Map);
        if (!e.dir && !_ignored.contains(e.name.split('/').last.toLowerCase())) out[e.name] = e;
      }
    }

    final rest = await place.call('walk', {'path': path}, stop: stop, gate: gate, progress: (now) => take(now['entries'])) as Map;
    take(rest['entries']);
    return (out, (rest['skipped'] as int? ?? 0) == 0);
  }

  static bool _near(int a, int b) => (a - b).abs() <= 2000;

  /// Returns what it did, for the person. [sure] allows many deletions.
  Future<String> run({bool sure = false}) async {
    final known = <String, _Known>{};
    if (await _memory.exists()) {
      try {
        for (final MapEntry(:key, :value) in (jsonDecode(await _memory.readAsString()) as Map<String, dynamic>).entries) {
          final v = (value as List).cast<int>();
          known[key] = (size: v[0], here: v[1], there: v[2]);
        }
      } on FormatException {
        // Without a memory nothing is deleted, only added.
        known.clear();
      }
    }
    final ((here, allHere), (there, allThere)) = await (_all(local, pair.local), _all(remote, pair.remote)).wait;
    final send = <String>[], get = <String>[], dropHere = <String>[], dropThere = <String>[], clash = <String>[];
    final after = <String, _Known>{};
    for (final rel in {...here.keys, ...there.keys, ...known.keys}) {
      final a = here[rel], b = there[rel], s = known[rel];
      final newA = a != null && (s == null || a.size != s.size || !_near(a.modified, s.here));
      final newB = b != null && (s == null || b.size != s.size || !_near(b.modified, s.there));
      if (a != null && b != null) {
        if (!newA && !newB) {
          after[rel] = s!;
        } else if (a.size == b.size && _near(a.modified, b.modified)) {
          after[rel] = (size: a.size, here: a.modified, there: b.modified);
        } else if (pair.way == SyncWay.there) {
          if (newA) send.add(rel);
        } else if (pair.way == SyncWay.here) {
          if (newB) get.add(rel);
        } else if (newA && newB) {
          clash.add(rel);
        } else {
          (newA ? send : get).add(rel);
        }
      } else if (a != null) {
        if (pair.way == SyncWay.here) continue;
        // It was deleted there, unless a folder couldn't be read.
        if (s != null && !newA && pair.way == SyncWay.both) {
          allThere ? dropHere.add(rel) : after[rel] = s;
        } else {
          send.add(rel);
        }
      } else if (b != null) {
        if (pair.way == SyncWay.there) continue;
        if (s != null && !newB && pair.way == SyncWay.both) {
          allHere ? dropThere.add(rel) : after[rel] = s;
        } else {
          get.add(rel);
        }
      }
    }
    final drops = dropHere.length + dropThere.length;
    if (!sure && drops > max(10, known.length * .3)) {
      pair.asks = drops;
      return '$drops files were deleted on one side. Check that this is right.';
    }
    pair.asks = 0;

    var done = 0, failed = 0;
    String? why;
    Future<void> each(List<String> all, Future<void> Function(String rel) work) async {
      var next = 0;
      Future<void> lane() async {
        while (next < all.length) {
          final rel = all[next++];
          stop.check();
          await gate.pass();
          try {
            await work(rel);
            done++;
          } on FileProblem catch (e) {
            if (const {'away', 'stopped', 'full'}.contains(e.kind)) rethrow;
            failed++;
            why ??= '$e';
            // Remembered as it was, so that the next time tries again.
            if (known[rel] case final s?) after[rel] = s;
          }
        }
      }

      await Future.wait([for (var i = 0; i < lanes; i++) lane()]);
    }

    Copier copier(Place from, Place to) =>
        Copier(from: from, to: to, policy: IfExists.replace, check: true, lanes: 1, stop: stop, tally: Tally());
    final out = copier(local, remote), back = copier(remote, local);
    Future<void> copy(String rel, {required bool outward}) async {
      final e = (outward ? here : there)[rel]!;
      final from = outward ? local.below(pair.local, rel) : remote.below(pair.remote, rel);
      final to = outward ? remote.below(pair.remote, rel) : local.below(pair.local, rel);
      await (outward ? out : back).copy(from, to, e.size, e.modified);
      final now = switch (await (outward ? remote : local).call('stat', {'path': to})) { final Map<Object?, Object?> j => FileEntry.fromJson(j), _ => e };
      after[rel] = outward ? (size: e.size, here: e.modified, there: now.modified) : (size: e.size, here: now.modified, there: e.modified);
    }

    var complete = false;
    try {
      await each(clash, (rel) async {
        // Both changed. The newer one keeps the name, and the older one stays beside it.
        final a = here[rel]!, b = there[rel]!, outward = a.modified >= b.modified;
        final cut = rel.lastIndexOf('/') + 1, d = DateTime.fromMillisecondsSinceEpoch(outward ? b.modified : a.modified);
        final name = rel.substring(cut), mark = 'older copy ${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')} ${d.hour}.${'${d.minute}'.padLeft(2, '0')}.${'${d.second}'.padLeft(2, '0')}';
        final to = '${p.posix.basenameWithoutExtension(name)} ($mark)${p.posix.extension(name)}';
        final older = outward ? remote : local;
        await older.call('rename', {'path': older.below(outward ? pair.remote : pair.local, rel), 'name': to});
        await copy(rel, outward: outward);
      });
      await each(send, (rel) => copy(rel, outward: true));
      await each(get, (rel) => copy(rel, outward: false));
      await each(dropHere, (rel) => local.call('delete', {'path': local.below(pair.local, rel)}));
      await each(dropThere, (rel) => remote.call('delete', {'path': remote.below(pair.remote, rel)}));
      complete = true;
    } finally {
      // What didn't get its turn is still as it was before.
      for (final MapEntry(:key, :value) in known.entries) {
        if (!after.containsKey(key) && (here.containsKey(key) || there.containsKey(key)) && !dropHere.contains(key) && !dropThere.contains(key)) after[key] = value;
      }
      if (!complete || failed > 0) {
        for (final rel in [...dropHere, ...dropThere]) {
          if (known[rel] case final s?) after.putIfAbsent(rel, () => s);
        }
      }
      final tmp = File('${_memory.path}.tmp');
      await tmp.writeAsString(jsonEncode({for (final MapEntry(:key, :value) in after.entries) key: [value.size, value.here, value.there]}), flush: true);
      await tmp.rename(_memory.path);
    }
    if (failed > 0) return '$failed ${failed == 1 ? 'file' : 'files'} could not be synced. $why';
    return done == 0 ? 'Up to date, ${after.length} files' : 'Updated $done ${done == 1 ? 'file' : 'files'}';
  }
}
